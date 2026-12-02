import AVFoundation
import CoreMediaIO
import VideoToolbox

/// A device the Mac can read the iPhone's screen from.
nonisolated struct CaptureDeviceOption: Identifiable, Hashable, Sendable {
    /// The AirPlay mirror, wireless. Always offered; it works once the iPhone mirrors to this Mac.
    static let airPlay = CaptureDeviceOption(id: "airplay", name: "Mac's AirPlay Receiver", isPhoneScreen: true)
    /// Mova's own AirPlay receiver, which the iPhone lists under its own name.
    static let movaAirPlay = CaptureDeviceOption(id: "mova-airplay", name: "AirPlay to Mova (wireless)", isPhoneScreen: true)
    var isAirPlay: Bool { id == Self.airPlay.id || id == Self.movaAirPlay.id }

    var id: String
    var name: String
    /// An iOS screen device (what QuickTime lists as the iPhone), rather than a webcam or capture card.
    var isPhoneScreen: Bool
}

/// Reads an iPhone's screen over USB.
///
/// macOS exposes the screen of a cable-connected, trusted iPhone as an AVFoundation capture
/// device once an app opts in through CoreMediaIO's `kCMIOHardwarePropertyAllowScreenCaptureDevices`.
/// That's the mechanism QuickTime's New Movie Recording uses. Nothing runs on the iPhone itself.
nonisolated enum PhoneScreenDevices {
    /// Opts this process in to iOS screen devices. They appear a moment later, not immediately.
    static func allowScreenCaptureDevices() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil,
                                  UInt32(MemoryLayout<UInt32>.size), &allow)
    }

    static func discover() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: nil, position: .unspecified)
            .devices
            .filter { $0.hasMediaType(.video) || $0.hasMediaType(.muxed) }
    }

    static func isPhoneScreen(_ device: AVCaptureDevice) -> Bool {
        device.modelID == "iOS Device" || device.hasMediaType(.muxed)
    }

    static func options() -> [CaptureDeviceOption] {
        discover()
            // Only iPhone screens. Webcams, virtual cameras and Continuity Camera show a camera
            // image, not the phone's screen, so they aren't offered.
            .filter(isPhoneScreen)
            .map { CaptureDeviceOption(id: $0.uniqueID, name: $0.localizedName, isPhoneScreen: true) }
    }
}

nonisolated enum PhoneCaptureError: LocalizedError {
    case cameraDenied, deviceGone, cannotAdd

    var errorDescription: String? {
        switch self {
        case .cameraDenied: "Mova needs camera access to read your iPhone's screen. Allow it in System Settings › Privacy & Security › Camera."
        case .deviceGone: "The iPhone disconnected. Plug it in again, unlock it and choose Refresh."
        case .cannotAdd: "macOS didn't let Mova read this device. Close QuickTime or any other app using the iPhone's screen, then try again."
        }
    }
}

