import ReplayKit
import CoreImage
import CoreMedia

/// The iOS 26 path for translating other apps: a ReplayKit Broadcast Upload Extension.
///
/// The system runs this extension in its own process while the user broadcasts the screen.
/// It runs the same pipeline as the iOS 27 ScreenCaptureKit path (throttle, frame
/// differencing, Vision OCR, paragraph grouping, new-text tracking), translates with an
/// installed language pair when it can, and hands results to the app through the App
/// Group mailbox. Nothing leaves the device. Broadcast extensions have a small memory
/// limit, so frames are downscaled, processed one at a time, and dropped while busy.
final class SampleHandler: RPBroadcastSampleHandler, @unchecked Sendable {
    // Mutable state below is guarded by `lock`. ReplayKit calls in from its own threads.
    private let lock = NSLock()
    private var throttle = FrameThrottle(framesPerSecond: 1)
    private var busy = false
    private var paused = false
    private var settings = BroadcastSettings.fallback
    private var lastMessage: String?

    private var mailbox: BroadcastMailbox?
    private var pipeline: BroadcastPipeline?
    private var observer: DarwinObserver?
    private var heartbeat: DispatchSourceTimer?
    private let context = CIContext(options: [.cacheIntermediates: false])

    /// Longest side of the image handed to OCR. Enough for body text on an iPhone screen.
    private let maxSide: CGFloat = 1600

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let mailbox = BroadcastMailbox.shared() else {
            finishBroadcastWithError(NSError(domain: "app.mova.broadcast", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Mova couldn't open the storage it shares with this broadcast. Reinstall Mova and try again."
            ]))
            return
        }
        let settings = mailbox.readSettings() ?? .fallback
        let pipeline = BroadcastPipeline(mailbox: mailbox, settings: settings)
        lock.withLock {
            self.mailbox = mailbox
            self.pipeline = pipeline
            self.settings = settings
            self.throttle = FrameThrottle(framesPerSecond: settings.framesPerSecond)
        }
        observer = DarwinObserver(names: [BroadcastShared.settingsChanged]) { [weak self] _ in
            self?.reloadSettings()
        }
        startHeartbeat()
        publish(.running)
    }

    override func broadcastPaused() {
        lock.withLock { paused = true }
        publish(.paused)
    }

    override func broadcastResumed() {
        lock.withLock { paused = false }
        publish(.running)
    }

    override func broadcastFinished() {
        heartbeat?.cancel()
        heartbeat = nil
        observer = nil
        let pipeline = lock.withLock { self.pipeline }
        publish(.idle)
        Task { await pipeline?.close() }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }
        // Decide synchronously, so frames that won't be used are dropped without any work.
        let accepted: BroadcastPipeline? = lock.withLock {
            guard !busy, !paused, settings.shouldProcessFrames(), let pipeline, throttle.shouldAccept() else { return nil }
            busy = true
            return pipeline
        }
        guard let pipeline = accepted else { return }
        guard let frame = makeImage(sampleBuffer) else {
            lock.withLock { busy = false }
            return
        }
        Task { [weak self] in
            let outcome = await pipeline.process(frame)
            guard let self else { return }
            let changedMessage: Bool = self.lock.withLock {
                self.busy = false
                defer { self.lastMessage = outcome.message }
                return outcome.message != self.lastMessage
            }
            if outcome.posted { DarwinNotifier.post(BroadcastShared.itemsChanged) }
            if changedMessage { self.publish(.running) }
        }
    }

    // MARK: Helpers

    private func makeImage(_ sampleBuffer: CMSampleBuffer) -> FrameImage? {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        var image = CIImage(cvPixelBuffer: pixels)
        if let raw = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
           let orientation = CGImagePropertyOrientation(rawValue: raw.uint32Value) {
            image = image.oriented(orientation)
        }
        let side = max(image.extent.width, image.extent.height)
        if side > maxSide {
            let scale = maxSide / side
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        guard let cgImage = context.createCGImage(image, from: image.extent) else { return nil }
        return FrameImage(image: cgImage)
    }

    private func reloadSettings() {
        guard let mailbox = lock.withLock({ self.mailbox }), let new = mailbox.readSettings() else { return }
        let pipeline: BroadcastPipeline? = lock.withLock {
            if new.framesPerSecond != settings.framesPerSecond {
                throttle = FrameThrottle(framesPerSecond: new.framesPerSecond)
            }
            settings = new
            return self.pipeline
        }
        Task { await pipeline?.update(new) }
    }

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let phase: BroadcastPhase = self.lock.withLock { self.paused ? .paused : .running }
            self.publish(phase, notify: false)
        }
        timer.resume()
        heartbeat = timer
    }

    private func publish(_ phase: BroadcastPhase, notify: Bool = true) {
        let (mailbox, message) = lock.withLock { (self.mailbox, self.lastMessage) }
        try? mailbox?.writeStatus(BroadcastStatus(phase: phase, heartbeat: .now, message: phase == .idle ? nil : message))
        if notify { DarwinNotifier.post(BroadcastShared.statusChanged) }
    }
}

/// CGImage is immutable, so passing it to the pipeline actor is safe.
nonisolated struct FrameImage: @unchecked Sendable {
    let image: CGImage
}
