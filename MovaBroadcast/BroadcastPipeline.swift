import Foundation
import NaturalLanguage
import Translation

/// Runs OCR and translation for the broadcast extension, one frame at a time.
actor BroadcastPipeline {
    struct Outcome: Sendable {
        var posted = false
        /// A problem worth showing in Mova, or `nil` when everything works.
        var message: String?
    }

    private let mailbox: BroadcastMailbox
    private var settings: BroadcastSettings
    private var tracker = ScreenChangeTracker()
    private let ocr = OCRService()
    private var sessions: [String: TranslationSession] = [:]
    /// Pairs found not installed. The app translates those items when it next runs.
    private var notInstalled: Set<String> = []
    private var message: String?

    /// A frame rarely holds more new paragraphs than this. The cap bounds the work per frame.
    private let maxBlocksPerFrame = 8

    init(mailbox: BroadcastMailbox, settings: BroadcastSettings) {
        self.mailbox = mailbox
        self.settings = settings
    }

    func update(_ new: BroadcastSettings) {
        if new.sourceLanguage != settings.sourceLanguage || new.targetLanguage != settings.targetLanguage {
            tracker.reset()
            closeSessions()
            notInstalled.removeAll()
            message = nil
        }
        settings = new
    }

    func process(_ frame: FrameImage) async -> Outcome {
        guard let fingerprint = FrameFingerprint.make(frame.image), tracker.frameChanged(fingerprint) else {
            return Outcome(message: message)
        }
        let started = Date()
        let lines: [RecognizedLine]
        do {
            lines = try await ocr.recognize(frame.image)
        } catch {
            return Outcome(message: message)
        }
        let blocks = tracker.newBlocks(ParagraphGrouper.group(lines)).prefix(maxBlocksPerFrame)
        var outcome = Outcome()
        for block in blocks {
            let detected = settings.sourceLanguage ?? Self.detect(block.text)
            // Text already in the target language needs no translation.
            if let detected, Self.base(detected) == Self.base(settings.targetLanguage) { continue }
            let translated = await translate(block.text, from: detected)
            let item = BroadcastItem(id: UUID(), timestamp: started, originalText: block.text,
                                     translatedText: translated, sourceLanguage: detected,
                                     targetLanguage: settings.targetLanguage,
                                     latencyMs: translated == nil ? nil : Int(Date().timeIntervalSince(started) * 1000),
                                     box: block.box)
            do {
                try mailbox.post(item, maxAge: settings.maxAge, keepLatestOnly: settings.keepLatestOnly)
                outcome.posted = true
            } catch {
                // Usually the iPhone locked: complete protection makes the mailbox unwritable. Drop the item.
            }
        }
        outcome.message = message
        return outcome
    }

    func close() {
        closeSessions()
    }

    // MARK: Translation

    private func translate(_ text: String, from source: String?) async -> String? {
        guard let source else { return nil }
        let key = "\(source)>\(settings.targetLanguage)"
        if notInstalled.contains(key) { return nil }
        let session: TranslationSession
        if let cached = sessions[key] {
            session = cached
        } else {
            // "en" means English (US) to the framework; use whichever English is installed.
            let resolved = await LanguageVariants.resolve(Locale.Language(identifier: source),
                                                          Locale.Language(identifier: settings.targetLanguage))
            let (from, to) = (resolved.source, resolved.target)
            guard resolved.status == .installed else {
                notInstalled.insert(key)
                message = "Download this language pair in Mova to see translations while you broadcast. Until then, Mova translates the text when you open it."
                return nil
            }
            session = TranslationSession(installedSource: from, target: to)
            sessions[key] = session
        }
        // TranslationSession isn't Sendable. It is only used from this actor, one call at a time.
        nonisolated(unsafe) let active = session
        do {
            return try await active.translate(text).targetText
        } catch {
            sessions[key] = nil
            return nil
        }
    }

    private func closeSessions() {
        for session in sessions.values { session.cancel() }
        sessions.removeAll()
    }

    // MARK: Language

    private static func detect(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence > 0.5 else { return nil }
        return language.rawValue
    }

    private static func base(_ code: String) -> String {
        String(code.split(separator: "-").first ?? Substring(code)).lowercased()
    }
}
