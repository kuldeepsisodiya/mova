import Foundation
import Translation

/// Picks the regional variants of a language pair that this iPhone can actually use.
///
/// Mova asks for languages by base code ("en"), which the Translation framework reads as
/// English (US). A user who downloaded English (UK) in Settings then gets "not installed"
/// for every English pair. Seen on an iPhone 16 with en_GB downloaded and en_US not.
/// Compiled into both the app and the broadcast extension.
nonisolated enum LanguageVariants {
    struct Resolution: Sendable {
        var source: Locale.Language
        var target: Locale.Language
        var status: LanguageAvailability.Status
    }

    /// 1. The exact pair, if installed.
    /// 2. Any installed combination of regional variants (same language and script).
    /// 3. Otherwise the combination that needs the least downloading: variants that are
    ///    already installed with some other language first, then the iPhone's region, then
    ///    the requested language itself.
    static func resolve(_ source: Locale.Language, _ target: Locale.Language) async -> Resolution {
        let availability = LanguageAvailability()
        let exact = await availability.status(from: source, to: target)
        if exact == .installed { return Resolution(source: source, target: target, status: exact) }

        let supported = await availability.supportedLanguages
        let sources = variants(of: source, in: supported)
        let targets = variants(of: target, in: supported)
        for s in sources {
            for t in targets where !same(s, t) {
                if await availability.status(from: s, to: t) == .installed {
                    return Resolution(source: s, target: t, status: .installed)
                }
            }
        }

        let s = await preferred(sources, availability: availability, supported: supported)
        let t = await preferred(targets, availability: availability, supported: supported)
        let status = await availability.status(from: s, to: t)
        if status == .unsupported, exact != .unsupported {
            return Resolution(source: source, target: target, status: exact)
        }
        return Resolution(source: s, target: t, status: status)
    }

    /// The requested language first, then the system's variants of it.
    static func variants(of language: Locale.Language, in supported: [Locale.Language]) -> [Locale.Language] {
        let matches = supported.filter { candidate in
            candidate.languageCode == language.languageCode
                && (language.script == nil || candidate.script == nil || candidate.script == language.script)
                && (language.region == nil || candidate.region == language.region)
        }
        return [language] + matches.filter { !same($0, language) }
    }

    static func same(_ a: Locale.Language, _ b: Locale.Language) -> Bool {
        a.maximalIdentifier == b.maximalIdentifier
    }

    private static func preferred(_ candidates: [Locale.Language], availability: LanguageAvailability,
                                  supported: [Locale.Language]) async -> Locale.Language {
        guard candidates.count > 1 else { return candidates[0] }
        // A variant already downloaded with any other language is installed on its own.
        for candidate in candidates {
            for other in supported where other.languageCode != candidate.languageCode {
                if await availability.status(from: candidate, to: other) == .installed { return candidate }
            }
        }
        if let region = Locale.current.region,
           let local = candidates.first(where: { $0.region == region }) {
            return local
        }
        return candidates[0]
    }
}
