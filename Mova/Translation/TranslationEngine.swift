import Foundation
import Translation

nonisolated struct TranslationOutput: Sendable, Equatable {
    var text: String
    var source: Locale.Language
    var engine: String
    var fromCache: Bool
}

nonisolated enum TranslationEngineError: LocalizedError, Equatable {
    case couldNotDetectLanguage
    case languageNotInstalled(source: String, target: String)
    case unsupportedPair(source: String, target: String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .couldNotDetectLanguage: "Mova couldn't tell which language this is. Choose the source language."
        case .languageNotInstalled(let s, let t): "\(s) and \(t) need to be downloaded. Tap Download on Home, or download them in Settings › Apps › Translate."
        case .unsupportedPair(let s, let t): "\(s) to \(t) isn't supported by on-device translation."
        case .failed(let message): message
        }
    }
}

/// Abstracts the system translator so the pipeline can be tested without device assets.
protocol Translating: Sendable {
    func translate(_ text: String, from source: Locale.Language, to target: Locale.Language, lowLatency: Bool) async throws -> String
}

/// On-device translation through Apple's Translation framework.
/// Sessions are created with `installedSource:` so they work outside SwiftUI,
/// which means the language pair must already be downloaded (see Language Manager).
actor SystemTranslator: Translating {
    private var sessions: [String: TranslationSession] = [:]
    /// Requested pair → the installed regional variants to use. Cleared on reset (after a download).
    private var resolvedPairs: [String: (Locale.Language, Locale.Language)] = [:]

    init() {}

    func translate(_ text: String, from requestedSource: Locale.Language, to requestedTarget: Locale.Language, lowLatency: Bool) async throws -> String {
        let pairKey = "\(requestedSource.maximalIdentifier)>\(requestedTarget.maximalIdentifier)"
        let (source, target): (Locale.Language, Locale.Language)
        if let cached = resolvedPairs[pairKey] {
            (source, target) = cached
        } else {
            let resolved = await LanguageVariants.resolve(requestedSource, requestedTarget)
            (source, target) = (resolved.source, resolved.target)
            resolvedPairs[pairKey] = (source, target)
        }
        let status = await LanguageAvailability().status(from: source, to: target)
        switch status {
        case .installed: break
        case .supported:
            resolvedPairs[pairKey] = nil
            throw TranslationEngineError.languageNotInstalled(source: source.displayName(), target: target.displayName())
        case .unsupported: throw TranslationEngineError.unsupportedPair(source: source.displayName(), target: target.displayName())
        @unknown default: break
        }
        let key = "\(source.maximalIdentifier)>\(target.maximalIdentifier)>\(lowLatency)"
        let session: TranslationSession
        if let cached = sessions[key] {
            session = cached
        } else {
            if #available(iOS 26.4, *) {
                session = TranslationSession(installedSource: source, target: target,
                                             preferredStrategy: lowLatency ? .lowLatency : .highFidelity)
            } else {
                session = TranslationSession(installedSource: source, target: target)
            }
            sessions[key] = session
        }
        // TranslationSession is not Sendable. It is only ever used from this actor,
        // one call at a time, which is the usage Apple's documentation describes.
        nonisolated(unsafe) let activeSession = session
        do {
            return try await activeSession.translate(text).targetText
        } catch {
            sessions[key] = nil
            resolvedPairs[pairKey] = nil
            if Self.needsDownload(error) {
                throw TranslationEngineError.languageNotInstalled(source: source.displayName(), target: target.displayName())
            }
            throw TranslationEngineError.failed(error.localizedDescription)
        }
    }

    /// A session made with `installedSource:` has no UI, so when a language still has to be
    /// downloaded (or the user has to approve it) it fails instead of asking. On iOS 27.2 this
    /// was seen on device as TranslationErrorDomain code 16, logged as "running headless, so
    /// can't ask a delegate to complete validation", even after LanguageAvailability had
    /// reported the pair as installed.
    nonisolated static func needsDownload(_ error: Error) -> Bool {
        if TranslationError.notInstalled ~= error { return true }
        let nsError = error as NSError
        return nsError.domain == "TranslationErrorDomain" && nsError.code == 16
    }

    func reset() {
        resolvedPairs.removeAll()
        for session in sessions.values { session.cancel() }
        sessions.removeAll()
    }
}

