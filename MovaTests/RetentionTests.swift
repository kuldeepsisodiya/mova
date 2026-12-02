import Testing
import Foundation
@testable import Mova

/// A clock tests can move forward.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

func makeEvent(_ text: String, at date: Date, id: UUID = UUID(), final: Bool = true) -> TranslationEvent {
    TranslationEvent(id: id, timestamp: date, source: .screen, originalText: text, translatedText: "t:" + text,
                     sourceLanguage: "en", targetLanguage: "hi", latencyMs: 10, isFinal: final)
}

final class MemoryPersistence: HistoryPersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [TranslationEvent] = []
    private(set) var wipes = 0
    func load() throws -> [TranslationEvent] { lock.withLock { stored } }
    func save(_ events: [TranslationEvent]) throws { lock.withLock { stored = events } }
    func wipe() throws { lock.withLock { stored = []; wipes += 1 } }
    var count: Int { lock.withLock { stored.count } }
}

@Suite("Retention")
struct RetentionTests {
    @Test("15-minute policy keeps only the last 15 minutes (10:30 keeps after 10:15)")
    func fifteenMinuteWindow() async {
        let clock = TestClock()
        let store = RetentionStore(policy: .fifteenMinutes, clock: { clock.now })
        let start = clock.now
        await store.record(makeEvent("old", at: start))
        clock.advance(10 * 60)
        await store.record(makeEvent("mid", at: clock.now))
        clock.advance(6 * 60) // 16 minutes after "old"
        let valid = await store.validEvents()
        #expect(valid.map(\.originalText) == ["mid"])
    }

    @Test("Expiry is enforced on read even without the purge timer")
    func expiryOnRead() async {
        let clock = TestClock()
        let store = RetentionStore(policy: .fiveMinutes, clock: { clock.now })
        await store.record(makeEvent("a", at: clock.now))
        clock.advance(5 * 60 + 1)
        #expect(await store.latest() == nil)
        #expect(await store.search("a").isEmpty)
    }

    @Test("Zero history keeps only the current translation")
    func zeroHistory() async {
        let store = RetentionStore(policy: .zeroHistory)
        await store.record(makeEvent("one", at: .now))
        await store.record(makeEvent("two", at: .now))
        #expect(await store.validEvents().map(\.originalText) == ["two"])
    }

    @Test("Session-only clears when translation stops")
    func sessionOnly() async {
        let store = RetentionStore(policy: .sessionOnly)
        await store.record(makeEvent("x", at: .now))
        await store.sessionEnded(clearAll: false)
        #expect(await store.validEvents().isEmpty)
    }

    @Test("Partial results are replaced in place, not duplicated")
    func partialReplacement() async {
        let store = RetentionStore(policy: .oneHour)
        let id = UUID()
        await store.record(makeEvent("hel", at: .now, id: id, final: false))
        await store.record(makeEvent("hello", at: .now, id: id, final: true))
        let events = await store.validEvents()
        #expect(events.count == 1)
        #expect(events.first?.originalText == "hello")
        #expect(events.first?.isFinal == true)
    }

    @Test("Expired ids are broadcast so dashboards can remove them")
    func broadcastsExpiry() async throws {
        let clock = TestClock()
        let store = RetentionStore(policy: .fiveMinutes, clock: { clock.now })
        let stream = await store.changes()
        let event = makeEvent("gone", at: clock.now)
        await store.record(event)
        clock.advance(301)
        await store.purge()
        var iterator = stream.makeAsyncIterator()
        var expired: [UUID] = []
        for _ in 0..<2 {
            if case .expired(let ids) = await iterator.next() { expired = ids }
        }
        #expect(expired == [event.id])
    }

    @Test("Only persisting policies write to disk; switching away wipes the file")
    func persistence() async {
        let disk = MemoryPersistence()
        let store = RetentionStore(policy: .fifteenMinutes, persistence: disk)
        await store.record(makeEvent("a", at: .now))
        #expect(disk.count == 0)
        await store.setPolicy(.keepEverything)
        #expect(disk.count == 1)
        await store.setPolicy(.fiveMinutes)
        #expect(disk.count == 0)
        #expect(disk.wipes >= 1)
    }

    @Test("In-memory buffer is bounded")
    func bounded() async {
        let store = RetentionStore(policy: .keepEverything)
        for i in 0..<(RetentionStore.maxInMemoryEvents + 10) {
            await store.record(makeEvent("\(i)", at: .now))
        }
        #expect(await store.validEvents().count == RetentionStore.maxInMemoryEvents)
    }

    @Test("Keep Everything is never the default")
    func defaultPolicy() {
        #expect(RetentionPolicy.default == .fifteenMinutes)
        #expect(Preferences().retention != .keepEverything)
    }

    @Test("Encrypted file round-trips and wipe destroys it")
    func encryptedFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = EncryptedHistoryFile(directory: dir, keychain: KeychainStore(service: "app.mova.tests.\(UUID())"))
        let event = makeEvent("secret", at: Date(timeIntervalSince1970: 1_800_000_000))
        try file.save([event])
        let raw = try Data(contentsOf: dir.appendingPathComponent("history.mova"))
        #expect(raw.range(of: Data("secret".utf8)) == nil, "Plaintext must not appear on disk")
        #expect(try file.load() == [event])
        try file.wipe()
        #expect(try file.load().isEmpty)
    }
}
