import Foundation
import SwiftUI
import CoreGraphics
import LocalAuthentication
@preconcurrency import AVFoundation
import CoreMedia
import Translation

nonisolated enum SessionState: Equatable, Sendable {
    case idle
    case starting
    case running
    case paused
    case failed(String)

    var isLive: Bool { self == .running || self == .paused }
}

/// Result of translating one still image, for the overlay preview.
struct ImageTranslation: Identifiable {
    let id = UUID()
    let image: CGImage
    var blocks: [(block: TextBlock, translation: String)]
    var error: String?
}

/// The app's single coordinator. Owns every service and drives the live pipeline.
@MainActor
@Observable
final class SessionCoordinator {
    // MARK: Settings
    var preferences: Preferences { didSet { preferencesChanged(from: oldValue) } }

    // MARK: Live state
    private(set) var state: SessionState = .idle
    private(set) var startedAt: Date?
    /// The subtitle currently being spoken (may be partial).
    private(set) var liveEvent: TranslationEvent?
    /// Most recent valid events, newest last. Mirrors the retention store.
    private(set) var history: [TranslationEvent] = []
    private(set) var lastLatencyMs: Int?
    private(set) var audioLevels: [Float] = Array(repeating: 0, count: 32)
    private(set) var notice: String?
    /// Drives `.translationTask` in RootView, which presents the system download sheet.
    var downloadRequest: TranslationSession.Configuration?
    private(set) var downloadError: String?
    /// The language pair the translator reported as missing, even if availability said otherwise.
    private(set) var missingPair: String?
    @ObservationIgnored private var autoRequestedPairs: Set<String> = []
    var imageTranslation: ImageTranslation?

    // MARK: Server state
    private(set) var serverState: ServerState = .stopped
    private(set) var lanAddress: String?
    private(set) var connectedDevices: [DeviceSession] = []
    /// Shown once, right after a password is generated. Never persisted.
    var revealedPassword: String?

    // MARK: App lock
    private(set) var isLocked = false

    // MARK: Services
    let store: RetentionStore
    let auth: DashboardAuth
    let engine: TranslationEngine
    let server: LocalServer
    let speech = SpeechSynthesisService()
    let languages = LanguageManager()
    /// Results from the iOS 26 broadcast extension.
    let broadcast = BroadcastReceiver()
    let pip = PictureInPictureSubtitles()
    let liveActivity = LiveActivityController()
    private let ocr: TextRecognizing
    private let recognizer: SpeechRecognizing
    private let capture: ScreenCapturing
    private let microphone = MicrophoneCapture()
    private let systemTranslator: SystemTranslator?
    /// True only for DEBUG builds launched with -MovaDemo. The UI labels everything as demo data.
    let isDemo = DemoMode.isEnabled

    private var pipelineTasks: [Task<Void, Never>] = []
    private var partialTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?
    private var tracker = ScreenChangeTracker()
    private var audioForwarder: AsyncStream<AudioChunk>.Continuation?
    private var isProcessingFrame = false
    private var pacer = AdaptivePacer(framesPerSecond: 1)

    var captureAvailability: CaptureAvailability { capture.availability }
    var intelligence: IntelligenceAvailability { FoundationModelService.availability }

    init(preferences: Preferences = .load(),
         ocr: TextRecognizing = OCRService(),
         recognizer: SpeechRecognizing = SpeechRecognitionService(),
         translator: Translating? = nil,
         capture: ScreenCapturing? = nil) {
        self.preferences = preferences
        self.ocr = ocr
        self.recognizer = recognizer
        var chosen: Translating = translator ?? SystemTranslator()
        #if DEBUG
        if DemoMode.isEnabled { chosen = DemoTranslator() }
        #endif
        self.systemTranslator = chosen as? SystemTranslator
        self.capture = capture ?? ScreenCaptureFactory.make()
        let store = RetentionStore(policy: preferences.effectiveRetention, persistence: EncryptedHistoryFile())
        let auth = DashboardAuth()
        self.store = store
        self.auth = auth
        self.engine = TranslationEngine(translator: chosen, refiner: DemoMode.isEnabled ? nil : FoundationModelService())
        let source = CoordinatorDataSource()
        self.server = LocalServer(auth: auth, store: store, dataSource: source)
        source.coordinator = self
        isLocked = preferences.faceIDLock
        speech.rate = Float(preferences.speechRate)
    }

