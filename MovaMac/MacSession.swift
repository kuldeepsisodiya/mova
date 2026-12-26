import SwiftUI
import AVFoundation
import Translation
import Speech
import UniformTypeIdentifiers

nonisolated struct LanguageChoice: Identifiable, Hashable, Sendable {
    var code: String
    var name: String
    var id: String { code }
}

nonisolated struct HistoryEntry: Identifiable, Sendable {
    var id = UUID()
    var date: Date
    var original: String
    var translated: String
    /// Heard in the iPhone's sound rather than read on its screen.
    var isSpeech = false
    /// The language it was translated into.
    var target = ""
}

/// State for the Mac app. Everything is in memory; nothing is written to disk.
@MainActor
@Observable
final class MacSession {
    enum Phase: Equatable {
        case idle, starting, live
        case failed(String)
    }

    static let retention: TimeInterval = 15 * 60

    private(set) var devices: [CaptureDeviceOption] = []
    /// nil while the cable is chosen but no iPhone is plugged in.
    var selectedDeviceID: String? {
        didSet { if let selectedDeviceID { prefersCable = !Self.isAirPlay(selectedDeviceID) } }
    }
    private var prefersCable = false
    private static func isAirPlay(_ id: String) -> Bool {
        id == CaptureDeviceOption.movaAirPlay.id || id == CaptureDeviceOption.airPlay.id
    }

    /// Uses the cable, and waits for an iPhone if none is plugged in yet.
    func chooseCable() {
        prefersCable = true
        selectedDeviceID = nil
        refreshDevices()
    }

