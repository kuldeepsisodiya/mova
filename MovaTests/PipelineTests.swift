import Testing
import Foundation
import UIKit
@testable import Mova

/// Deterministic translator for pipeline tests. Real translation needs device assets.
actor MockTranslator: Translating {
    private(set) var calls = 0
    var failure: Error?
    func translate(_ text: String, from source: Locale.Language, to target: Locale.Language, lowLatency: Bool) async throws -> String {
        calls += 1
        if let failure { throw failure }
        return "[\(target.code)] \(text)"
    }
    func setFailure(_ error: Error?) { failure = error }
}

struct MockRefiner: TranslationRefining {
    var available = true
    var output: String?
    func isAvailable(for target: Locale.Language) async -> Bool { available }
    func refine(original: String, draft: String, source: Locale.Language, target: Locale.Language, context: [String]) async throws -> String {
        if let output { return output }
        throw TranslationEngineError.failed("model error")
    }
}

@Suite("Translation engine")
struct EngineTests {
    let hindi = Locale.Language(identifier: "hi")

    @Test("Detects the source language automatically")
    func detects() async throws {
        let engine = TranslationEngine(translator: MockTranslator(), refiner: nil)
        let out = try await engine.translate("The weather is lovely today and the park is full of people.", source: nil, target: hindi, mode: .instant)
        #expect(out.source.languageCode == "en")
        #expect(out.text == "[hi] The weather is lovely today and the park is full of people.")
    }

    @Test("Same source and target passes text through")
    func passthrough() async throws {
        let mock = MockTranslator()
        let engine = TranslationEngine(translator: mock, refiner: nil)
        let out = try await engine.translate("नमस्ते", source: hindi, target: hindi, mode: .instant)
        #expect(out.engine == "passthrough")
        #expect(await mock.calls == 0)
    }

    @Test("Repeated text is served from cache")
    func cache() async throws {
        let mock = MockTranslator()
        let engine = TranslationEngine(translator: mock, refiner: nil)
        let en = Locale.Language(identifier: "en")
        _ = try await engine.translate("Subscribe", source: en, target: hindi, mode: .instant)
        let second = try await engine.translate("Subscribe", source: en, target: hindi, mode: .instant)
        #expect(second.fromCache)
        #expect(await mock.calls == 1)
    }

    @Test("Intelligence mode refines, and falls back when the model fails")
    func intelligence() async throws {
        let en = Locale.Language(identifier: "en")
        let refined = TranslationEngine(translator: MockTranslator(), refiner: MockRefiner(output: "better"))
        #expect(try await refined.translate("Hello there friend", source: en, target: hindi, mode: .intelligence).engine == "intelligence")

        let failing = TranslationEngine(translator: MockTranslator(), refiner: MockRefiner(output: nil))
        let out = try await failing.translate("Hello there friend", source: en, target: hindi, mode: .intelligence)
        #expect(out.engine == "translation")
        #expect(out.text == "[hi] Hello there friend")

        let unavailable = TranslationEngine(translator: MockTranslator(), refiner: MockRefiner(available: false, output: "x"))
        #expect(try await unavailable.translate("Hello there friend", source: en, target: hindi, mode: .intelligence).engine == "translation")
    }

    @Test("Automatic mode skips refinement for short text and under thermal pressure")
    func automatic() async throws {
        let en = Locale.Language(identifier: "en")
        let long = "This sentence is long enough to be worth refining with the model."
        let cool = TranslationEngine(translator: MockTranslator(), refiner: MockRefiner(output: long), device: DeviceConditions { true })
        #expect(try await cool.translate("Hi", source: en, target: hindi, mode: .automatic).engine == "translation")
        #expect(try await cool.translate(long, source: en, target: hindi, mode: .automatic).engine == "intelligence")
        let hot = TranslationEngine(translator: MockTranslator(), refiner: MockRefiner(output: long), device: DeviceConditions { false })
        #expect(try await hot.translate(long, source: en, target: hindi, mode: .automatic).engine == "translation")
    }

    @Test("Refinements that change length drastically are rejected")
    func plausibility() {
        #expect(FoundationModelService.isPlausibleRefinement("नमस्ते दोस्त", of: "नमस्ते मित्र"))
        #expect(!FoundationModelService.isPlausibleRefinement("", of: "abc"))
        #expect(!FoundationModelService.isPlausibleRefinement(String(repeating: "x", count: 100), of: "short"))
    }

    @Test("LRU cache evicts the oldest entry")
    func lru() {
        var cache = TranslationCache(capacity: 2)
        cache.insert("1", for: "a"); cache.insert("2", for: "b")
        _ = cache.value(for: "a")
        cache.insert("3", for: "c")
        let r1 = cache.value(for: "b")
        #expect(r1 == nil)
        let r2 = cache.value(for: "a")
        #expect(r2 == "1")
        #expect(cache.count == 2)
    }