    // MARK: Startup

    func bootstrap() async {
        await store.start()
        await refreshHistory()
        historyTask = Task { [weak self] in
            guard let self else { return }
            for await _ in await self.store.changes() { await self.refreshHistory() }
        }
        server.onStateChange { [weak self] state in
            Task { @MainActor in self?.serverState = state }
        }
        if preferences.outputs.localDashboard || preferences.outputs.networkDashboard { await startServer() }
        broadcast.coordinator = self
        broadcast.start()
        broadcast.setForeground(true)
        await languages.refresh()
    }

    private func refreshHistory() async {
        history = await store.validEvents()
        if let live = liveEvent, !history.contains(where: { $0.id == live.id }) { liveEvent = history.last }
    }

    // MARK: Session control

    func startSession() async {
        guard !state.isLive else { return }
        notice = nil
        state = .starting
        tracker.reset()
        let mode = preferences.captureMode
        do {
            let wantsScreen = mode != .audio
            let wantsAppAudio = mode != .screen && preferences.audioInput == .appAudio
            let wantsMic = mode != .screen && preferences.audioInput == .microphone

            if wantsMic { try await startMicrophonePipeline() }
            if wantsScreen || wantsAppAudio {
                try await startCapturePipeline(screen: wantsScreen, audio: wantsAppAudio)
            }
            state = .running
            startedAt = .now
            if preferences.outputs.pictureInPicture { pip.prepare() }
            if preferences.outputs.liveActivity { liveActivity.start(pairLabel: activityPairLabel) }
            if preferences.outputs.localDashboard || preferences.outputs.networkDashboard { await startServer() }
            broadcastStatus()
        } catch {
            await tearDownPipelines()
            if case .cancelled = error as? CaptureError { state = .idle } else { state = .failed(error.localizedDescription) }
        }
    }

    /// Gives up on a start that is waiting for the system screen-sharing sheet.
    func cancelStart() async {
        guard state == .starting else { return }
        await tearDownPipelines()
        state = .idle
    }

    func pause() {
        guard state == .running else { return }
        state = .paused
        liveActivity.setPaused(true)
        partialTask?.cancel()
        broadcastStatus()
    }

    func resume() {
        guard state == .paused else { return }
        state = .running
        liveActivity.setPaused(false)
        broadcastStatus()
    }

    func stopSession() async {
        pip.disable()
        liveActivity.end()
        await tearDownPipelines()
        state = .idle
        startedAt = nil
        liveEvent = nil
        speech.stop()
        await store.sessionEnded(clearAll: preferences.clearHistoryOnStop || preferences.privacyMode)
        if preferences.privacyMode || preferences.effectiveRetention == .sessionOnly { await engine.clearCache() }
        broadcastStatus()
    }

    private func tearDownPipelines() async {
        screenTranslationTask?.cancel()
        screenTranslationTask = nil
        pendingScreenBlocks.removeAll()
        for task in pipelineTasks { task.cancel() }
        pipelineTasks.removeAll()
        partialTask?.cancel()
        audioForwarder?.finish()
        audioForwarder = nil
        microphone.stop()
        await capture.stop()
    }

    // MARK: Pipelines

    private func startMicrophonePipeline() async throws {
        guard await MicrophoneCapture.requestPermission() else {
            throw CaptureError.unavailable("Allow microphone access for Mova in Settings.")
        }
        guard await SpeechRecognitionService.requestAuthorization() else { throw SpeechServiceError.notAuthorized }
        let audio = try microphone.start()
        startTranscription(of: audio, source: .microphone)
    }

