import Foundation
import Vision
import CoreImage
import CoreGraphics

/// A recognized line of text with its normalized box (origin top-left).
nonisolated struct RecognizedLine: Sendable, Hashable {
    var text: String
    var box: TextBox
    var confidence: Float
}

/// Lines grouped into a paragraph, in reading order.
nonisolated struct TextBlock: Sendable, Hashable {
    var text: String
    var box: TextBox
    var lines: [RecognizedLine]
}

protocol TextRecognizing: Sendable {
    func recognize(_ image: CGImage) async throws -> [RecognizedLine]
}

/// Vision-based OCR. Uses the Swift `RecognizeTextRequest` with automatic language detection.
nonisolated struct OCRService: TextRecognizing {
    var accurate = true
    var minimumConfidence: Float = 0.3

    func recognize(_ image: CGImage) async throws -> [RecognizedLine] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        let observations = try await request.perform(on: image)
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first,
                  candidate.confidence >= minimumConfidence else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            // Vision uses a bottom-left origin; flip to top-left for layout.
            let r = observation.boundingBox.cgRect
            let box = TextBox(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
            return RecognizedLine(text: text, box: box, confidence: candidate.confidence)
        }
    }
}

nonisolated enum ParagraphGrouper {
    /// Groups lines into paragraphs and orders them top-to-bottom, then left-to-right.
    ///
    /// Two lines join when they overlap horizontally, the gap between them is
    /// smaller than ~0.9× the line height, and their heights are similar
    /// (so a heading doesn't merge into body text).
    static func group(_ lines: [RecognizedLine], rightToLeft: Bool = false) -> [TextBlock] {
        let sorted = lines.sorted { a, b in
            if abs(a.box.y - b.box.y) < min(a.box.height, b.box.height) * 0.5 {
                return rightToLeft ? a.box.x > b.box.x : a.box.x < b.box.x
            }
            return a.box.y < b.box.y
        }
        var blocks: [[RecognizedLine]] = []
        for line in sorted {
            if let index = blocks.lastIndex(where: { belongs(line, to: $0) }) {
                blocks[index].append(line)
            } else {
                blocks.append([line])
            }
        }
        return blocks.map { lines in
            let union = lines.map(\.box.rect).reduce(lines[0].box.rect) { $0.union($1) }
            let text = lines.map(\.text).joined(separator: joiner(for: lines))
            return TextBlock(text: text, box: TextBox(union), lines: lines)
        }
    }

    private static func belongs(_ line: RecognizedLine, to block: [RecognizedLine]) -> Bool {
        guard let last = block.last else { return false }
        let gap = line.box.y - (last.box.y + last.box.height)
        let lineHeight = max(last.box.height, 0.001)
        let heightRatio = line.box.height / lineHeight
        let overlap = min(line.box.x + line.box.width, last.box.x + last.box.width) - max(line.box.x, last.box.x)
        return gap > -lineHeight * 0.5 && gap < lineHeight * 0.9
            && heightRatio > 0.7 && heightRatio < 1.4
            && overlap > 0
    }

    /// CJK and Thai text doesn't use spaces between wrapped lines.
    private static func joiner(for lines: [RecognizedLine]) -> String {
        let sample = lines.map(\.text).joined()
        let noSpaceScripts = sample.unicodeScalars.filter {
            (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0x0E00...0x0E7F).contains($0.value)
        }.count
        return noSpaceScripts > sample.unicodeScalars.count / 3 ? "" : " "
    }
}

/// Cheap perceptual fingerprint for skipping OCR on unchanged frames.
nonisolated enum FrameFingerprint {
    static let side = 16

    /// Downsamples to 16×16 grayscale.
    static func make(_ image: CGImage) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: side * side)
        let made = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return made ? pixels : nil
    }

    /// Mean absolute difference, 0 (identical) … 255.
    static func distance(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 255 }
        var total = 0
        for i in 0..<a.count { total += abs(Int(a[i]) - Int(b[i])) }
        return Double(total) / Double(a.count)
    }
}

/// Decides whether a new frame is worth running OCR on, and which text is new.
nonisolated struct ScreenChangeTracker: Sendable {
    var threshold: Double = 2.0
    private var lastFingerprint: [UInt8]?
    private var seenBlocks: [String: Date] = [:]
    private let seenLimit = 400

    mutating func frameChanged(_ fingerprint: [UInt8]) -> Bool {
        defer { lastFingerprint = fingerprint }
        guard let last = lastFingerprint else { return true }
        return FrameFingerprint.distance(last, fingerprint) >= threshold
    }

    /// Returns only blocks that haven't been translated recently.
    mutating func newBlocks(_ blocks: [TextBlock], now: Date = .now) -> [TextBlock] {
        var fresh: [TextBlock] = []
        for block in blocks {
            let key = Self.normalize(block.text)
            guard key.count >= 2 else { continue }
            if seenBlocks[key] == nil { fresh.append(block) }
            seenBlocks[key] = now
        }
        if seenBlocks.count > seenLimit {
            let keep = seenBlocks.sorted { $0.value > $1.value }.prefix(seenLimit / 2)
            seenBlocks = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        return fresh
    }

    mutating func reset() {
        lastFingerprint = nil
        seenBlocks.removeAll()
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
    }
}
