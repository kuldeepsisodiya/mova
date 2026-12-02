import AVKit
import AVFoundation
import CoreMedia
import UIKit
import SwiftUI

/// Shows the latest translation in a system Picture in Picture window, which iOS keeps on
/// screen over other apps. This is the only public way for an iOS app to draw over
/// other apps.
///
/// How it works: each translation is drawn on the CPU into a `CVPixelBuffer` and enqueued
/// as one video frame on an `AVSampleBufferDisplayLayer`. That layer is the PiP content
/// source (`AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer:playbackDelegate:)`,
/// iOS 15+). The stream is reported as live, so the window has no scrubber.
///
/// Keeping PiP up also keeps Mova running in front of iOS's background limits, which helps
/// screen capture survive while you use another app.
@MainActor
@Observable
final class PictureInPictureSubtitles: NSObject {
    private(set) var isActive = false
    private(set) var isPossible = false
    private(set) var problem: String?

    @ObservationIgnored let displayLayer = AVSampleBufferDisplayLayer()
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var possibleObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastDrawn: (String, String?)?

    /// The frame size. A wide subtitle shape: PiP takes its aspect ratio from the video.
    nonisolated static let frameSize = CGSize(width: 960, height: 360)

    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
        if let timebase {
            CMTimebaseSetTime(timebase, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(timebase, rate: 1)
            displayLayer.controlTimebase = timebase
        }
    }

    /// Sets up the controller so PiP can start, and starts automatically when you leave Mova.
    func prepare() {
        guard Self.isSupported else {
            problem = "Picture in Picture isn't available on this device."
            return
        }
        configureAudioSession()
        if controller == nil {
            let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            controller.canStartPictureInPictureAutomaticallyFromInline = true
            possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
                let possible = controller.isPictureInPicturePossible
                Task { @MainActor in self?.isPossible = possible }
            }
            self.controller = controller
        }
        if lastDrawn == nil {
            show(translation: "Translations appear here", original: "Mova keeps translating while you use other apps")
        }
    }

    func start() {
        prepare()
        guard let controller else { return }
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        } else {
            // Possible flips to true a moment after the first frame is enqueued.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                if controller.isPictureInPicturePossible { controller.startPictureInPicture() }
                else { self.problem = "iOS didn't allow Picture in Picture right now. Try again from Mova." }
            }
        }
    }

    func stop() {
        controller?.stopPictureInPicture()
    }

    /// Tears down so PiP no longer starts automatically.
    func disable() {
        controller?.stopPictureInPicture()
        controller = nil
        possibleObservation = nil
        isPossible = false
    }

    func show(translation: String, original: String?) {
        if let last = lastDrawn, last.0 == translation, last.1 == original { return }
        lastDrawn = (translation, original)
        guard let buffer = Self.render(translation: translation, original: original),
              let sample = Self.sampleBuffer(from: buffer) else { return }
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
    }

    private func configureAudioSession() {
        // PiP needs an active playback-capable audio session. Microphone mode already set
        // .playAndRecord, which qualifies. Otherwise mix with the other app's sound, so a game
        // or video keeps playing normally.
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try? session.setActive(true)
    }

    // MARK: Drawing

    nonisolated static func render(translation: String, original: String?) -> CVPixelBuffer? {
        let size = frameSize
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer), width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        // UIKit drawing uses a top-left origin.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        UIColor.black.setFill()
        context.fill(CGRect(origin: .zero, size: size))

        let inset: CGFloat = 36
        let width = size.width - inset * 2
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.lineSpacing = 4

        var originalHeight: CGFloat = 0
        if let original, !original.isEmpty {
            let originalText = NSAttributedString(string: original, attributes: [
                .font: UIFont.systemFont(ofSize: 30, weight: .regular),
                .foregroundColor: UIColor(white: 1, alpha: 0.55),
                .paragraphStyle: paragraph,
            ])
            originalHeight = min(80, originalText.boundingRect(with: CGSize(width: width, height: 80),
                                                               options: [.usesLineFragmentOrigin], context: nil).height)
            originalText.draw(with: CGRect(x: inset, y: size.height - inset - originalHeight, width: width, height: originalHeight),
                              options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }

        // The translation gets the rest, shrinking the font until it fits.
        let available = CGRect(x: inset, y: inset, width: width, height: size.height - inset * 2 - originalHeight - (originalHeight > 0 ? 16 : 0))
        var fontSize: CGFloat = 64
        var text = NSAttributedString()
        while fontSize >= 28 {
            text = NSAttributedString(string: translation, attributes: [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph,
            ])
            let needed = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin], context: nil).height
            if needed <= available.height { break }
            fontSize -= 4
        }
        text.draw(with: available, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        return pixelBuffer
    }

    nonisolated static func sampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                 formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

extension PictureInPictureSubtitles: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.isActive = true; self.problem = nil }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.isActive = false }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: any Error) {
        let message = error.localizedDescription
        Task { @MainActor in self.isActive = false; self.problem = "Picture in Picture didn't start: \(message)" }
    }
}

extension PictureInPictureSubtitles: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {}

    /// Live: no start or end, so the window shows no scrubber.
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { false }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping @Sendable () -> Void) {
        completionHandler()
    }
}

/// Hosts the display layer in the window. PiP needs its source layer in the view hierarchy.
/// It's drawn as a small preview, so the inline source is real, not hidden.
struct PictureInPictureSourceView: UIViewRepresentable {
    let pip: PictureInPictureSubtitles

    func makeUIView(context: Context) -> LayerHost {
        let view = LayerHost()
        view.hosted = pip.displayLayer
        return view
    }

    func updateUIView(_ uiView: LayerHost, context: Context) {}

    final class LayerHost: UIView {
        var hosted: CALayer? {
            didSet {
                oldValue?.removeFromSuperlayer()
                if let hosted { layer.addSublayer(hosted) }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            hosted?.frame = bounds
        }
    }
}
