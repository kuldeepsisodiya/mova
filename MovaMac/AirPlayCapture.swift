import AVFoundation
import ScreenCaptureKit
import VideoToolbox

nonisolated enum AirPlayCaptureError: LocalizedError {
    case notMirroring, permission(String)

    var errorDescription: String? {
        switch self {
        case .notMirroring:
            "Mirror your iPhone to this Mac first. On the iPhone, open Control Center, tap Screen Mirroring and choose this Mac. If the Mac isn't listed, turn on AirPlay Receiver in System Settings › General › AirDrop & Handoff."
        case .permission(let detail):
            "Mova needs screen recording to read the AirPlay window. Allow it in System Settings › Privacy & Security › Screen & System Audio Recording, then try again. (\(detail))"
        }
    }
}

/// Reads an iPhone that's mirrored to this Mac over AirPlay.
///
/// macOS shows an AirPlay mirror in a window owned by its AirPlay Receiver
/// (`com.apple.AirPlayUIAgent`). Mova captures that one window with ScreenCaptureKit, so no
/// cable is needed. AirPlay already plays the iPhone's sound on the Mac.
///
/// Frames go two ways: every frame to a display layer for a smooth preview, and at most
/// `framesPerSecond` frames, one at a time, to the reading pipeline.
nonisolated final class AirPlayCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let receiverBundleID = "com.apple.AirPlayUIAgent"

    let displayLayer = AVSampleBufferDisplayLayer()
    private let queue = DispatchQueue(label: "app.mova.mac.airplay", qos: .userInitiated)
    private let lock = NSLock()
    private var stream: SCStream?
    private var throttle = FrameThrottle(framesPerSecond: 4)
    private var busy = false
    private var handler: (@Sendable (CGImage) async -> Void)?
    private var onStop: (@Sendable (Error?) -> Void)?

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = .black
    }

    /// The AirPlay mirror window, if one is on screen. The largest one wins.
    static func mirrorWindow() async throws -> SCWindow? {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw AirPlayCaptureError.permission(error.localizedDescription)
        }
        return content.windows
            .filter { $0.owningApplication?.bundleIdentifier == receiverBundleID && $0.frame.width > 200 && $0.frame.height > 200 }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    func start(framesPerSecond: Double,
               onFrame: @escaping @Sendable (CGImage) async -> Void,
               onStop: @escaping @Sendable (Error?) -> Void) async throws {
        guard let window = try await Self.mirrorWindow() else { throw AirPlayCaptureError.notMirroring }
        lock.withLock {
            handler = onFrame
            self.onStop = onStop
            throttle = FrameThrottle(framesPerSecond: framesPerSecond)
            busy = false
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = Double(filter.pointPixelScale)
        configuration.width = Int(filter.contentRect.width * scale)
        configuration.height = Int(filter.contentRect.height * scale)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        // Smooth enough for the preview. Reading is throttled separately.
        // Every frame the mirror draws, with the smallest queue ScreenCaptureKit allows, so the
        // preview stays as close as possible to the sound AirPlay is already playing.
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.queueDepth = 3
        configuration.showsCursor = false
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        lock.withLock { self.stream = stream }
    }

    func stop() {
        let stream: SCStream? = lock.withLock {
            handler = nil
            onStop = nil
            defer { self.stream = nil }
            return self.stream
        }
        Task { try? await stream?.stopCapture() }
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, Self.isComplete(sampleBuffer),
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        PhoneScreenCapture.displayImmediately(sampleBuffer)
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        if !FeedMirror.shared.enqueue(sampleBuffer) { renderer.enqueue(sampleBuffer) }

        let handler: (@Sendable (CGImage) async -> Void)? = lock.withLock {
            guard let handler, !busy, throttle.shouldAccept() else { return nil }
            busy = true
            return handler
        }
        guard let handler else { return }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &image)
        guard let image else {
            lock.withLock { busy = false }
            return
        }
        Task { [self] in
            await handler(image)
            lock.withLock { busy = false }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let onStop = lock.withLock { self.onStop }
        onStop?(error)
    }

    /// Idle frames repeat the last image; only complete ones are new.
    private static func isComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }
}
