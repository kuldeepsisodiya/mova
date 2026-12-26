import Foundation

/// Your own translation for a name or word, used every time it appears.
nonisolated struct GlossaryEntry: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var original: String
    var translation: String
    /// The language it translates into. Entries only apply while Mova translates into it.
    var target: String
}

/// Applies the glossary to text on its way to the translator.
///
/// Your word is put into the sentence before it's translated, not after: Apple's translator
/// carries a foreign name through and builds the sentence around it, while a word it has already
/// translated its own way can't be found again reliably.
nonisolated final class Glossary: @unchecked Sendable {
    static let shared = Glossary()

    enum Result: Equatable {
        /// The whole text is a glossary word, so this is its translation.
        case done(String)
        case translate(String)
    }

    private let lock = NSLock()
    private var entries: [GlossaryEntry] = []

    func set(_ entries: [GlossaryEntry]) {
        lock.withLock { self.entries = entries }
    }

    func apply(to text: String, target: Locale.Language) -> Result {
        let code = MacSession.code(for: target)
        // Longest first, so "Dragon King" wins over "Dragon".
        let entries = lock.withLock { self.entries }
            .filter { $0.target == code && !$0.original.isEmpty && !$0.translation.isEmpty }
            .sorted { $0.original.count > $1.original.count }
        guard !entries.isEmpty else { return .translate(text) }
        let whole = ScreenChangeTracker.normalize(text)
        if let entry = entries.first(where: { ScreenChangeTracker.normalize($0.original) == whole }) { return .done(entry.translation) }

        // One pass over the text, so a replacement is never replaced again.
        let pattern = entries.map { "(\(Self.pattern(for: $0.original)))" }.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return .translate(text) }
        let source = text as NSString
        var output = "", position = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            guard let index = entries.indices.first(where: { match.range(at: $0 + 1).location != NSNotFound }) else { continue }
            output += source.substring(with: NSRange(location: position, length: match.range.location - position))
            output += entries[index].translation
            position = match.range.location + match.range.length
        }
        return .translate(output + source.substring(from: position))
    }

    /// Whole words only where words are separated by spaces, so "Ann" isn't found in "planning".
    /// Chinese, Japanese, Korean and Thai run words together, so there it matches anywhere.
    private static func pattern(for word: String) -> String {
        let letter = #"[[\p{L}\p{N}]--[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\p{Thai}]]"#
        func isSpaced(_ character: Character?) -> Bool {
            character.map { String($0).range(of: letter, options: .regularExpression) != nil } ?? false
        }
        return (isSpaced(word.first) ? "(?<!\(letter))" : "")
            + NSRegularExpression.escapedPattern(for: word)
            + (isSpaced(word.last) ? "(?!\(letter))" : "")
    }
}
