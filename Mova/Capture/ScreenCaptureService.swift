import Foundation
import CoreGraphics
import CoreImage
import CoreMedia

/// A captured video frame, already throttled to the user's capture frequency.
nonisolated struct CapturedFrame: @unchecked Sendable {
    /// CGImage is immutable, so handing it between tasks is safe.
    let image: CGImage
    let time: Date
}

nonisolated enum CaptureEvent: @unchecked Sendable {
    case frame(CapturedFrame)
    /// Captured app audio. Mova's own audio is excluded at the source.
    case audio(CMSampleBuffer)
    case stopped(Error?)
}

nonisolated enum CaptureAvailability: Sendable, Equatable {
    case available
    /// Requires iOS 27 on a physical iPhone. ScreenCaptureKit isn't in the Simulator SDK.
    case requiresDevice
    case requiresNewerOS
    case notAllowed

    var explanation: String {
        switch self {
        case .available: "Screen capture is available."
        case .requiresDevice: "Screen and app-audio capture need a physical iPhone. The simulator can't capture other apps."
        case .requiresNewerOS: "Capturing app audio needs iOS 27. On iOS 26, choose Screen to translate other apps through a screen broadcast."
        case .notAllowed: "Screen recording is turned off on this iPhone, for example by Screen Time or a profile."
        }
    }
}

/// Starts and stops system screen capture. The concrete type depends on SDK and OS.
@MainActor
protocol ScreenCapturing: AnyObject {
    var availability: CaptureAvailability { get }
    /// Shows the system picker and starts capture once the user confirms.
    func start(captureAudio: Bool, framesPerSecond: Double) async throws -> AsyncStream<CaptureEvent>
    func stop() async
}

@MainActor
enum ScreenCaptureFactory {
    static func make() -> ScreenCapturing {
        #if canImport(ScreenCaptureKit) && !targetEnvironment(simulator)
        if #available(iOS 27.0, *) { return SCKScreenCapture() }
        return UnavailableScreenCapture(availability: .requiresNewerOS)
        #else
        return UnavailableScreenCapture(availability: .requiresDevice)
        #endif
    }
}

@MainActor
final class UnavailableScreenCapture: ScreenCapturing {
    let availability: CaptureAvailability
    init(availability: CaptureAvailability) { self.availability = availability }

    func start(captureAudio: Bool, framesPerSecond: Double) async throws -> AsyncStream<CaptureEvent> {
        throw CaptureError.unavailable(availability.explanation)
    }

    func stop() async {}
}

nonisolated enum CaptureError: LocalizedError {
    case unavailable(String)
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): message
        case .cancelled: "Screen capture wasn't started."
        case .failed(let message): message
        }
    }
}

#if canImport(ScreenCaptureKit) && !targetEnvironment(simulator)
import ScreenCaptureKit
import VideoToolbox

/// iOS 27 ScreenCaptureKit capture of the display the user picks in the system picker.
@available(iOS 27.0, *)
@MainActor
final class SCKScreenCapture: NSObject, ScreenCapturing, SCContentSharingPickerObserver {
    private var stream: SCStream?
    private var output: StreamOutput?
    private var pickerContinuation: CheckedContinuation<FilterBox, Error>?
    private var pickerToken = UUID()

    /// SCContentFilter isn't Sendable; it is created by the system and never mutated by Mova.
    private struct FilterBox: @unchecked Sendable { let filter: SCContentFilter }

    var availability: CaptureAvailability {
        SCContentSharingPicker.shared.isAvailable ? .available : .notAllowed
    }

    func start(captureAudio: Bool, framesPerSecond: Double) async throws -> AsyncStream<CaptureEvent> {
        guard availability == .available else { throw CaptureError.unavailable(availability.explanation) }
        let picker = SCContentSharingPicker.shared
        picker.add(self)
        picker.isActive = true
        defer { picker.remove(self) }

        let filter = try await withCheckedThrowingContinuation { continuation in
            pickerContinuation = continuation
            let token = UUID()
            pickerToken = token
            picker.present(using: .display)
            // If the system picker never answers (for example it couldn't be shown),
            // don't leave Mova spinning forever.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard let self, self.pickerToken == token else { return }
                self.resumePicker(.failure(CaptureError.failed("The screen sharing sheet didn't respond. Try again, and choose Start in the sheet.")))
            }
        }.filter

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = captureAudio
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 1
        // Half resolution is plenty for OCR and halves memory per frame.
        let scale = Double(filter.pointPixelScale) / 2
        configuration.width = Int(filter.contentRect.width * scale)
        configuration.height = Int(filter.contentRect.height * scale)

        let (events, continuation) = AsyncStream<CaptureEvent>.makeStream(bufferingPolicy: .bufferingNewest(4))
        let output = StreamOutput(continuation: continuation, framesPerSecond: framesPerSecond)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        let queue = DispatchQueue(label: "app.mova.capture", qos: .userInitiated)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
        if captureAudio { try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: queue) }
        try await stream.startCapture()
        self.stream = stream
        self.output = output
        return events
    }

    func stop() async {
        // Cancelling while the picker is up ends the pending start.
        resumePicker(.failure(CaptureError.cancelled))
        try? await stream?.stopCapture()
        output?.finish(nil)
        stream = nil
        output = nil
        SCContentSharingPicker.shared.isActive = false
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.resumePicker(.failure(CaptureError.cancelled)) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        let box = FilterBox(filter: filter)
        Task { @MainActor in self.resumePicker(.success(box)) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in self.resumePicker(.failure(CaptureError.failed(error.localizedDescription))) }
    }

    private func resumePicker(_ result: Result<FilterBox, Error>) {
        pickerContinuation?.resume(with: result)
        pickerContinuation = nil
    }
}

@available(iOS 27.0, *)
private final class StreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let continuation: AsyncStream<CaptureEvent>.Continuation
    private var throttle: FrameThrottle

    init(continuation: AsyncStream<CaptureEvent>.Continuation, framesPerSecond: Double) {
        self.continuation = continuation
        self.throttle = FrameThrottle(framesPerSecond: framesPerSecond)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            guard isCompleteFrame(sampleBuffer), throttle.shouldAccept(),
                  let pixelBuffer = sampleBuffer.imageBuffer else { return }
            // VideoToolbox converts on the CPU. A GPU-backed Core Image context would fail
            // once Mova is in the background, where iOS doesn't allow GPU work.
            var converted: CGImage?
            VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &converted)
            guard let cgImage = converted else { return }
            continuation.yield(.frame(CapturedFrame(image: cgImage, time: .now)))
        case .audio:
            continuation.yield(.audio(sampleBuffer))
        default:
            break
        }
    }

    /// Skips idle/blank frames so unchanged screens cost nothing.
    private func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete || status == .started
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.Code.missingBackgroundMode.rawValue {
            finish(CaptureError.failed("iOS stopped screen capture when Mova went to the background. This build is missing the screen-capture background mode."))
        } else {
            finish(error)
        }
    }

    func finish(_ error: Error?) {
        continuation.yield(.stopped(error))
        continuation.finish()
    }
}
#endif
