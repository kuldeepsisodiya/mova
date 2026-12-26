import AppKit
import AVFoundation
import CoreText
import UniformTypeIdentifiers
import CoreImage

/// Reads new translations aloud in the target language.
///
/// Latest wins: the line being spoken finishes, then only the newest waiting line is read.
/// Lines in between are skipped, so the voice never falls behind the screen.
@MainActor
final class TranslationSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var waiting: AVSpeechUtterance?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, language: Locale.Language) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(for: language)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        if synthesizer.isSpeaking {
            waiting = utterance
        } else {
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        waiting = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speakWaiting() }
    }

    private func speakWaiting() {
        guard let next = waiting, !synthesizer.isSpeaking else { return }
        waiting = nil
        synthesizer.speak(next)
    }

    /// The best installed voice for the language: the region's own if there is one.
    static func voice(for language: Locale.Language) -> AVSpeechSynthesisVoice? {
        let code = language.languageCode?.identifier ?? language.minimalIdentifier
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(code) }
        let preferred = voices.sorted { $0.quality.rawValue > $1.quality.rawValue }
        if let region = Locale.current.region?.identifier,
           let local = preferred.first(where: { $0.language.hasSuffix(region) }) {
            return local
        }
        return preferred.first ?? AVSpeechSynthesisVoice(language: code)
    }
}

/// Draws the iPhone frame with its translations on top, as Mova shows it.
nonisolated enum TranslatedScreenshot {
    static func render(_ image: CGImage, overlays: [Overlay]) -> CGImage? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let size = CGSize(width: width, height: height)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        // Boxes are normalized with a top-left origin; Core Graphics is bottom-left.
        for overlay in overlays {
            guard let text = overlay.translated else { continue }
            let rect = CGRect(x: overlay.box.x * size.width,
                              y: (1 - overlay.box.y - overlay.box.height) * size.height,
                              width: max(overlay.box.width * size.width, 40),
                              height: max(overlay.box.height * size.height, 24))
                .insetBy(dx: -6, dy: -3)
            context.setFillColor(CGColor(gray: 1, alpha: 0.94))
            context.addPath(CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil))
            context.fillPath()
            draw(text, in: rect.insetBy(dx: 6, dy: 3), context: context)
        }
        return context.makeImage()
    }

    /// Fits the text into the rectangle, shrinking the font as needed.
    private static func draw(_ text: String, in rect: CGRect, context: CGContext) {
        var fontSize = max(12, rect.height * 0.8)
        var frame: CTFrame?
        while fontSize >= 8 {
            let font = CTFontCreateWithName("SF Pro Text" as CFString, fontSize, nil)
            let attributed = NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: NSColor.black.cgColor,
            ])
            let setter = CTFramesetterCreateWithAttributedString(attributed)
            let needed = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil,
                                                                      CGSize(width: rect.width, height: .greatestFiniteMagnitude), nil)
            if needed.height <= rect.height || fontSize <= 8 {
                let path = CGPath(rect: rect, transform: nil)
                frame = CTFramesetterCreateFrame(setter, CFRange(), path, nil)
                break
            }
            fontSize -= 2
        }
        if let frame { CTFrameDraw(frame, context) }
    }

    static func pngData(_ image: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])
    }
}

/// Plain-text export of the translation history, newest last.
nonisolated enum HistoryExport {
    static func text(_ entries: [HistoryEntry]) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return entries.reversed().map { entry in
            "[\(formatter.string(from: entry.date))] \(entry.translated)\n    \(entry.original)"
        }.joined(separator: "\n\n")
    }
}

/// Puts the main Mova window above other apps' windows, or back to normal.
@MainActor
enum MainWindowLevel {
    static func apply(floating: Bool) {
        for window in NSApp.windows where window.identifier?.rawValue.hasPrefix("main") == true || window.title == "Mova" {
            window.level = floating ? .floating : .normal
            window.collectionBehavior.formUnion(floating ? [.fullScreenAuxiliary] : [])
        }
    }
}

@MainActor
enum SavePanels {
    static func save(data: Data, suggestedName: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: .now)
    }
}

/// The iPhone picture for the clean feed window, which OBS captures.
///
/// A display layer can only be shown in one place, so the feed window has its own: the sources
/// send each frame to both, and the main window keeps showing the iPhone.
nonisolated final class FeedMirror: @unchecked Sendable {
    static let shared = FeedMirror()

    let displayLayer = AVSampleBufferDisplayLayer()
    private let lock = NSLock()
    private var active = false

    private init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = .clear
    }

    var isActive: Bool {
        get { lock.withLock { active } }
        set {
            lock.withLock { active = newValue }
            if !newValue { displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil) }
        }
    }

    private var lastSize: CGSize?
    /// Called (from the video thread) when the picture's size changes: the iPhone turned.
    nonisolated(unsafe) var onSizeChange: (@Sendable (CGSize) -> Void)?

    /// Shows nothing until the next frame, so a stopped session doesn't leave a frozen picture.
    func clear() {
        lock.withLock { lastSize = nil } // report the next picture's size, whatever it is
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    /// Where frames go for the OBS Browser Source feed, which needs no window.
    nonisolated(unsafe) weak var obs: OBSOverlayServer?
    private let encodeQueue = DispatchQueue(label: "app.mova.mac.obs.jpeg", qos: .userInitiated)
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var encoding = false
    private var lastEncoded = Date.distantPast
    /// The OBS feed's frame rate. A phone screen at this rate is smooth, and each frame costs
    /// a few milliseconds of GPU time.
    static let feedFramesPerSecond = 30.0

    /// Also shows the frame in the feed window. Returns false: the main window always draws its
    /// own picture, so it stays steady while it's dragged.
    @discardableResult
    func enqueue(_ sample: CMSampleBuffer) -> Bool {
        offerToOBS(sample)
        guard isActive else { return false }
        if let format = sample.formatDescription {
            let dimensions = CMVideoFormatDescriptionGetDimensions(format)
            let size = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
            let changed = lock.withLock { () -> Bool in
                defer { lastSize = size }
                return lastSize != size
            }
            if changed { onSizeChange?(size) }
        }
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
        return false
    }

    private func offerToOBS(_ sample: CMSampleBuffer) {
        guard let obs, obs.wantsFrames, let image = sample.imageBuffer else { return }
        let now = Date()
        let accepted: Bool = lock.withLock {
            guard !encoding, now.timeIntervalSince(lastEncoded) >= 1 / Self.feedFramesPerSecond else { return false }
            encoding = true
            lastEncoded = now
            return true
        }
        guard accepted else { return }
        nonisolated(unsafe) let pixels = image
        encodeQueue.async { [self] in
            defer { lock.withLock { encoding = false } }
            var picture = CIImage(cvPixelBuffer: pixels)
            // Keep it under 1600 px tall: sharp at 1080p in OBS, and quick to encode.
            let scale = min(1, 1600 / picture.extent.height)
            if scale < 1 { picture = picture.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let jpeg = ciContext.jpegRepresentation(of: picture, colorSpace: space,
                                                          options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.72])
            else { return }
            obs.publishFrame(jpeg)
        }
    }
}