/// Bounded LRU cache keyed by language pair and text.
nonisolated struct TranslationCache: Sendable {
    private var storage: [String: String] = [:]
    private var order: [String] = []
    let capacity: Int

    init(capacity: Int = 500) { self.capacity = capacity }

    static func key(_ text: String, _ source: Locale.Language, _ target: Locale.Language, _ engine: String) -> String {
        "\(source.code)|\(target.code)|\(engine)|\(text)"
    }

    mutating func value(for key: String) -> String? {
        guard let value = storage[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return value
    }

    mutating func insert(_ value: String, for key: String) {
        if storage[key] == nil, storage.count >= capacity, let oldest = order.first {
            storage[oldest] = nil
            order.removeFirst()
        }
        order.removeAll { $0 == key }
        order.append(key)
        storage[key] = value
    }

    mutating func removeAll() { storage.removeAll(); order.removeAll() }

    var count: Int { storage.count }
}

/// Chooses between Instant and Intelligence translation and caches results.
actor TranslationEngine {
    private let translator: Translating
    private let refiner: TranslationRefining?
    private var cache = TranslationCache()
    private let device: DeviceConditions

    init(translator: Translating, refiner: TranslationRefining?, device: DeviceConditions = .live) {
        self.translator = translator
        self.refiner = refiner
        self.device = device
    }

    func translate(_ text: String, source: Locale.Language?, target: Locale.Language,
                   mode: TranslationMode, context: [String] = []) async throws -> TranslationOutput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TranslationEngineError.failed("Nothing to translate.") }
        guard let sourceLanguage = source ?? LanguageDetector.detect(trimmed) else {
            throw TranslationEngineError.couldNotDetectLanguage
        }
        // Same language in and out: show it as-is rather than "translating" it.
        if sourceLanguage.languageCode == target.languageCode {
            return TranslationOutput(text: trimmed, source: sourceLanguage, engine: "passthrough", fromCache: false)
        }

        let useIntelligence = await shouldUseIntelligence(mode: mode, text: trimmed, target: target)
        let engineName = useIntelligence ? "intelligence" : "translation"
        let key = TranslationCache.key(trimmed, sourceLanguage, target, engineName)
        if let cached = cache.value(for: key) {
            return TranslationOutput(text: cached, source: sourceLanguage, engine: engineName, fromCache: true)
        }

        let base = try await translator.translate(trimmed, from: sourceLanguage, to: target, lowLatency: !useIntelligence)
        var result = base
        var usedEngine = "translation"
        if useIntelligence, let refiner {
            // Refinement is best-effort. Any failure keeps the standard translation.
            if let refined = try? await refiner.refine(original: trimmed, draft: base, source: sourceLanguage, target: target, context: context) {
                result = refined
                usedEngine = "intelligence"
            }
        }
        cache.insert(result, for: TranslationCache.key(trimmed, sourceLanguage, target, usedEngine))
        return TranslationOutput(text: result, source: sourceLanguage, engine: usedEngine, fromCache: false)
    }

    private func shouldUseIntelligence(mode: TranslationMode, text: String, target: Locale.Language) async -> Bool {
        guard let refiner, await refiner.isAvailable(for: target) else { return false }
        switch mode {
        case .instant: return false
        case .intelligence: return true
        case .automatic:
            // Short fragments gain little from refinement; heat and Low Power Mode favour speed.
            guard text.count >= 24 else { return false }
            return device.allowsHeavyWork()
        }
    }

    func clearCache() { cache.removeAll() }
}

/// Reads thermal state and Low Power Mode. Injected so tests can control it.
nonisolated struct DeviceConditions: Sendable {
    var allowsHeavyWork: @Sendable () -> Bool

    static let live = DeviceConditions {
        let info = ProcessInfo.processInfo
        if info.isLowPowerModeEnabled { return false }
        switch info.thermalState {
        case .nominal, .fair: return true
        default: return false
        }
    }
}