    private func startCapturePipeline(screen: Bool, audio: Bool) async throws {
        if audio, !(await SpeechRecognitionService.requestAuthorization()) { throw SpeechServiceError.notAuthorized }
        // The stream only converts frames at the requested rate. The pacer then decides which
        // of those get OCR, slowing down for static screens, heat and Low Power Mode.
        let events = try await capture.start(captureAudio: audio, framesPerSecond: preferences.captureFramesPerSecond)
        pacer = AdaptivePacer(framesPerSecond: preferences.captureFramesPerSecond, maxInterval: 2)
        heatNoticeShown = false
        lastFrameFingerprint = nil
        pendingScreenBlocks.removeAll()

        var audioStream: AsyncStream<AudioChunk>?
        if audio {
            let (stream, continuation) = AsyncStream<AudioChunk>.makeStream(bufferingPolicy: .bufferingNewest(64))
            audioForwarder = continuation
            audioStream = stream
        }
        if let audioStream { startTranscription(of: audioStream, source: .audio) }

        let task = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { break }
                switch event {
                case .frame(let frame):
                    guard screen else { continue }
                    await self.handleFrame(frame)
                case .audio(let sampleBuffer):
                    guard let buffer = SampleBufferAudio.pcmBuffer(from: sampleBuffer) else { continue }
                    let chunk = AudioChunk(buffer: buffer, level: AudioLevel.rms(buffer))
                    self.pushLevel(chunk.level)
                    self.audioForwarder?.yield(chunk)
                case .stopped(let error):
                    if let error { self.notice = error.localizedDescription }
                    await self.stopSession()
                }
            }
        }
        pipelineTasks.append(task)
    }

    /// "EN → HI" for the Live Activity.
    private var activityPairLabel: String {
        let source = preferences.sourceLanguage.map { Locale.Language(identifier: $0).languageCode?.identifier.uppercased() ?? $0 } ?? "Detect"
        let target = Locale.Language(identifier: preferences.targetLanguage).languageCode?.identifier.uppercased() ?? preferences.targetLanguage
        return "\(source) → \(target)"
    }

    /// Automatic mode doesn't refine screen text with the on-device model. A screen can produce
    /// a dozen paragraphs a second, and running Foundation Models on each heated the iPhone.
    /// Speech, where one sentence at a time benefits from context, still gets refinement.
    nonisolated static func mode(_ mode: TranslationMode, for source: SourceType) -> TranslationMode {
        mode == .automatic && source == .screen ? .instant : mode
    }

    private func handleFrame(_ frame: CapturedFrame) async {
        // Backpressure: one OCR at a time. Frames arriving meanwhile are dropped.
        guard state == .running, !isProcessingFrame, let fingerprint = FrameFingerprint.make(frame.image) else { return }
        let distance = lastFrameFingerprint.map { FrameFingerprint.distance($0, fingerprint) } ?? .infinity
        // Unchanged screens cost only the fingerprint, and never slow the next read down.
        guard distance >= tracker.threshold else { return }
        // A changing screen with no new text (a game, a video) backs off. A big change, such
        // as a new screen or a scroll, is read at once.
        let info = ProcessInfo.processInfo
        if distance < Self.bigChange {
            guard pacer.shouldRun(thermal: info.thermalState, lowPower: info.isLowPowerModeEnabled) else { return }
        }
        noteHeat(info.thermalState)
        lastFrameFingerprint = fingerprint
        isProcessingFrame = true
        defer { isProcessingFrame = false }
        let started = Date()
        guard let lines = try? await ocr.recognize(frame.image) else { return }
        let onScreen = ParagraphGrouper.group(lines)
        let fresh = tracker.newBlocks(onScreen)
        pacer.record(foundNewText: !fresh.isEmpty)
        queueScreenBlocks(fresh, visible: onScreen, seenAt: started)
    }

    /// Mean grey-level difference (0…255) that counts as a new screen rather than motion.
    static let bigChange: Double = 12
    private var lastFrameFingerprint: [UInt8]?
    private var pendingScreenBlocks: [(block: TextBlock, seenAt: Date)] = []
    private var screenTranslationTask: Task<Void, Never>?

    /// Latest wins: text that has left the screen is dropped before it's translated, so the
    /// queue can't fall behind a screen that keeps changing. Largest text goes first.
    private func queueScreenBlocks(_ fresh: [TextBlock], visible: [TextBlock], seenAt: Date) {
        let visibleKeys = Set(visible.map { ScreenChangeTracker.normalize($0.text) })
        pendingScreenBlocks.removeAll { !visibleKeys.contains(ScreenChangeTracker.normalize($0.block.text)) }
        pendingScreenBlocks.append(contentsOf: fresh.map { ($0, seenAt) })
        pendingScreenBlocks.sort { $0.block.box.width * $0.block.box.height > $1.block.box.width * $1.block.box.height }
        if pendingScreenBlocks.count > 12 { pendingScreenBlocks.removeLast(pendingScreenBlocks.count - 12) }
        guard screenTranslationTask == nil, !pendingScreenBlocks.isEmpty else { return }
        screenTranslationTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.state == .running || self.state == .paused,
                  !self.pendingScreenBlocks.isEmpty {
                let next = self.pendingScreenBlocks.removeFirst()
                await self.translateAndRecord(next.block.text, source: .screen, boxes: [next.block.box], started: next.seenAt)
            }
            self?.screenTranslationTask = nil
        }
    }

    private var heatNoticeShown = false

    /// Tells the user once per session that Mova slowed down because the iPhone is hot.
    private func noteHeat(_ thermal: ProcessInfo.ThermalState) {
        guard thermal == .serious || thermal == .critical, !heatNoticeShown else { return }
        heatNoticeShown = true
        notice = "Your iPhone is warm, so Mova checks the screen less often until it cools down."
    }

    private func startTranscription(of audio: AsyncStream<AudioChunk>, source: SourceType) {
        let locale = Locale(identifier: preferences.sourceLanguage ?? Locale.current.language.minimalIdentifier)
        // Tap the level for the waveform and the silence detector.
        let (metered, continuation) = AsyncStream<AudioChunk>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let meter = Task { [weak self] in
            for await chunk in audio {
                if source == .microphone { self?.pushLevel(chunk.level) }
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        let transcription = Task { [weak self] in
            guard let self else { return }
            do {
                for try await update in self.recognizer.transcribe(metered, locale: locale) {
                    guard !Task.isCancelled else { break }
                    await self.handleTranscript(update, source: source)
                }
            } catch {
                self.notice = error.localizedDescription
            }
        }
        pipelineTasks.append(contentsOf: [meter, transcription])
    }

    private func handleTranscript(_ update: TranscriptUpdate, source: SourceType) async {
        guard state == .running else { return }
        // Drop Mova's own voice picked up by the microphone.
        if source == .microphone, speech.isSpeaking || speech.recentlySpoke(update.text) { return }
        let started = Date()
        if update.isFinal {
            partialTask?.cancel()
            await translateAndRecord(update.text, source: source, id: update.utteranceID, isFinal: true, started: started)
        } else {
            // Only the newest partial matters; cancel the outdated one.
            partialTask?.cancel()
            partialTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                await self?.translateAndRecord(update.text, source: source, id: update.utteranceID, isFinal: false, started: started)
            }
        }
    }

    private func pushLevel(_ level: Float) {
        audioLevels.removeFirst()
        audioLevels.append(level)
    }

    // MARK: Translation

    private var targetLanguage: Locale.Language { Locale.Language(identifier: preferences.targetLanguage) }
    private var sourceLanguage: Locale.Language? { preferences.sourceLanguage.map { Locale.Language(identifier: $0) } }

    @discardableResult
    private func translateAndRecord(_ text: String, source: SourceType, id: UUID = UUID(), isFinal: Bool = true,
                                    boxes: [TextBox]? = nil, started: Date) async -> TranslationEvent? {
        let context = history.suffix(3).map(\.originalText)
        do {
            let output = try await engine.translate(text, source: sourceLanguage, target: targetLanguage,
                                                    mode: Self.mode(preferences.translationMode, for: source), context: context)
            if Task.isCancelled { return nil }
            let latency = Int(Date().timeIntervalSince(started) * 1000)
            let event = TranslationEvent(id: id, source: source, originalText: text, translatedText: output.text,
                                         sourceLanguage: output.source.code, targetLanguage: targetLanguage.code,
                                         latencyMs: latency, isFinal: isFinal, boxes: boxes, engine: output.engine)
            if preferences.subtitleDelay > 0, source == .audio || source == .microphone {
                try? await Task.sleep(for: .seconds(preferences.subtitleDelay))
            }
            lastLatencyMs = latency
            liveEvent = event
            if preferences.outputs.pictureInPicture {
                pip.show(translation: output.text, original: text)
            }
            if isFinal { liveActivity.show(translation: output.text, original: text, hideText: preferences.privacyMode) }
            await store.record(event)
            if isFinal, preferences.outputs.translatedVoice, source != .screen {
                speech.speak(output.text, language: targetLanguage)
            }
            return event
        } catch {
            notice = error.localizedDescription
            if case .languageNotInstalled = error as? TranslationEngineError {
                missingPair = pairKey
                // Ask once per pair, and only while Mova is on screen: the sheet needs the user.
                if UIApplication.shared.applicationState == .active, !autoRequestedPairs.contains(pairKey) {
                    autoRequestedPairs.insert(pairKey)
                    requestDownload()
                }
            }
            return nil
        }
    }

    // MARK: Language downloads

    private var pairKey: String { "\(preferences.sourceLanguage ?? "auto")>\(preferences.targetLanguage)" }

    var needsDownload: Bool { missingPair == pairKey }

    /// Opens the system sheet that downloads the current language pair.
    /// Asks for the regional variants that need the least downloading, so a user with
    /// English (UK) installed isn't sent to download English (US).
    func requestDownload() {
        downloadError = nil
        let requestedSource = Locale.Language(identifier: preferences.sourceLanguage ?? "en")
        let requestedTarget = Locale.Language(identifier: preferences.targetLanguage)
        Task {
            let resolved = await LanguageVariants.resolve(requestedSource, requestedTarget)
            if let current = downloadRequest,
               current.source.map({ LanguageVariants.same($0, resolved.source) }) == true,
               current.target.map({ LanguageVariants.same($0, resolved.target) }) == true {
                downloadRequest?.invalidate()
            } else {
                downloadRequest = TranslationSession.Configuration(source: resolved.source, target: resolved.target)
            }
        }
    }

    func downloadFinished(_ error: Error?) async {
        if let error {
            downloadError = "The download didn't finish: \(error.localizedDescription)"
        } else {
            await systemTranslator?.reset()
            // prepareTranslation can return without downloading anything (seen on a sideloaded
            // build). Check, and say where to download instead of failing silently.
            let source = Locale.Language(identifier: preferences.sourceLanguage ?? "en")
            let target = Locale.Language(identifier: preferences.targetLanguage)
            if await LanguageVariants.resolve(source, target).status == .installed {
                missingPair = nil
                notice = nil
            } else {
                downloadError = "iOS didn't download the languages. Download them in Settings › Apps › Translate › Downloaded Languages, then try again."
            }
        }
        await languages.checkPair(source: preferences.sourceLanguage, target: preferences.targetLanguage)
    }

    // MARK: Broadcast (iOS 26)

    /// Records what the broadcast extension found. Items it couldn't translate are translated here.
    func receiveBroadcastItems(_ items: [BroadcastItem]) async {
        let maxAge = preferences.effectiveRetention.maxAge
        for item in items {
            // Retention applies to waiting items too: nothing older than the window is shown.
            if let maxAge, maxAge > 0, Date().timeIntervalSince(item.timestamp) > maxAge { continue }
            let boxes = item.box.map { [$0] }
            if let translated = item.translatedText {
                let event = TranslationEvent(id: item.id, timestamp: item.timestamp, source: .screen,
                                             originalText: item.originalText, translatedText: translated,
                                             sourceLanguage: item.sourceLanguage ?? sourceLanguage?.code ?? "und",
                                             targetLanguage: item.targetLanguage, latencyMs: item.latencyMs ?? 0,
                                             isFinal: true, boxes: boxes, engine: "translation")
                lastLatencyMs = item.latencyMs
                liveEvent = event
                await store.record(event)
            } else {
                _ = await translateAndRecord(item.originalText, source: .screen, id: item.id, boxes: boxes, started: item.timestamp)
            }
        }
    }

    /// Session-only retention and "clear when I stop" apply when a broadcast ends, too.
    func broadcastEnded() async {
        guard !state.isLive else { return }
        await store.sessionEnded(clearAll: preferences.clearHistoryOnStop || preferences.privacyMode)
    }

    /// One-off translation of typed or pasted text.
    func translateText(_ text: String, source: SourceType = .manual) async -> TranslationEvent? {
        await translateAndRecord(text, source: source, started: .now)
    }

    /// Translates a photo or screenshot and prepares the overlay preview.
    func translateImage(_ image: CGImage) async {
        imageTranslation = ImageTranslation(image: image, blocks: [])
        let started = Date()
        do {
            let lines = try await ocr.recognize(image)
            let blocks = ParagraphGrouper.group(lines)
            guard !blocks.isEmpty else {
                imageTranslation?.error = "No text found in this image."
                return
            }
            var results: [(TextBlock, String)] = []
            for block in blocks {
                if let event = await translateAndRecord(block.text, source: .image, boxes: [block.box], started: started) {
                    results.append((block, event.translatedText))
                    imageTranslation?.blocks = results
                }
            }
            if results.isEmpty { imageTranslation?.error = notice ?? "Translation failed." }
        } catch {
            imageTranslation?.error = error.localizedDescription
        }
    }

    #if DEBUG
    func demoBegin() async {
        state = .running
        startedAt = .now
        if preferences.outputs.pictureInPicture { pip.prepare() }
        if preferences.outputs.liveActivity { liveActivity.start(pairLabel: activityPairLabel) }
        if preferences.outputs.localDashboard { await startServer() }
        broadcastStatus()
    }

    func demoRecord(_ text: String, id: UUID, isFinal: Bool) async {
        pushLevel(Float.random(in: 0.25...0.9))
        await translateAndRecord(text, source: .audio, id: id, isFinal: isFinal, started: .now)
    }
    #endif

    func copy(_ event: TranslationEvent) {
        UIPasteboard.general.string = event.translatedText
    }

    // MARK: Languages

    func setTarget(_ code: String) {
        preferences.targetLanguage = code
        preferences.noteRecent(code)
    }

    func setSource(_ code: String?) {
        preferences.sourceLanguage = code
        if let code { preferences.noteRecent(code) }
    }

    func swapLanguages() {
        guard let source = preferences.sourceLanguage else { return }
        preferences.sourceLanguage = preferences.targetLanguage
        preferences.targetLanguage = source
    }

    // MARK: Server

    func startServer() async {
        if preferences.privacyMode && !preferences.outputs.localDashboard { return }
        if let generated = await auth.bootstrap() { revealedPassword = generated }
        let mode = preferences.effectiveServerMode
        lanAddress = mode == .localNetwork ? NetworkAddress.wifiIPv4() : nil
        server.start(mode: mode, lanAddress: lanAddress)
    }

    func stopServer() {
        server.disconnect()
        server.stop()
    }

    var dashboardURL: String {
        if preferences.effectiveServerMode == .localNetwork, let lanAddress { return "http://\(lanAddress):\(LocalServer.defaultPort)" }
        return "http://127.0.0.1:\(LocalServer.defaultPort)"
    }

    func refreshDevices() async {
        connectedDevices = await auth.activeSessions()
    }

    func revoke(_ device: DeviceSession) async {
        await auth.revoke(device.id)
        server.disconnect(sessionIDs: [device.id])
        await refreshDevices()
    }

    func logoutAllDevices() async {
        await auth.revokeAll()
        server.disconnect()
        await refreshDevices()
    }

    func changePassword(_ password: String) async throws {
        try await auth.setPassword(password)
        server.disconnect()
        await refreshDevices()
    }

    func generatePassword() async throws {
        let password = SecureRandom.password()
        try await changePassword(password)
        revealedPassword = password
    }

    private func broadcastStatus() {
        server.broadcast(ServerMessage(type: "status", status: dashboardStatus()))
    }

    func dashboardStatus() -> DashboardStatus {
        DashboardStatus(active: state.isLive, paused: state == .paused, mode: preferences.captureMode.rawValue,
                        sourceLanguage: preferences.sourceLanguage ?? "auto", targetLanguage: preferences.targetLanguage,
                        startedAt: startedAt, retention: preferences.effectiveRetention.title,
                        retentionSeconds: preferences.effectiveRetention.maxAge,
                        encrypted: false, networkMode: preferences.effectiveServerMode.rawValue, demo: isDemo)
    }

    // MARK: Privacy

    func clearHistory() async {
        broadcast.wipe()
        await store.clear()
        await engine.clearCache()
        liveEvent = nil
    }

    func delete(_ ids: Set<UUID>) async {
        await store.delete(ids)
    }

    /// Clears history, ends sharing and invalidates every credential and token.
    func emergencyWipe() async {
        await stopSession()
        stopServer()
        broadcast.wipe()
        await store.clear()
        await engine.clearCache()
        await systemTranslator?.reset()
        await auth.destroyCredentials()
        preferences.outputs.localDashboard = false
        preferences.outputs.networkDashboard = false
        preferences.hasSeenDashboardPassword = false
        revealedPassword = nil
        imageTranslation = nil
        liveEvent = nil
        connectedDevices = []
        UIPasteboard.general.items = []
    }

    // MARK: App lock

    func lockIfNeeded() {
        if preferences.faceIDLock { isLocked = true }
    }

    func unlock() async {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isLocked = false
            return
        }
        if (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your translations")) == true {
            isLocked = false
        }
    }

    // MARK: Preferences side effects

    private func preferencesChanged(from old: Preferences) {
        preferences.save()
        let new = preferences
        if old.effectiveRetention != new.effectiveRetention {
            Task { await store.setPolicy(new.effectiveRetention) }
        }
        if old.speechRate != new.speechRate { speech.rate = Float(new.speechRate) }
        if old.outputs.liveActivity != new.outputs.liveActivity, state.isLive {
            if new.outputs.liveActivity { liveActivity.start(pairLabel: activityPairLabel) } else { liveActivity.end() }
        }
        if old.outputs.pictureInPicture != new.outputs.pictureInPicture, state.isLive {
            if new.outputs.pictureInPicture { pip.prepare() } else { pip.disable() }
        }
        let serverWanted = new.outputs.localDashboard || new.outputs.networkDashboard
        let wasWanted = old.outputs.localDashboard || old.outputs.networkDashboard
        if serverWanted != wasWanted || old.effectiveServerMode != new.effectiveServerMode {
            if serverWanted { Task { await startServer() } } else { stopServer() }
        }
        if old.targetLanguage != new.targetLanguage || old.sourceLanguage != new.sourceLanguage {
            tracker.reset()
            broadcastStatus()
        }
        if old.targetLanguage != new.targetLanguage || old.sourceLanguage != new.sourceLanguage
            || old.effectiveRetention != new.effectiveRetention || old.captureFramesPerSecond != new.captureFramesPerSecond {
            broadcast.publish(new, inForeground: true)
        }
    }
}

/// Bridges the main-actor coordinator to the server's Sendable data-source protocol.
nonisolated final class CoordinatorDataSource: DashboardDataSource, @unchecked Sendable {
    @MainActor weak var coordinator: SessionCoordinator?

    func status() async -> DashboardStatus {
        await MainActor.run {
            coordinator?.dashboardStatus() ?? DashboardStatus(active: false, paused: false, mode: "screen", sourceLanguage: "auto",
                                                               targetLanguage: "hi", startedAt: nil, retention: "", retentionSeconds: nil,
                                                               encrypted: false, networkMode: "localOnly")
        }
    }

    func languages() async -> [DashboardLanguage] {
        await MainActor.run {
            coordinator?.languages.supported.map { DashboardLanguage(code: $0.code, name: $0.name) } ?? []
        }
    }
}
