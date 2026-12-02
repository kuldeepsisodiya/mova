import Foundation
import Translation
import Speech

/// One language Mova can offer, with what the device can actually do with it.
struct LanguageOption: Identifiable, Hashable, Sendable {
    var code: String
    var name: String
    var nativeName: String
    var supportsSpeech: Bool
    var id: String { code }
}

nonisolated enum PairStatus: Sendable, Equatable {
    case installed, downloadable, unsupported, unknown

    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    var label: String {
        switch self {
        case .installed: "Available offline"
        case .downloadable: "Needs download"
        case .unsupported: Self.isSimulator ? "On-device translation doesn't run in the Simulator" : "This pair isn't supported on this iPhone"
        case .unknown: "Checking offline availability"
        }
    }
}

/// Discovers languages from the Translation and Speech frameworks rather than hard-coding them.
@MainActor
@Observable
final class LanguageManager {
    /// Languages the product spec asks to feature, in this order, when the system supports them.
    static let featured = ["en", "hi", "es", "fr", "de", "ja", "ko", "zh-Hans", "ar", "ru", "pt", "it", "ta", "bn", "mr", "gu"]

    private(set) var supported: [LanguageOption] = []
    private(set) var pairStatus: [String: PairStatus] = [:]
    private(set) var isLoading = false

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        let languages = await Self.systemLanguages()
        let speechCodes = Set(await SpeechTranscriber.supportedLocales.map { $0.language.code }
                              + SFSpeechRecognizer.supportedLocales().map { $0.language.code })
        var seen = Set<String>()
        var options: [LanguageOption] = []
        for language in languages {
            let code = language.code
            guard seen.insert(code).inserted else { continue }
            options.append(LanguageOption(
                code: code,
                name: language.displayName(),
                nativeName: language.displayName(in: Locale(identifier: language.maximalIdentifier)),
                supportsSpeech: speechCodes.contains(code)))
        }
        supported = options.sorted { lhs, rhs in
            let l = Self.featured.firstIndex(of: lhs.code) ?? Int.max
            let r = Self.featured.firstIndex(of: rhs.code) ?? Int.max
            return l == r ? lhs.name < rhs.name : l < r
        }
    }

    func option(for code: String?) -> LanguageOption? {
        guard let code else { return nil }
        return supported.first { $0.code == code }
    }

    func name(for code: String?) -> String {
        guard let code else { return "Detect" }
        return option(for: code)?.name ?? Locale.Language(identifier: code).displayName()
    }

    func checkPair(source: String?, target: String) async {
        let key = "\(source ?? "auto")>\(target)"
        guard let source else { pairStatus[key] = .unknown; return }
        let status = await Self.systemStatus(source: source, target: target)
        switch status {
        case .installed: pairStatus[key] = .installed
        case .supported: pairStatus[key] = .downloadable
        case .unsupported: pairStatus[key] = .unsupported
        @unknown default: pairStatus[key] = .unknown
        }
    }

    // LanguageAvailability isn't Sendable, so it is created and used off the main actor.
    nonisolated private static func systemLanguages() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }

    nonisolated private static func systemStatus(source: String, target: String) async -> LanguageAvailability.Status {
        await LanguageVariants.resolve(Locale.Language(identifier: source), Locale.Language(identifier: target)).status
    }

    func status(source: String?, target: String) -> PairStatus {
        pairStatus["\(source ?? "auto")>\(target)"] ?? .unknown
    }
}