    @Test("Sentence segmentation")
    func sentences() {
        #expect(LanguageDetector.sentences(in: "Hello there. How are you? Fine!").count == 3)
    }
}

@Suite("Screen pipeline")
struct ScreenPipelineTests {
    func line(_ text: String, x: Double, y: Double, w: Double = 0.5, h: Double = 0.03) -> RecognizedLine {
        RecognizedLine(text: text, box: TextBox(x: x, y: y, width: w, height: h), confidence: 1)
    }

    @Test("Groups wrapped lines into paragraphs in reading order")
    func grouping() {
        let lines = [
            line("second paragraph", x: 0.1, y: 0.5),
            line("First line of the", x: 0.1, y: 0.10),
            line("first paragraph.", x: 0.1, y: 0.135),
            line("A big heading", x: 0.1, y: 0.02, h: 0.06),
        ]
        let blocks = ParagraphGrouper.group(lines)
        #expect(blocks.map(\.text) == ["A big heading", "First line of the first paragraph.", "second paragraph"])
    }

    @Test("Side-by-side lines on the same row read left to right")
    func columns() {
        let blocks = ParagraphGrouper.group([line("right", x: 0.6, y: 0.3, w: 0.3), line("left", x: 0.05, y: 0.3, w: 0.3)])
        #expect(blocks.map(\.text) == ["left", "right"])
    }

    @Test("Unchanged text is not translated twice")
    func dedupe() {
        var tracker = ScreenChangeTracker()
        let block = TextBlock(text: "Hello, world", box: TextBox(x: 0, y: 0, width: 1, height: 1), lines: [])
        let r3 = tracker.newBlocks([block])
        #expect(r3.count == 1)
        let same = TextBlock(text: "hello world", box: block.box, lines: [])
        let r4 = tracker.newBlocks([same])
        #expect(r4.isEmpty)
    }

    @Test("Frame differencing skips identical frames")
    func differencing() throws {
        var tracker = ScreenChangeTracker()
        let a = try #require(FrameFingerprint.make(renderText("Hello", size: CGSize(width: 300, height: 120))))
        let b = try #require(FrameFingerprint.make(renderText("Goodbye everyone", size: CGSize(width: 300, height: 120))))
        let r5 = tracker.frameChanged(a)
        #expect(r5)
        let r6 = tracker.frameChanged(a)
        #expect(!r6)
        let r7 = tracker.frameChanged(b)
        #expect(r7)
    }

    @Test("Frame throttle enforces the capture frequency")
    func throttle() {
        var throttle = FrameThrottle(framesPerSecond: 2)
        let t0 = Date()
        let r8 = throttle.shouldAccept(at: t0)
        #expect(r8)
        let r9 = throttle.shouldAccept(at: t0.addingTimeInterval(0.2))
        #expect(!r9)
        let r10 = throttle.shouldAccept(at: t0.addingTimeInterval(0.6))
        #expect(r10)
    }

    @Test("Vision OCR reads rendered text and reports a bounding box")
    func ocr() async throws {
        let image = renderText("Welcome to Mova", size: CGSize(width: 900, height: 300))
        let started = Date()
        let lines = try await OCRService().recognize(image)
        TestMetrics.record("ocr_ms_900x300", Date().timeIntervalSince(started) * 1000)
        let text = lines.map(\.text).joined(separator: " ")
        #expect(text.localizedCaseInsensitiveContains("Welcome to Mova"))
        let box = try #require(lines.first?.box)
        #expect(box.y > 0.2 && box.y < 0.7, "Box should be in the vertical middle, got \(box)")
    }
}

@Suite("Audio")
struct AudioTests {
    @Test("Silence detection fires once after speech then a pause")
    func silence() {
        var detector = SilenceDetector(threshold: 0.2, requiredSilence: 0.5)
        let t0 = Date()
        let r11 = detector.update(level: 0.05, at: t0)
        #expect(!r11, "Silence before any speech is ignored")
        let r12 = detector.update(level: 0.6, at: t0.addingTimeInterval(0.1))
        #expect(!r12)
        let r13 = detector.update(level: 0.05, at: t0.addingTimeInterval(0.2))
        #expect(!r13)
        let r14 = detector.update(level: 0.05, at: t0.addingTimeInterval(0.8))
        #expect(r14)
        let r15 = detector.update(level: 0.05, at: t0.addingTimeInterval(1.5))
        #expect(!r15)
    }
}

/// Draws black text on white, like a screenshot.
func renderText(_ text: String, size: CGSize) -> CGImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
        UIColor.white.setFill()
        context.fill(CGRect(origin: .zero, size: size))
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size.height / 5, weight: .semibold),
                                                         .foregroundColor: UIColor.black]
        let string = NSAttributedString(string: text, attributes: attributes)
        let bounds = string.boundingRect(with: size, options: .usesLineFragmentOrigin, context: nil)
        string.draw(at: CGPoint(x: 40, y: (size.height - bounds.height) / 2))
    }
    return image.cgImage!
}
