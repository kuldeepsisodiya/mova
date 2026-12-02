import Foundation
import NaturalLanguage

nonisolated enum LanguageDetector {
    /// Returns the dominant language when the recognizer is reasonably confident.
    static func detect(_ text: String, minimumConfidence: Double = 0.5) -> Locale.Language? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= minimumConfidence else { return nil }
        return Locale.Language(identifier: language.rawValue)
    }

    /// Splits recognized speech or OCR text into sentences.
    static func sentences(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { result.append(sentence) }
            return true
        }
        return result
    }
}

extension Locale.Language {
    /// Stable short code used across the app and the dashboard, e.g. "en", "hi", "zh-Hans".
    nonisolated var code: String {
        var parts: [String] = [languageCode?.identifier ?? minimalIdentifier]
        if let script, ["zh", "sr", "pa"].contains(parts[0]) { parts.append(script.identifier) }
        return parts.joined(separator: "-")
    }

    /// Plain language name ("English", "Hindi"). Script is only added where it distinguishes
    /// two written forms of the same language, e.g. Chinese (Simplified) and Chinese (Traditional).
    nonisolated func displayName(in locale: Locale = .current) -> String {
        let code = languageCode?.identifier ?? minimalIdentifier
        if code.count >= 2, ["zh", "sr", "pa"].contains(code), script != nil {
            return locale.localizedString(forIdentifier: "\(code)-\(script!.identifier)") ?? code
        }
        return locale.localizedString(forLanguageCode: code) ?? minimalIdentifier
    }

    nonisolated var isRightToLeft: Bool { characterDirection == .rightToLeft }
}
