import Foundation
import Translation

nonisolated enum MacTranslationError: Error, Equatable {
    /// The pair exists but isn't downloaded. Carries the resolved variants to download.
    case needsDownload(source: Locale.Language, target: Locale.Language)
    case unsupported(source: Locale.Language, target: Locale.Language)
    case failed(String)
}

/// On-device translation with Apple's Translation framework.
/// Uses `installedSource:` sessions, so it never shows UI: downloads go through
/// `.translationTask` in MainView instead.
actor MacTranslator {
    private var sessions: [String: TranslationSession] = [:]
    private var resolved: [String: LanguageVariants.Resolution] = [:]
    private var cache = LRUCache(capacity: 600)
    static let timeout: TimeInterval = 8
    /// One request at a time. Actors interleave at `await`, and two overlapping requests on one
    /// TranslationSession (a speech line and screen text, say) can leave both waiting forever.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    func translate(_ original: String, from source: Locale.Language, to target: Locale.Language) async throws -> String {
        let text: String
        switch Glossary.shared.apply(to: original, target: target) {
        case .done(let translation): return translation
        case .translate(let prepared): text = prepared
        }
        let pairKey = "\(source.maximalIdentifier)>\(target.maximalIdentifier)"
        let cacheKey = "\(pairKey)|\(text)"
        if let hit = cache.value(for: cacheKey) { return hit }
        await acquire()
        defer { release() }
        if let hit = cache.value(for: cacheKey) { return hit }

        let resolution: LanguageVariants.Resolution
        if let cached = resolved[pairKey], cached.status == .installed {
            resolution = cached
        } else {
            resolution = await LanguageVariants.resolve(source, target)
            resolved[pairKey] = resolution
        }
        switch resolution.status {
        case .installed: break
        case .supported: throw MacTranslationError.needsDownload(source: resolution.source, target: resolution.target)
        case .unsupported: throw MacTranslationError.unsupported(source: resolution.source, target: resolution.target)
        @unknown default: break
        }

        let sessionKey = "\(resolution.source.maximalIdentifier)>\(resolution.target.maximalIdentifier)"
        let session = sessions[sessionKey] ?? TranslationSession(installedSource: resolution.source, target: resolution.target)
        sessions[sessionKey] = session
        // TranslationSession isn't Sendable. It's only used from this actor, one call at a time.
        nonisolated(unsafe) let active = session
        do {
            // The system service sometimes stops answering after a long run. Give up on a call
            // after 8 seconds and start a fresh session instead of waiting forever.
            // Not a task group: a group waits for every child, so a call that ignores
            // cancellation would hold it past the timeout.
            let output = try await Self.withTimeout(Self.timeout) { try await active.translate(text).targetText }
            cache.insert(output, for: cacheKey)
            return output
        } catch {
            sessions[sessionKey] = nil
            active.cancel()
            resolved[pairKey] = nil
            if let error = error as? MacTranslationError { throw error }
            if Self.needsDownload(error) {
                throw MacTranslationError.needsDownload(source: resolution.source, target: resolution.target)
            }
            throw MacTranslationError.failed(error.localizedDescription)
        }
    }

    /// Runs `operation`, but returns (with an error) after `seconds` even if it never finishes.
    static func withTimeout(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> String) async throws -> String {
        let once = ResumeOnce()
        return try await withCheckedThrowingContinuation { continuation in
            once.set(continuation)
            let work = Task {
                do { once.resume(.success(try await operation())) } catch { once.resume(.failure(error)) }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if once.resume(.failure(MacTranslationError.failed("macOS took more than \(Int(seconds)) seconds to translate."))) {
                    work.cancel()
                }
            }
        }
    }

    /// Headless sessions fail instead of asking when assets are missing or need approval.
    /// Seen on iOS 27.2 as TranslationErrorDomain code 16.
    static func needsDownload(_ error: Error) -> Bool {
        if TranslationError.notInstalled ~= error { return true }
        let nsError = error as NSError
        return nsError.domain == "TranslationErrorDomain" && nsError.code == 16
    }

    func reset() {
        for session in sessions.values { session.cancel() }
        sessions.removeAll()
        resolved.removeAll()
    }
}

/// A small bounded LRU cache of translations.
nonisolated struct LRUCache: Sendable {
    private var storage: [String: String] = [:]
    private var order: [String] = []
    let capacity: Int

    init(capacity: Int) { self.capacity = capacity }

    mutating func value(for key: String) -> String? {
        guard let value = storage[key] else { return nil }
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
        return value
    }

    mutating func insert(_ value: String, for key: String) {
        if storage[key] == nil, storage.count >= capacity, let oldest = order.first {
            order.removeFirst()
            storage[oldest] = nil
        }
        storage[key] = value
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }
}

/// Resumes a continuation exactly once, whichever side finishes first.
nonisolated final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?

    func set(_ continuation: CheckedContinuation<String, Error>) {
        lock.withLock { self.continuation = continuation }
    }

    @discardableResult
    func resume(_ result: Result<String, Error>) -> Bool {
        let continuation: CheckedContinuation<String, Error>? = lock.withLock {
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
        return continuation != nil
    }
}
