import Foundation

/// Changes the store announces so every surface (app, dashboard) stays in sync.
nonisolated enum HistoryChange: Sendable {
    case added(TranslationEvent)
    /// A partial result was replaced in place.
    case updated(TranslationEvent)
    case expired([UUID])
    case cleared
}

/// The single source of truth for translation history.
///
/// Content lives in a bounded in-memory buffer. It is only written to disk
/// when the retention policy explicitly asks for persistence, and then only
/// through `EncryptedHistoryFile`. Expiry is enforced on every read, so stale
/// data is never returned even if the purge timer has not fired yet
/// (for example right after the app resumes from suspension).
actor RetentionStore {
    static let maxInMemoryEvents = 2_000

    private(set) var policy: RetentionPolicy
    private var events: [TranslationEvent] = []
    private var continuations: [UUID: AsyncStream<HistoryChange>.Continuation] = [:]
    private let persistence: HistoryPersisting?
    private let clock: @Sendable () -> Date
    private var purgeTask: Task<Void, Never>?

    init(policy: RetentionPolicy = .default,
         persistence: HistoryPersisting? = nil,
         clock: @escaping @Sendable () -> Date = { Date() }) {
        self.policy = policy
        self.persistence = persistence
        self.clock = clock
    }

    // MARK: Lifecycle

    /// Loads persisted history (if the policy allows) and starts the purge loop.
    func start(purgeInterval: Duration = .seconds(5)) async {
        if policy.persists, let persistence {
            events = (try? persistence.load()) ?? []
        } else {
            // A previous policy may have persisted data; never leave it behind.
            try? persistence?.wipe()
        }
        purge()
        purgeTask?.cancel()
        purgeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: purgeInterval)
                await self?.purge()
            }
        }
    }

    func stop() {
        purgeTask?.cancel()
        purgeTask = nil
    }

    // MARK: Observing

    func changes() -> AsyncStream<HistoryChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<HistoryChange>.makeStream(bufferingPolicy: .bufferingNewest(256))
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    private func broadcast(_ change: HistoryChange) {
        for continuation in continuations.values { continuation.yield(change) }
    }

    // MARK: Writing

    /// Adds a new event, or replaces a partial event that has the same id.
    func record(_ event: TranslationEvent) {
        if let index = events.firstIndex(where: { $0.id == event.id }) {
            events[index] = event
            broadcast(.updated(event))
        } else {
            events.append(event)
            broadcast(.added(event))
        }
        if events.count > Self.maxInMemoryEvents {
            let overflow = events.prefix(events.count - Self.maxInMemoryEvents).map(\.id)
            events.removeFirst(overflow.count)
            broadcast(.expired(Array(overflow)))
        }
        purge()
        persistIfNeeded()
    }

    func setPolicy(_ newPolicy: RetentionPolicy) {
        let wasPersisting = policy.persists
        policy = newPolicy
        if wasPersisting && !newPolicy.persists { try? persistence?.wipe() }
        purge()
        persistIfNeeded()
    }

    /// Called when a translation session ends.
    func sessionEnded(clearAll: Bool) {
        if clearAll || policy == .sessionOnly { clear() }
    }

    func clear() {
        events.removeAll()
        try? persistence?.wipe()
        broadcast(.cleared)
    }

    // MARK: Reading — expiry is enforced before anything is returned.

    func validEvents() -> [TranslationEvent] {
        purge()
        return events
    }

    func latest() -> TranslationEvent? {
        purge()
        return events.last
    }

    func search(_ query: String) -> [TranslationEvent] {
        purge()
        guard !query.isEmpty else { return events }
        return events.filter {
            $0.originalText.localizedCaseInsensitiveContains(query) ||
            $0.translatedText.localizedCaseInsensitiveContains(query)
        }
    }

    func delete(_ ids: Set<UUID>) {
        events.removeAll { ids.contains($0.id) }
        broadcast(.expired(Array(ids)))
        persistIfNeeded()
    }

    // MARK: Expiry

    /// Removes everything the policy no longer allows. Safe to call often.
    @discardableResult
    func purge() -> [UUID] {
        var removed: [UUID] = []
        if policy == .zeroHistory {
            // Keep only the newest item.
            if events.count > 1 {
                removed = events.dropLast().map(\.id)
                events = [events[events.count - 1]]
            }
        } else if let maxAge = policy.maxAge {
            let cutoff = clock().addingTimeInterval(-maxAge)
            // Filter rather than slice: partial results may be updated in place,
            // so the buffer is not guaranteed to be strictly time-ordered.
            removed = events.filter { $0.timestamp < cutoff }.map(\.id)
            if !removed.isEmpty { events.removeAll { $0.timestamp < cutoff } }
        }
        if !removed.isEmpty {
            broadcast(.expired(removed))
            persistIfNeeded()
        }
        return removed
    }

    private func persistIfNeeded() {
        guard policy.persists, let persistence else { return }
        try? persistence.save(events)
    }
}
