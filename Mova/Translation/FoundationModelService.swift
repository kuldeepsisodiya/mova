import Foundation
import FoundationModels

protocol TranslationRefining: Sendable {
    func isAvailable(for target: Locale.Language) async -> Bool
    func refine(original: String, draft: String, source: Locale.Language, target: Locale.Language, context: [String]) async throws -> String
}

nonisolated enum IntelligenceAvailability: Sendable, Equatable {
    case available
    case deviceNotEligible
    case notEnabled
    case modelNotReady
    case unavailable

    var explanation: String {
        switch self {
        case .available: "Apple Intelligence is ready."
        case .deviceNotEligible: "This iPhone doesn't support Apple Intelligence. Mova uses standard translation."
        case .notEnabled: "Turn on Apple Intelligence in Settings to use Intelligence Mode."
        case .modelNotReady: "Apple Intelligence is still downloading. Mova uses standard translation until it's ready."
        case .unavailable: "Apple Intelligence isn't available right now."
        }
    }
}

/// Uses the on-device foundation model to polish a machine translation.
/// The model only rephrases the draft. It's told not to add or remove meaning,
/// and any output that drifts far from the draft's length is rejected.
nonisolated struct FoundationModelService: TranslationRefining {
    static var availability: IntelligenceAvailability {
        switch SystemLanguageModel.default.availability {
        case .available: return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return .deviceNotEligible
            case .appleIntelligenceNotEnabled: return .notEnabled
            case .modelNotReady: return .modelNotReady
            @unknown default: return .unavailable
            }
        @unknown default: return .unavailable
        }
    }

    func isAvailable(for target: Locale.Language) async -> Bool {
        let model = SystemLanguageModel.default
        guard model.isAvailable else { return false }
        return model.supportsLocale(Locale(identifier: target.maximalIdentifier))
    }

    func refine(original: String, draft: String, source: Locale.Language, target: Locale.Language, context: [String]) async throws -> String {
        let targetName = target.displayName(in: Locale(identifier: "en"))
        let sourceName = source.displayName(in: Locale(identifier: "en"))
        let instructions = """
        You improve machine translations from \(sourceName) into \(targetName).
        Rewrite the draft so it reads naturally to a native speaker, with correct grammar, \
        idioms, slang and technical terms.
        Keep exactly the same meaning as the original. Do not add, remove, explain or summarize anything.
        Reply with only the improved \(targetName) text.
        """
        let session = LanguageModelSession(instructions: instructions)
        let recent = context.suffix(3).joined(separator: "\n")
        let prompt = """
        \(recent.isEmpty ? "" : "Earlier lines, for context only:\n\(recent)\n\n")Original (\(sourceName)):
        \(original)

        Draft (\(targetName)):
        \(draft)
        """
        let response = try await session.respond(to: prompt)
        let refined = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isPlausibleRefinement(refined, of: draft) else { return draft }
        return refined
    }

    /// Guards against hallucinated additions or truncated output.
    static func isPlausibleRefinement(_ refined: String, of draft: String) -> Bool {
        guard !refined.isEmpty else { return false }
        let ratio = Double(refined.count) / Double(max(draft.count, 1))
        return ratio > 0.5 && ratio < 1.8
    }
}