    var selectedDevice: CaptureDeviceOption? { devices.first { $0.id == selectedDeviceID } }
    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { FeedWindowController.shared.setLive(phase == .live) } }
    }
    private(set) var languages: [LanguageChoice] = []

    var sourceCode: String? {
        didSet { UserDefaults.standard.set(sourceCode ?? "", forKey: "mac.source"); languagesChanged() }
    }
    var targetCode: String {
        didSet { UserDefaults.standard.set(targetCode, forKey: "mac.target"); languagesChanged() }
    }

    /// Translations drawn over the iPhone picture. Off by default: the transcript shows them.
    var showsOverlay: Bool = UserDefaults.standard.object(forKey: "mac.overlay") as? Bool ?? false {
        didSet { if !Benchmark.isRunning { UserDefaults.standard.set(showsOverlay, forKey: "mac.overlay") } }
    }
    /// Behind the iPhone in the clean feed: black, or green for OBS's Chroma Key filter.
    var feedBackground: String = UserDefaults.standard.string(forKey: "mac.feed.background") ?? "black" {
        didSet { UserDefaults.standard.set(feedBackground, forKey: "mac.feed.background") }
    }
    /// Whether the clean feed window is open, so the main window can say where the picture went.
    var feedOpen = false
    /// The feed is the preview inside the main window, rather than a separate off-screen window.
    var feedCombined: Bool = UserDefaults.standard.object(forKey: "mac.feed.combined") as? Bool ?? true {
        didSet {
            if !Benchmark.isRunning { UserDefaults.standard.set(feedCombined, forKey: "mac.feed.combined") }
            FeedWindowController.shared.modeChanged()
        }
    }
    /// Speak new translations in the target language.
    var readsAloud: Bool = UserDefaults.standard.bool(forKey: "mac.readAloud") {
        didSet {
            UserDefaults.standard.set(readsAloud, forKey: "mac.readAloud")
            if !readsAloud { speaker.stop() }
        }
    }
    /// Keep the Mova window above other apps, for playing a game in another window.
    var keepsOnTop: Bool = UserDefaults.standard.bool(forKey: "mac.keepOnTop") {
        didSet {
            UserDefaults.standard.set(keepsOnTop, forKey: "mac.keepOnTop")
            MainWindowLevel.apply(floating: keepsOnTop)
        }
    }
    /// Start by itself when an iPhone is on the cable: when Mova opens, or when it's plugged in.
    var startsWithCable: Bool = UserDefaults.standard.object(forKey: "mac.startsWithCable") as? Bool ?? true {
        didSet { UserDefaults.standard.set(startsWithCable, forKey: "mac.startsWithCable") }
    }
    /// Cabled iPhones already seen, so each one starts once per connection and Stop stays stopped.
    private var knownPhones: Set<String> = []
    private var isReady = false
    private var lastStopped = Date.distantPast
    private let speaker = TranslationSpeaker()

    // MARK: OBS
    let obs = OBSOverlayServer()
    /// Live subtitles for an OBS Browser Source, on this Mac only.
    var obsEnabled: Bool = UserDefaults.standard.object(forKey: "mac.obs") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(obsEnabled, forKey: "mac.obs")
            obsEnabled ? obs.start() : obs.stop()
            publishOverlays()
        }
    }
    /// Why the OBS page isn't available, while it isn't.
    private(set) var obsProblem: String?
    var obsStyle: String = UserDefaults.standard.string(forKey: "mac.obs.style") ?? "bar" {
        didSet { UserDefaults.standard.set(obsStyle, forKey: "mac.obs.style") }
    }
    var obsSize: Double = UserDefaults.standard.object(forKey: "mac.obs.size") as? Double ?? 46 {
        didSet { UserDefaults.standard.set(obsSize, forKey: "mac.obs.size") }
    }
    var obsShowsOriginal: Bool = UserDefaults.standard.bool(forKey: "mac.obs.original") {
        didSet { UserDefaults.standard.set(obsShowsOriginal, forKey: "mac.obs.original") }
    }
    /// The address to paste into OBS › Sources › Browser.
    var obsURL: String {
        var url = OBSOverlayServer.pageURL + "?style=\(obsStyle)&size=\(Int(obsSize))"
        if obsShowsOriginal { url += "&original=1" }
        return url
    }

    func copyOBSURL() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(obsURL, forType: .string)
    }
    /// The last frame that was read, for a translated screenshot.
    private var lastImage: CGImage?
    var canSaveScreenshot: Bool { lastImage != nil && phase == .live }
    /// Freeze: the last frame that was read stays on screen with its translations, so they can be
    /// read and zoomed. Reading stops meanwhile; translations already asked for still arrive.
    private(set) var frozenImage: CGImage?
    var isFrozen: Bool { frozenImage != nil }
    var canFreeze: Bool { lastImage != nil && phase == .live && !isHeld }

    func setFrozen(_ frozen: Bool) {
        guard frozen != isFrozen else { return }
        if frozen {
            guard canFreeze, let image = lastImage else { return }
            choosingArea = false
            frozenImage = image
        } else {
            frozenImage = nil
        }
        syncReading()
    }

    /// Reading pauses while held or frozen and is on otherwise. It reads the state when it runs, so
    /// quick changes always end on the latest one. Resuming reads the screen again at once.
    private func syncReading() {
        Task { await pipeline.setHeld(isHeld || isFrozen) }
    }

    /// Hold translation: the iPhone keeps showing, but nothing is read or translated.
    private(set) var isHeld = false

    func setHeld(_ held: Bool) {
        frozenImage = nil
        isHeld = held
        let queue = queue
        if held {
            revision += 1
            overlays = []
            pendingTranslations = 0
            firstSeen.removeAll()
        }
        syncReading()
        if held { Task { await queue.want([]) } }
        held ? stopSpeech() : startSpeech()
    }
    // MARK: Glossary

    private(set) var glossary: [GlossaryEntry] = MacSession.stored("mac.glossary") ?? [] {
        didSet {
            Self.store(glossary, "mac.glossary")
            Glossary.shared.set(glossary)
        }
    }
    /// The word being added or edited, and the window that shows its sheet.
    var glossaryDraft: GlossaryEntry?
    private(set) var glossaryPlace = GlossaryPlace.main

    func addToGlossary(original: String = "", in place: GlossaryPlace) {
        editGlossary(GlossaryEntry(original: original, translation: "", target: targetCode), in: place)
    }

    func editGlossary(_ entry: GlossaryEntry, in place: GlossaryPlace) {
        glossaryPlace = place
        glossaryDraft = entry
    }

    func saveToGlossary(_ entry: GlossaryEntry) {
        var entry = entry
        entry.original = entry.original.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.translation = entry.translation.trimmingCharacters(in: .whitespacesAndNewlines)
        let word = ScreenChangeTracker.normalize(entry.original)
        guard !word.isEmpty, !entry.translation.isEmpty else { return }
        // Editing replaces the old entry, and a word has one translation per language.
        let replaced = glossary.filter { $0.id == entry.id }
        glossary = glossary.filter {
            $0.id != entry.id && !($0.target == entry.target && ScreenChangeTracker.normalize($0.original) == word)
        } + [entry]
        translateAgain(textsWith: [entry] + replaced)
    }

    func removeFromGlossary(_ entry: GlossaryEntry) {
        glossary.removeAll { $0.id == entry.id }
        translateAgain(textsWith: [entry])
    }

    /// Bumped when translations already asked for are no longer wanted.
    private var revision = 0

    /// Forgets the translations a glossary change affects, and translates the screen again now,
    /// a frozen one too.
    private func translateAgain(textsWith entries: [GlossaryEntry]) {
        revision += 1
        let words = entries.map { ScreenChangeTracker.normalize($0.original) }
        func isAffected(_ text: String) -> Bool { words.contains { text.contains($0) } }
        translations = translations.filter { !isAffected($0.key) }
        translationOrder.removeAll { isAffected($0) }
        historyKeys = historyKeys.filter { !isAffected($0) }
        recentTexts.removeAll { isAffected(ScreenChangeTracker.normalize($0.original)) }
        if let lastRead { show(lastRead) }
    }

    /// For `Benchmark`: reads and translates the same screen from scratch.
    func translatesScreenAgain() {
        translations.removeAll()
        translationOrder.removeAll()
        recentTexts.removeAll()
        historyKeys.removeAll()
        Task { await pipeline.reset() }
    }

    // MARK: Area

    private var areas: ReadAreas = MacSession.stored("mac.areas") ?? ReadAreas()
    private var isLandscape: Bool { frameSize.map { $0.width > $0.height } ?? false }
    /// The part of the screen that's read, for the way the iPhone is held now. nil is all of it.
    var area: TextBox? { areas[isLandscape: isLandscape] }
    /// Drawing a new box over the iPhone.
    var choosingArea = false

    func setArea(_ area: TextBox?) {
        areas[isLandscape: isLandscape] = area
        Self.store(areas, "mac.areas")
        choosingArea = false
        overlays = []
        lastRead = nil
        Task { await pipeline.setAreas(areas) }
    }

    private static func stored<Value: Decodable>(_ key: String) -> Value? {
        guard !Benchmark.isRunning else { return nil }
        return UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    /// Test runs never change what you saved.
    private static func store(_ value: some Encodable, _ key: String) {
        guard !Benchmark.isRunning, let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    // MARK: Speech

    let speech = LiveSpeech()
    /// Translate what's said in the iPhone's sound, not just the text on its screen.
    var translatesSpeech: Bool = UserDefaults.standard.object(forKey: "mac.speech") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(translatesSpeech, forKey: "mac.speech")
            translatesSpeech ? startSpeech() : stopSpeech()
        }
    }
    /// Translate the text on the iPhone's screen. Off leaves only spoken translation.
    var translatesScreen: Bool = UserDefaults.standard.object(forKey: "mac.screen") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(translatesScreen, forKey: "mac.screen")
            if !translatesScreen {
                overlays = []
                Task { await queue.want([]) }
            } else {
                // Read the screen again now, not only when it next changes.
                Task { await pipeline.reset() }
            }
        }
    }
    /// The sentence being spoken now, updated as it's heard.
    private(set) var liveSpeech: SpeechLine?
    private(set) var speechProblem: String?
    private(set) var isListening = false
    /// The language the screen was last read in, used for speech when the source is Detect.
    private var screenLanguage: Locale.Language?
    private var speechLanguage: Locale.Language? { sourceLanguage ?? screenLanguage }
    private var speechLanguageInUse: Locale.Language?

    /// Starts listening when it can: translating, not held, sound reaching Mova, a language known.
    func startSpeech() {
        guard translatesSpeech, phase == .live, !isHeld else { return }
        guard usingReceiver || (!usingAirPlay) else {
            speechProblem = "Speech translation needs AirPlay to Mova or the cable. The Mac's own AirPlay Receiver doesn't share its sound."
            return
        }
        guard let language = speechLanguage else {
            speechProblem = nil
            return // starts once the screen's language is known, or a source is chosen
        }
        if isListening, let inUse = speechLanguageInUse, MacPipeline.sameLanguage(inUse, language) { return }
        if MacPipeline.sameLanguage(language, targetLanguage) { return }
        speechProblem = nil
        speechLanguageInUse = language
        isListening = true
        let speech = speech
        receiver.audio.setTap { speech.feed($0) }
        capture.setAudioTap { speech.feed($0) }
        speech.start(language: language, target: targetLanguage, onLine: { [weak self] line in
            await self?.heard(line)
        }, onProblem: { [weak self] message in
            await self?.speechFailed(message)
        }, onEnded: { [weak self] in
            await self?.speechEnded()
        })
    }

    func stopSpeech() {
        speech.stop()
        receiver.audio.setTap(nil)
        capture.setAudioTap(nil)
        isListening = false
        speechLanguageInUse = nil
        liveSpeech = nil
    }

    /// Recognition can end on its own (a long silence, a sound format change); pick it up again.
    private func speechEnded() {
        isListening = false
        speechLanguageInUse = nil
        liveSpeech = nil
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.startSpeech()
        }
    }

    private func speechFailed(_ message: String) {
        isListening = false
        speechLanguageInUse = nil
        speechProblem = message
    }

    private func heard(_ line: SpeechLine) {
        guard phase == .live, !isHeld else { return }
        if line.isFinal {
            liveSpeech = nil
            guard let translated = line.translated,
                  ScreenChangeTracker.normalize(translated) != ScreenChangeTracker.normalize(line.original) else { return }
            // Speech that's also subtitled on screen, or recognized twice, is one line.
            let recent = Date().addingTimeInterval(-15)
            guard !history.prefix(30).contains(where: { $0.date > recent && isSame($0, original: line.original, translated: translated) }) else { return }
            history.insert(HistoryEntry(date: .now, original: line.original, translated: translated, isSpeech: true, target: targetCode), at: 0)
            trimHistory()
            if obsEnabled { obs.publish(translated: translated, original: line.original) }
        } else {
            var next = line
            // Keep showing the last partial translation until a newer one arrives.
            if next.translated == nil, let current = liveSpeech, current.id == line.id { next.translated = current.translated }
            liveSpeech = next
            if obsEnabled, line.translated != nil, let translated = next.translated {
                obs.publish(translated: translated, original: line.original)
            }
        }
    }

    /// The iPhone's sound, played on this Mac.
    var volume: Double = UserDefaults.standard.object(forKey: "mac.volume") as? Double ?? 1 {
        didSet {
            UserDefaults.standard.set(volume, forKey: "mac.volume")
            capture.volume = Float(volume)
            receiver.audio.volume = Float(volume)
        }
    }
    var soundBlocked: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .denied }
    private(set) var overlays: [Overlay] = [] {
        didSet { if overlays != oldValue { publishOverlays() } }
    }
    private(set) var frameSize: CGSize?
    private(set) var history: [HistoryEntry] = []
    /// How long reading the last frame took.
    private(set) var latency: TimeInterval?
    /// On-screen texts still waiting for a translation.
    private(set) var pendingTranslations = 0
    /// How long the last translation took, from the frame that showed it.
    private(set) var translationLatency: TimeInterval?
    /// How far the picture trails the iPhone's capture clock (cable only).
    private(set) var pictureLag: TimeInterval?
    private var lagTask: Task<Void, Never>?
    static let historyLimit = 500

    /// The pair the system needs to download, as resolved variants.
    private(set) var missingPair: (source: Locale.Language, target: Locale.Language)?
    private(set) var unsupportedMessage: String?
    var downloadRequest: TranslationSession.Configuration?
    private(set) var downloadError: String?

    let capture = PhoneScreenCapture()
    let airPlay = AirPlayCapture()
    /// Mova's own AirPlay receiver. It advertises while Mova is open.
    let receiver = AirPlayReceiver.shared
    /// Which source is running, for the preview.
    private(set) var usingAirPlay = false
    private(set) var usingReceiver = false
    /// The name the iPhone shows under Screen Mirroring.
    private(set) var receiverName = AirPlayReceiver.storedName
    private(set) var receiverProblem: String?
    /// The iPhone that's mirroring to Mova, while it is.
    private(set) var mirroringFrom: String?
    private(set) var receiverMirroring = false
    private var pendingClient: String?
    private let pipeline = MacPipeline()
    private let queue = TranslationQueue()
    /// Translations by pair and text, so text already translated shows at once on every frame.
    private var translations: [String: String] = [:]
    private var translationOrder: [String] = []
    /// The last texts translated, to recognize them when they're read slightly differently.
    private var recentTexts: [(original: String, translated: String, target: String)] = []
    private static let translationLimit = 3000
    /// When each wanted text was first seen, for the translation latency readout.
    private var firstSeen: [String: Date] = [:]
    private var lastRead: ScreenRead?
    private var historyKeys: Set<String> = []
    private var pruneTask: Task<Void, Never>?
    private var connectObservers: [NSObjectProtocol] = []

    init() {
        let storedSource = UserDefaults.standard.string(forKey: "mac.source")
        sourceCode = (storedSource?.isEmpty ?? true) ? nil : storedSource
        targetCode = UserDefaults.standard.string(forKey: "mac.target")
            ?? Locale.current.language.languageCode?.identifier ?? "en"
        Glossary.shared.set(glossary)
    }

    // MARK: Startup

    func bootstrap() async {
        PhoneScreenDevices.allowScreenCaptureDevices()
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            connectObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDevices() }
            })
        }
        refreshDevices()
        startReceiver()
        MainWindowLevel.apply(floating: keepsOnTop)
        FeedMirror.shared.obs = obs
        obs.onProblem = { [weak self] problem in Task { @MainActor in self?.obsProblem = problem } }
        if obsEnabled { obs.start() }
        startPruning()
        await pipeline.setAreas(areas)
        await queue.setHandler { [weak self] event in
            await self?.handle(event)
        }
        await loadLanguages()
        isReady = !ProcessInfo.processInfo.arguments.contains("-MovaFeedSelfTest")
        refreshDevices()
        // iOS screen devices appear a moment after opting in, so look again.
        for delay in [0.5, 1.5, 3.0, 6.0] {
            try? await Task.sleep(for: .seconds(delay))
            refreshDevices()
        }
    }

    func refreshDevices() {
        let phones = PhoneScreenDevices.options()
        devices = [.movaAirPlay] + phones + [.airPlay]
        defer { startNewlyConnected(phones) }
        if let selectedDeviceID, devices.contains(where: { $0.id == selectedDeviceID }) { return }
        if phase == .live || phase == .starting {
            stop()
            lastStopped = .distantPast // unplugged, not stopped by you: plugging in starts again
            phase = .failed(PhoneCaptureError.deviceGone.localizedDescription)
        }
        // Someone who chose the cable stays on it, plugged in or not.
        selectedDeviceID = phones.first?.id ?? (prefersCable ? nil : CaptureDeviceOption.movaAirPlay.id)
    }

    private func startNewlyConnected(_ phones: [CaptureDeviceOption]) {
        guard isReady else { return }
        let new = phones.first { !knownPhones.contains($0.id) }
        knownPhones = Set(phones.map(\.id))
        // An iPhone can drop off and come back for a moment after Stop; that isn't a new connection.
        guard let new, startsWithCable, Date().timeIntervalSince(lastStopped) > 5 else { return }
        switch phase {
        case .live, .starting: return
        case .idle, .failed: break
        }
        selectedDeviceID = new.id
        start()
    }

    private func loadLanguages() async {
        let supported = await Self.systemLanguages()
        var seen = Set<String>()
        var choices: [LanguageChoice] = []
        for language in supported {
            let code = Self.code(for: language)
            guard seen.insert(code).inserted else { continue }
            choices.append(LanguageChoice(code: code, name: Self.name(for: code)))
        }
        languages = choices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        await pipeline.configure(source: sourceLanguage, target: targetLanguage)
    }

    // LanguageAvailability isn't Sendable, so it's created and used off the main actor.
    nonisolated private static func systemLanguages() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }

    /// Base code, plus the script for Chinese, where it changes what you read.
    nonisolated static func code(for language: Locale.Language) -> String {
        let base = language.languageCode?.identifier ?? language.minimalIdentifier
        if base == "zh" { return language.maximalIdentifier.contains("Hant") ? "zh-Hant" : "zh-Hans" }
        return base
    }

    nonisolated static func name(for code: String) -> String {
        switch code {
        case "zh-Hans": return "Chinese (Simplified)"
        case "zh-Hant": return "Chinese (Traditional)"
        default: return Locale.current.localizedString(forLanguageCode: code) ?? code
        }
    }

    var sourceLanguage: Locale.Language? { sourceCode.map { Locale.Language(identifier: $0) } }
    var targetLanguage: Locale.Language { Locale.Language(identifier: targetCode) }

    func swapLanguages() {
        guard let source = sourceCode else { return }
        let target = targetCode
        sourceCode = target
        targetCode = source
    }

    private func languagesChanged() {
        missingPair = nil
        unsupportedMessage = nil
        downloadError = nil
        overlays = []
        // What's under way or frozen was for the languages before.
        revision += 1
        lastRead = nil
        setFrozen(false)
        let source = sourceLanguage, target = targetLanguage
        let queue = queue
        Task {
            await pipeline.configure(source: source, target: target)
            await queue.want([])
        }
        screenLanguage = nil
        if isListening { stopSpeech() }
        startSpeech()
    }

    // MARK: Mova's AirPlay receiver

    func startReceiver() {
        receiver.setEventHandler { [weak self] event in
            Task { @MainActor in self?.receiverEvent(event) }
        }
        do {
            try receiver.start(name: receiverName)
            receiverProblem = nil
        } catch {
            receiverProblem = error.localizedDescription
        }
    }

    /// Renames the receiver. The iPhone sees the new name within a few seconds.
    /// Shows the "Rename AirPlay receiver" sheet over the main window.
    var renamingReceiver = false
    var defaultReceiverName: String { AirPlayReceiver.defaultName }

    func renameReceiver(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = trimmed.isEmpty ? AirPlayReceiver.defaultName : String(trimmed.prefix(60))
        guard next != receiverName || !receiver.isRunning else { return }
        AirPlayReceiver.storedName = next
        receiverName = next
        let wasLive = usingReceiver && phase == .live
        if wasLive { stop() }
        startReceiver()
    }

    private func receiverEvent(_ event: AirPlayReceiver.Event) {
        switch event {
        case .client(let name):
            pendingClient = name.isEmpty ? nil : name
        case .connected:
            break
        case .mirroring:
            receiverMirroring = true
            mirroringFrom = pendingClient ?? "iPhone"
            // Mirroring to Mova means you want it translated: switch to it and start.
            if !(usingReceiver && phase == .live) {
                if phase == .live || phase == .starting { stop() }
                selectedDeviceID = CaptureDeviceOption.movaAirPlay.id
                start()
            }
        case .disconnected:
            guard receiverMirroring else { return }
            receiverMirroring = false
            mirroringFrom = nil
            if usingReceiver, phase == .live {
                overlays = []
                lastRead = nil
                frameSize = nil
            }
        }
    }

    // MARK: Capture

    /// The iPhone was turned, or another one connected. Known before the screen is read, and also
    /// while reading is on hold.
    func pictureSizeChanged(_ size: CGSize) {
        guard phase == .live || phase == .starting else { return }
        frameSize = size
    }

    /// Changes with every Start and Stop, so a source that takes a moment to start can tell
    /// whether it's still wanted.
    private var startTicket = 0

    func start() {
        guard let deviceID = selectedDeviceID else {
            phase = .failed("Connect your iPhone with a cable, unlock it and tap Trust.")
            return
        }
        startTicket += 1
        let ticket = startTicket
        phase = .starting
        overlays = []
        let pipeline = pipeline
        usingAirPlay = deviceID == CaptureDeviceOption.airPlay.id
        usingReceiver = deviceID == CaptureDeviceOption.movaAirPlay.id
        if usingReceiver {
            if !receiver.isRunning { startReceiver() }
            receiver.audio.volume = Float(volume)
            receiver.startReading { [weak self] frame in
                guard let read = await pipeline.read(frame) else { return }
                await self?.apply(read)
            }
            phase = receiver.isRunning ? .live : .failed(receiverProblem ?? "Mova's AirPlay receiver isn't running.")
            startSpeech()
            return
        }
        if usingAirPlay {
            Task {
                do {
                    try await airPlay.start(onFrame: { [weak self] frame in
                        guard let read = await pipeline.read(frame) else { return }
                        await self?.apply(read)
                    }, onStop: { [weak self] _ in
                        Task { @MainActor in
                            guard let self, self.phase == .live else { return }
                            self.stop()
                            self.phase = .failed("AirPlay mirroring ended. Mirror the iPhone to this Mac again, then choose Start.")
                        }
                    })
                    guard ticket == startTicket else {
                        // Stopped, or switched to another source, while it was starting.
                        if !(usingAirPlay && phase != .idle) { airPlay.stop() }
                        return
                    }
                    phase = .live
                    startSpeech()
                } catch {
                    guard ticket == startTicket else { return }
                    airPlay.stop()
                    phase = .failed(error.localizedDescription)
                }
            }
            return
        }
        Task {
            do {
                try await capture.start(deviceID: deviceID) { [weak self] frame in
                    guard let read = await pipeline.read(frame) else { return }
                    await self?.apply(read)
                }
                guard ticket == startTicket else {
                    if usingAirPlay || usingReceiver || phase == .idle { capture.stop() }
                    return
                }
                capture.volume = Float(volume)
                phase = .live
                startSpeech()
                lagTask?.cancel()
                lagTask = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(1))
                        guard let self, self.phase == .live else { return }
                        self.pictureLag = self.capture.pictureLag
                    }
                }
            } catch {
                guard ticket == startTicket else { return }
                capture.stop()
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Goes live on frames that `Benchmark` plays, with no iPhone, receiver or server.
    func startBenchmark() async {
        await pipeline.configure(source: sourceLanguage, target: targetLanguage)
        await queue.setHandler { [weak self] event in await self?.handle(event) }
        let pipeline = pipeline
        capture.startReading { [weak self] frame in
            guard let read = await pipeline.read(frame) else { return }
            await self?.apply(read)
        }
        phase = .live
    }

    func stop() {
        lastStopped = .now
        startTicket += 1
        revision += 1
        if isHeld { setHeld(false) }
        stopSpeech()
        speechProblem = nil
        capture.stop()
        airPlay.stop()
        receiver.stopReading()
        speaker.stop()
        lastImage = nil
        lastRead = nil
        frozenImage = nil
        choosingArea = false
        syncReading() // stopping while frozen must not leave the next session paused
        obs.clear()
        lagTask?.cancel()
        pictureLag = nil
        phase = .idle
        overlays = []
        latency = nil
        translationLatency = nil
        pendingTranslations = 0
        firstSeen.removeAll()
        let queue = queue
        Task { await queue.want([]) }
    }

    private func apply(_ read: ScreenRead) {
        guard phase == .live || phase == .starting, !isHeld, frozenImage == nil else { return }
        lastImage = read.image
        if sourceLanguage == nil, screenLanguage == nil, let found = read.blocks.lazy.compactMap(\.source).first {
            screenLanguage = found
            startSpeech()
        }
        lastRead = read
        frameSize = read.imageSize
        latency = read.readTime
        show(read)
    }

    /// Lays out what was read, with the translations known so far, and asks for the rest.
    private func show(_ read: ScreenRead) {
        guard phase == .live || phase == .starting, !isHeld else { return }
        guard translatesScreen else {
            if !overlays.isEmpty { overlays = [] }
            return
        }
        let target = targetLanguage
        var jobs: [TranslationJob] = []
        var seen: [String: Int] = [:]
        var next: [Overlay] = []
        let now = Date()
        for block in read.blocks {
            let occurrence = seen[block.key, default: 0]
            seen[block.key] = occurrence + 1
            var overlay = Overlay(id: "\(block.key)#\(occurrence)", key: block.key, box: block.box,
                                  original: block.text, translated: nil)
            if let source = block.source {
                let job = TranslationJob(key: block.key, text: block.text, source: source, target: target,
                                         isNew: block.isNew, area: block.box.width * block.box.height,
                                         revision: revision)
                if let done = translations[job.cacheKey] {
                    overlay.translated = done
                } else if let done = knownTranslation(of: job.text) {
                    overlay.translated = done
                    remember(done, for: job.cacheKey)
                } else if occurrence == 0 {
                    jobs.append(job)
                    if firstSeen[job.cacheKey] == nil { firstSeen[job.cacheKey] = now }
                }
            }
            next.append(overlay)
        }
        if next != overlays { overlays = next }
        let wanted = Set(jobs.map(\.cacheKey))
        firstSeen = firstSeen.filter { wanted.contains($0.key) }
        pendingTranslations = jobs.count
        let queue = queue
        Task { await queue.want(jobs) }
    }

    private func handle(_ event: TranslationEvent) {
        switch event {
        case .translated(let job, let text):
            // Asked for before a change of glossary or language, or before Stop: out of date.
            guard job.revision == revision else { return }
            remember(text, for: job.cacheKey)
            recentTexts.append((job.text, text, targetCode))
            if recentTexts.count > 80 { recentTexts.removeFirst(recentTexts.count - 80) }
            if let seen = firstSeen.removeValue(forKey: job.cacheKey) {
                translationLatency = Date().timeIntervalSince(seen)
                pendingTranslations = max(0, pendingTranslations - 1)
            }
            var next = overlays
            for index in next.indices where next[index].key == job.key && next[index].translated == nil { next[index].translated = text }
            overlays = next
            // A "translation" that's the text itself (a name, a brand, a word both languages
            // share) adds nothing to the transcript.
            let unchanged = ScreenChangeTracker.normalize(text) == ScreenChangeTracker.normalize(job.text)
            // Once per text while it's in history, however often it comes back on screen.
            let listed = history.firstIndex { isSame($0, original: job.text, translated: text) }
            if let listed {
                // Already there. A glossary change corrects the line instead of adding another.
                if ScreenChangeTracker.normalize(history[listed].original) == job.key { history[listed].translated = text }
                historyKeys.insert(job.cacheKey)
            } else if !unchanged, historyKeys.insert(job.cacheKey).inserted {
                history.insert(HistoryEntry(date: .now, original: job.text, translated: text, target: targetCode), at: 0)
                trimHistory()
                if readsAloud, phase == .live, !isHeld { speaker.speak(text, language: job.target) }
                if obsEnabled, job.isNew { obs.publish(translated: text, original: job.text) }
            }
            // Another language on the same screen can still need its download.
            if let pair = missingPair, Self.code(for: pair.source) == Self.code(for: job.source),
               Self.code(for: pair.target) == Self.code(for: job.target) { missingPair = nil }
            unsupportedMessage = nil
        case .problem(.needsDownload(let source, let target)):
            if missingPair == nil { missingPair = (source, target) }
        case .problem(.unsupported(let source, let target)):
            unsupportedMessage = "\(source.displayName) to \(target.displayName) isn't supported on this Mac."
        case .problem(.failed(let reason)):
            if Benchmark.isRunning { print("     translation failed:", reason) }
            // Ask again shortly: a screen that doesn't change isn't read again for a while.
            let failed = revision
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.revision == failed, let read = self.lastRead else { return }
                self.show(read)
            }
        }
    }

    /// The same text as a line in the transcript, however it was read or whichever language it
    /// was taken for.
    private func isSame(_ entry: HistoryEntry, original: String, translated: String) -> Bool {
        guard entry.target == targetCode else { return false }
        if SameText.matches(entry.original, original) { return true }
        // Two readings that come out as the same sentence. Short ones ("OK") can be a coincidence.
        let result = ScreenChangeTracker.normalize(translated)
        return result.count >= 12 && result == ScreenChangeTracker.normalize(entry.translated)
    }

    /// The translation of the same text read slightly differently a moment ago, so it isn't
    /// sent to the translator again.
    private func knownTranslation(of text: String) -> String? {
        recentTexts.last { $0.target == targetCode && SameText.matches($0.original, text) }?.translated
    }

    private func remember(_ text: String, for key: String) {
        if translations[key] == nil {
            translationOrder.append(key)
            if translationOrder.count > Self.translationLimit {
                let drop = translationOrder.prefix(Self.translationLimit / 3)
                drop.forEach { translations[$0] = nil }
                translationOrder.removeFirst(drop.count)
            }
        }
        translations[key] = text
    }

    // MARK: Downloads

    var needsDownload: Bool { missingPair != nil }

    func requestDownload() {
        downloadError = nil
        guard let pair = missingPair else { return }
        if let current = downloadRequest,
           current.source.map({ LanguageVariants.same($0, pair.source) }) == true,
           current.target.map({ LanguageVariants.same($0, pair.target) }) == true {
            downloadRequest?.invalidate()
        } else {
            downloadRequest = TranslationSession.Configuration(source: pair.source, target: pair.target)
        }
    }

    func downloadFinished(_ error: Error?) async {
        if let error {
            downloadError = "The download didn't finish: \(error.localizedDescription)"
            return
        }
        await queue.reset()
        await pipeline.reset()
        guard let pair = missingPair else { return }
        if await LanguageVariants.resolve(pair.source, pair.target).status == .installed {
            missingPair = nil
        } else {
            downloadError = "macOS didn't download the languages. Download them in System Settings › General › Language & Region › Translation Languages, then try again."
        }
    }

    // MARK: History

    private func publishOverlays() {
        guard obsEnabled else { return }
        obs.publishOverlays(overlays.compactMap { overlay in overlay.translated.map { (overlay.box, $0) } })
    }

    // MARK: Saving

    /// Saves the iPhone's screen with its translations drawn on, as a PNG.
    func saveScreenshot() {
        guard let image = lastImage,
              let rendered = TranslatedScreenshot.render(image, overlays: overlays),
              let data = TranslatedScreenshot.pngData(rendered) else { return }
        _ = SavePanels.save(data: data, suggestedName: "Mova \(SavePanels.timestamp()).png", type: .png)
    }

    func copyHistory() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(HistoryExport.text(history), forType: .string)
    }

    func saveHistory() {
        guard let data = HistoryExport.text(history).data(using: .utf8) else { return }
        _ = SavePanels.save(data: data, suggestedName: "Mova translations \(SavePanels.timestamp()).txt", type: .plainText)
    }

    func clearHistory() {
        history.removeAll()
        historyKeys.removeAll()
    }

    private func trimHistory() {
        guard history.count > Self.historyLimit else { return }
        let removed = history.suffix(history.count - Self.historyLimit)
        history.removeLast(removed.count)
        forget(removed)
    }

    /// Lines that left the transcript can be listed again when their text comes back. Text still
    /// on the screen isn't coming back, so it's left alone.
    private func forget(_ entries: some Sequence<HistoryEntry>) {
        let words = Set(entries.map { ScreenChangeTracker.normalize($0.original) }).subtracting(overlays.map(\.key))
        guard !words.isEmpty else { return }
        func isForgotten(_ key: String) -> Bool { key.firstIndex(of: "|").map { words.contains(String(key[key.index(after: $0)...])) } ?? false }
        translations = translations.filter { !isForgotten($0.key) }
        translationOrder.removeAll { isForgotten($0) }
        historyKeys = historyKeys.filter { !isForgotten($0) }
        recentTexts.removeAll { words.contains(ScreenChangeTracker.normalize($0.original)) }
    }

    private func startPruning() {
        pruneTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                let cutoff = Date().addingTimeInterval(-Self.retention)
                let expired = self.history.filter { $0.date < cutoff }
                if !expired.isEmpty {
                    self.history.removeAll { $0.date < cutoff }
                    self.forget(expired)
                }
            }
        }
    }
}

extension Locale.Language {
    nonisolated var displayName: String {
        let code = MacSession.code(for: self)
        return MacSession.name(for: code)
    }
}
