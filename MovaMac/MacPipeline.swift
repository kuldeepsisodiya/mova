import Foundation
import CoreGraphics
import NaturalLanguage

/// A translated block placed over the iPhone image.
nonisolated struct Overlay: Identifiable, Sendable, Equatable {
    /// Unique per frame: the text key plus its occurrence, since the same label can appear twice.
    var id: String
    var key: String
    var box: TextBox
    var original: String
    var translated: String?
}

/// A block of text read from one frame, with the language it should be translated from.
nonisolated struct ReadBlock: Sendable {
    var key: String
    var text: String
    var box: TextBox
    /// nil when the block needs no translation (already in the target language, no letters,
    /// or its language couldn't be told).
    var source: Locale.Language?
    /// True the first time this text is seen, for history and to translate it first.
    var isNew: Bool
}

nonisolated struct ScreenRead: Sendable {
    var blocks: [ReadBlock]
    /// The picture that was read.
    var image: CGImage
    var imageSize: CGSize { CGSize(width: image.width, height: image.height) }
    var readTime: TimeInterval
}

/// Reads one frame of the iPhone's screen: fingerprint → Vision OCR → paragraphs → language.
///
/// Translation is deliberately not done here. On this Mac each translated sentence costs about
/// 270–330 ms in the system translation service, which handles one request at a time
/// (measured: 12 paragraphs took 3.2–4.0 s serially, batched, joined into one request, or
/// spread over 4 parallel sessions). When translation ran inside this step, a screen with
/// 20 paragraphs kept the next frame waiting for 6–7 seconds. Reading now takes about 200 ms
/// and runs on every changed frame; `TranslationQueue` translates separately.
actor MacPipeline {
    static let maxBlocks = 30
    /// Mean grey-level difference (0…255) on a 64×64 thumbnail. Shared's 16×16 fingerprint
    /// misses frames where only a line of text changes, which is most of what a phone shows.
    static let changeThreshold = 0.6
    /// Read the screen again at least this often, in case a change fell under the threshold.
    static let rereadInterval: TimeInterval = 3
    /// ...but only this often when the screen is plainly the same. Each of the 64×64 cells covers
    /// about one character, so if none moved by `stillThreshold`, no text did either.
    static let stillRereadInterval: TimeInterval = 20
    static let stillThreshold = 2

    private let ocr = OCRService()
    private var tracker = ScreenChangeTracker()
    /// Games and videos change every frame but rarely show new text: back off to one read every
    /// 2 s while nothing new turns up, and slow down further when the Mac is hot or in Low Power Mode.
    private var pacer = AdaptivePacer(framesPerSecond: 2, maxInterval: 2)
    private var lastFingerprint: [UInt8]?
    private var lastRead = Date.distantPast
    private var source: Locale.Language?
    private var target = Locale.Language(identifier: "en")
    /// While held, frames are dropped before the fingerprint: no OCR, no translation.
    private var held = false

    func setHeld(_ held: Bool) {
        self.held = held
        // On resume, read the current screen at once instead of waiting for a change.
        if !held { lastFingerprint = nil; pacer.reset() }
    }

    func configure(source: Locale.Language?, target: Locale.Language) {
        self.source = source
        self.target = target
        tracker.reset()
        lastFingerprint = nil
        pacer.reset()
    }

    private var areas = ReadAreas()

    /// Read only this part of the screen, starting now.
    func setAreas(_ areas: ReadAreas) {
        self.areas = areas
        reset()
    }

    func reset() {
        tracker.reset()
        lastFingerprint = nil
        pacer.reset()
    }

    /// Returns nil when the frame didn't change enough to be worth reading again.
    func read(_ frame: PhoneFrame) async -> ScreenRead? {
        guard !held else { return nil }
        let started = Date()
        // With an area chosen, changes anywhere else don't count and nothing else is read.
        let area = areas[isLandscape: frame.isLandscape]
        guard let fingerprint = frame.fingerprint(side: 64, area: area) else { return nil }
        if let last = lastFingerprint, FrameFingerprint.distance(last, fingerprint) < Self.changeThreshold {
            let still = zip(last, fingerprint).allSatisfy { abs(Int($0) - Int($1)) < Self.stillThreshold }
            guard started.timeIntervalSince(lastRead) >= (still ? Self.stillRereadInterval : Self.rereadInterval) else { return nil }
        }
        let info = ProcessInfo.processInfo
        guard pacer.shouldRun(now: started, thermal: info.thermalState, lowPower: info.isLowPowerModeEnabled),
              let image = frame.image() else { return nil }
        lastFingerprint = fingerprint
        lastRead = started
        guard var lines = try? await ocr.recognize(area.flatMap { PhoneFrame.crop(image, to: $0) } ?? image) else {
            return ScreenRead(blocks: [], image: image, readTime: Date().timeIntervalSince(started))
        }
        if let area { // back to positions on the whole screen
            for index in lines.indices {
                let box = lines[index].box
                lines[index].box = TextBox(x: area.x + box.x * area.width, y: area.y + box.y * area.height,
                                           width: box.width * area.width, height: box.height * area.height)
            }
        }
        let blocks = Array(ParagraphGrouper.group(lines).prefix(Self.maxBlocks))
        let freshKeys = Set(tracker.newBlocks(blocks).map { ScreenChangeTracker.normalize($0.text) })
        pacer.record(foundNewText: !freshKeys.isEmpty)
        // Short labels ("商店") are ambiguous on their own, so the screen's text as a whole
        // decides the language unless a block is clearly in another one.
        let screenLanguage = Self.detect(blocks.map(\.text).joined(separator: "\n"), minimumConfidence: 0.5)
        let read = blocks.map { block -> ReadBlock in
            let key = ScreenChangeTracker.normalize(block.text)
            var from: Locale.Language?
            if Self.hasWords(block.text) {
                from = source ?? Self.detect(block.text, minimumConfidence: 0.8) ?? screenLanguage
                    ?? Self.detect(block.text, minimumConfidence: 0.3)
                if let detected = from, Self.sameLanguage(detected, target) { from = nil }
                // With the source language chosen, text that's plainly in another language (an
                // English "Settings" on a phone set to Chinese) isn't sent as if it were Chinese.
                // Only text in the chosen language is translated; everything else is left alone.
                if let chosen = source, !LanguageFilter.matches(block.text, source: chosen, target: target) { from = nil }
            }
            return ReadBlock(key: key, text: block.text, box: block.box, source: from, isNew: freshKeys.contains(key))
        }
        return ScreenRead(blocks: read, image: image, readTime: Date().timeIntervalSince(started))
    }

    /// Languages written in a non-Latin script. Text in them never consists of Latin letters only.
    static let nonLatinLanguages: Set<String> = ["zh", "ja", "ko", "ru", "uk", "bg", "sr", "be", "ar", "fa", "ur", "he",
                                                  "hi", "mr", "ne", "bn", "pa", "gu", "ta", "te", "kn", "ml", "th", "lo",
                                                  "km", "my", "el", "ka", "hy", "am", "si"]

    /// True when the source is a non-Latin language but the text has only Latin letters.
    static func scriptMismatch(_ text: String, source: Locale.Language) -> Bool {
        guard let code = source.languageCode?.identifier, nonLatinLanguages.contains(code) else { return false }
        var sawLetter = false
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            if scalar.value > 0x024F { return false }
            sawLetter = true
        }
        return sawLetter
    }

    /// Scores, clocks and counters ("120/150", "12:30", "x3") aren't worth a translation call.
    static func hasWords(_ text: String) -> Bool {
        var letters = 0
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            letters += 1
            // One CJK character is a word; Latin needs at least two letters.
            if scalar.value >= 0x2E80 || letters >= 2 { return true }
        }
        return false
    }

    static func detect(_ text: String, minimumConfidence: Double) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= minimumConfidence else { return nil }
        return Locale.Language(identifier: language.rawValue)
    }

    /// Same language and script, ignoring region: English (UK) text needs no English (US) translation.
    static func sameLanguage(_ a: Locale.Language, _ b: Locale.Language) -> Bool {
        guard a.languageCode == b.languageCode else { return false }
        guard a.languageCode?.identifier == "zh" else { return true }
        return a.maximalIdentifier.contains("Hant") == b.maximalIdentifier.contains("Hant")
    }
}