/// AVCaptureSession wrapper. Frames are throttled, dropped while one is being processed,
/// and converted to CGImage on the CPU with VideoToolbox before crossing into async code.
nonisolated final class PhoneScreenCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    /// The picture, drawn the moment each frame arrives. An AVCaptureVideoPreviewLayer
    /// presents frames on the session's clock and lagged visibly behind the sound; this is
    /// how low-latency mirroring apps such as MirrorAct do it.
    let displayLayer = AVSampleBufferDisplayLayer()
    private let queue = DispatchQueue(label: "app.mova.mac.capture", qos: .userInteractive)
    /// Converting a frame for OCR happens here, never on the frame queue.
    private let convertQueue = DispatchQueue(label: "app.mova.mac.convert", qos: .userInitiated)
    /// How far the newest frame trails the capture clock, in seconds.
    private var lagSamples: [Double] = []
    var pictureLag: Double? {
        lock.withLock { lagSamples.isEmpty ? nil : lagSamples.sorted()[lagSamples.count / 2] }
    }
    private let lock = NSLock()
    private var throttle = FrameThrottle(framesPerSecond: 1.5)
    private var busy = false
    private var handler: (@Sendable (CGImage) async -> Void)?
    /// Plays the iPhone's sound. While a Mac reads an iPhone's screen, iOS sends the phone's
    /// audio to the Mac and mutes its own speaker (QuickTime behaves the same), so without
    /// this output the sound would simply be gone.
    private let audioPreview = AVCaptureAudioPreviewOutput()
    /// The same sound as PCM, for speech translation.
    private let audioData = AVCaptureAudioDataOutput()
    private let audioQueue = DispatchQueue(label: "app.mova.mac.capture.audio", qos: .userInitiated)
    private var audioTap: (@Sendable (AVAudioPCMBuffer) -> Void)?

    func setAudioTap(_ tap: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        lock.withLock { audioTap = tap }
    }

    /// 0…1. Safe to set from any thread.
    var volume: Float {
        get { audioPreview.volume }
        set { audioPreview.volume = newValue }
    }

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = .black
    }

    static func requestCameraAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    func start(deviceID: String, framesPerSecond: Double, onFrame: @escaping @Sendable (CGImage) async -> Void) async throws {
        guard await Self.requestCameraAccess() else { throw PhoneCaptureError.cameraDenied }
        // The sound arrives as an audio capture stream, which macOS gates behind microphone
        // access. Without it the screen still works; only the sound is missing.
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        guard let device = AVCaptureDevice(uniqueID: deviceID) else { throw PhoneCaptureError.deviceGone }
        lock.withLock {
            handler = onFrame
            throttle = FrameThrottle(framesPerSecond: framesPerSecond)
            busy = false
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    try configure(device)
                    session.startRunning()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() {
        lock.withLock { handler = nil; lagSamples.removeAll() }
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
            session.beginConfiguration()
            session.inputs.forEach { session.removeInput($0) }
            session.outputs.forEach { session.removeOutput($0) }
            session.commitConfiguration()
        }
    }

    private func configure(_ device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw PhoneCaptureError.cannotAdd }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        // No videoSettings: frames stay in the phone's own format, so nothing is converted per
        // frame. Only the few frames that are read get converted, for OCR.
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw PhoneCaptureError.cannotAdd }
        session.addOutput(output)
        // The iPhone device is muxed: its input carries the audio stream too.
        if device.hasMediaType(.muxed) || device.hasMediaType(.audio), session.canAddOutput(audioPreview) {
            audioPreview.outputDeviceUniqueID = nil // the Mac's current output (speakers or headphones)
            session.addOutput(audioPreview)
            if session.canAddOutput(audioData) {
                audioData.setSampleBufferDelegate(self, queue: audioQueue)
                session.addOutput(audioData)
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioData {
            if let tap = lock.withLock({ audioTap }), let pcm = LiveSpeech.pcmBuffer(from: sampleBuffer) { tap(pcm) }
            return
        }
        // 1. The picture: show it now, not at its presentation time.
        Self.displayImmediately(sampleBuffer)
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        // While the clean feed is open, only it draws the picture.
        if !FeedMirror.shared.enqueue(sampleBuffer) { renderer.enqueue(sampleBuffer) }
        recordLag(sampleBuffer)

        // 2. Reading: at most a few frames a second, one at a time, converted off this queue.
        let handler: (@Sendable (CGImage) async -> Void)? = lock.withLock {
            guard let handler, !busy, throttle.shouldAccept() else { return nil }
            busy = true
            return handler
        }
        guard let handler, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            if handler != nil { lock.withLock { busy = false } }
            return
        }
        nonisolated(unsafe) let buffer = pixelBuffer
        convertQueue.async { [self] in
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
            guard let image else {
                lock.withLock { busy = false }
                return
            }
            Task { [self] in
                await handler(image)
                lock.withLock { busy = false }
            }
        }
    }

    private func recordLag(_ sampleBuffer: CMSampleBuffer) {
        guard let clock = session.synchronizationClock else { return }
        let lag = CMTimeGetSeconds(CMTimeSubtract(CMClockGetTime(clock), sampleBuffer.presentationTimeStamp))
        guard lag.isFinite, lag >= 0, lag < 5 else { return }
        lock.withLock {
            lagSamples.append(lag)
            if lagSamples.count > 60 { lagSamples.removeFirst(lagSamples.count - 60) }
        }
    }

    static func displayImmediately(_ sampleBuffer: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
              CFArrayGetCount(attachments) > 0 else { return }
        let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dictionary,
                             Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
}