/// One piece of on-screen text waiting for a translation.
nonisolated struct TranslationJob: Sendable {
    var key: String
    var text: String
    var source: Locale.Language
    var target: Locale.Language
    var isNew: Bool
    var area: Double
    /// The session's `revision` when it was asked for; the answer is dropped if that has changed.
    var revision: Int

    var pairKey: String { "\(source.maximalIdentifier)>\(target.maximalIdentifier)" }
    var cacheKey: String { "\(pairKey)|\(key)" }
}

nonisolated enum TranslationEvent: Sendable {
    case translated(TranslationJob, String)
    case problem(MacTranslationError)
}

/// Translates on-screen text one request at a time, newest text first.
///
/// Latest wins: each frame replaces the list of wanted texts, so text that scrolled away
/// is never translated. A queue that only grows (every block of every frame, in order) is
/// what makes a live translator fall further behind the longer it runs.
actor TranslationQueue {
    private let translator = MacTranslator()
    private var wanted: [String: TranslationJob] = [:]
    private var running = false
    /// Pairs that need a download or aren't supported. Not retried until `reset()`.
    private var blocked: Set<String> = []
    private var handler: (@Sendable (TranslationEvent) async -> Void)?

    func setHandler(_ handler: @escaping @Sendable (TranslationEvent) async -> Void) {
        self.handler = handler
    }

    /// Replaces what's wanted with what's on screen now.
    func want(_ jobs: [TranslationJob]) {
        var next = Dictionary(jobs.filter { !blocked.contains($0.pairKey) }.map { ($0.cacheKey, $0) },
                              uniquingKeysWith: { first, _ in first })
        // Text stays "new" until it's translated, even if a later frame no longer marks it so.
        for (key, job) in next where wanted[key]?.isNew == true && !job.isNew { next[key]?.isNew = true }
        wanted = next
        guard !running, !wanted.isEmpty else { return }
        running = true
        Task { await work() }
    }

    var pendingCount: Int { wanted.count }

    func reset() async {
        wanted.removeAll()
        blocked.removeAll()
        await translator.reset()
    }

    private func next() -> TranslationJob? {
        // New text first (it's what just changed), then the biggest: titles and dialogue
        // before small print.
        guard let job = wanted.values.max(by: { a, b in
            a.isNew != b.isNew ? !a.isNew : a.area < b.area
        }) else { return nil }
        wanted[job.cacheKey] = nil
        return job
    }

    private func work() async {
        defer { running = false }
        while let job = next() {
            do {
                let translated = try await translator.translate(job.text, from: job.source, to: job.target)
                await handler?(.translated(job, translated))
            } catch let error as MacTranslationError {
                switch error {
                case .needsDownload, .unsupported:
                    blocked.insert(job.pairKey)
                    wanted = wanted.filter { $0.value.pairKey != job.pairKey }
                case .failed:
                    break
                }
                await handler?(.problem(error))
            } catch {}
        }
    }
}

/// Decides whether a piece of text is written in the language the user picked, so text in any
/// other language (an English "Settings" on a Chinese screen) isn't translated.
nonisolated enum LanguageFilter {
    private struct Scripts {
        var latin = 0, han = 0, kana = 0, hangul = 0, cyrillic = 0, arabic = 0, devanagari = 0, thai = 0, greek = 0, hebrew = 0, other = 0
        var nonLatin: Int { han + kana + hangul + cyrillic + arabic + devanagari + thai + greek + hebrew + other }
    }

    private static func scripts(_ text: String) -> Scripts {
        var s = Scripts()
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            switch scalar.value {
            case 0...0x024F, 0x1E00...0x1EFF: s.latin += 1
            case 0x0370...0x03FF: s.greek += 1
            case 0x0400...0x052F: s.cyrillic += 1
            case 0x0590...0x05FF: s.hebrew += 1
            case 0x0600...0x06FF, 0x0750...0x077F, 0xFB50...0xFDFF, 0xFE70...0xFEFF: s.arabic += 1
            case 0x0900...0x097F: s.devanagari += 1
            case 0x0E00...0x0E7F: s.thai += 1
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: s.kana += 1
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: s.hangul += 1
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: s.han += 1
            default: s.other += 1
            }
        }
        return s
    }

    /// True when `text` is plausibly in `source`. With a target given, Latin-script text that
    /// reads more like the target than the source is rejected too.
    static func matches(_ text: String, source: Locale.Language, target: Locale.Language? = nil) -> Bool {
        let s = scripts(text)
        guard s.latin + s.nonLatin > 0 else { return false }
        switch source.languageCode?.identifier ?? "" {
        case "zh": return s.han > 0 && s.kana == 0 && s.hangul == 0
        case "ja": return s.han + s.kana > 0 && s.hangul == 0
        case "ko": return s.hangul > 0
        case "ru", "uk", "bg", "sr", "be", "mk", "kk", "ky", "mn", "tg": return s.cyrillic > 0
        case "ar", "fa", "ur", "ps": return s.arabic > 0
        case "hi", "mr", "ne", "sa": return s.devanagari > 0
        case "th": return s.thai > 0
        case "el": return s.greek > 0
        case "he", "yi": return s.hebrew > 0
        case let code where MacPipeline.nonLatinLanguages.contains(code): return s.nonLatin > s.latin
        default:
            // A Latin-script source: the text must be mostly Latin letters, and read as the source.
            guard s.latin > s.nonLatin else { return false }
            return readsAsSource(text, source: source, target: target)
        }
    }

    private static func readsAsSource(_ text: String, source: Locale.Language, target: Locale.Language?) -> Bool {
        let sourceCode = NLLanguage(rawValue: source.languageCode?.identifier ?? "")
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        // A long text that's clearly another language.
        if let (top, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
           top != sourceCode, confidence >= 0.75, text.count >= 12 {
            return false
        }
        // Short labels: is it more likely the source or the target?
        if let target, let targetCode = target.languageCode?.identifier, targetCode != sourceCode.rawValue {
            let constrained = NLLanguageRecognizer()
            constrained.languageConstraints = [sourceCode, NLLanguage(rawValue: targetCode)]
            constrained.processString(text)
            let odds = constrained.languageHypotheses(withMaximum: 2)
            let sourceOdds = odds[sourceCode] ?? 0, targetOdds = odds[NLLanguage(rawValue: targetCode)] ?? 0
            if targetOdds > sourceOdds * 1.5 { return false }
        }
        return true
    }
}
