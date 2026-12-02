import Foundation
import Testing
@testable import Mova

@Suite("Broadcast hand-off")
struct BroadcastTests {
    func mailbox(limit: Int = 200) -> BroadcastMailbox {
        BroadcastMailbox(directory: FileManager.default.temporaryDirectory.appendingPathComponent("mova-bc-\(UUID())"), limit: limit)
    }

    func item(_ text: String, at date: Date, translated: String? = "अनुवाद") -> BroadcastItem {
        BroadcastItem(id: UUID(), timestamp: date, originalText: text, translatedText: translated,
                      sourceLanguage: "en", targetLanguage: "hi", latencyMs: 40, box: TextBox(x: 0, y: 0, width: 1, height: 0.1))
    }

    @Test("Items round-trip oldest first, and draining deletes them")
    func roundTrip() throws {
        let box = mailbox()
        let now = Date()
        try box.post(item("second", at: now), maxAge: 900, keepLatestOnly: false, now: now)
        try box.post(item("first", at: now.addingTimeInterval(-10)), maxAge: 900, keepLatestOnly: false, now: now)
        let drained = box.drain()
        #expect(drained.map(\.originalText) == ["first", "second"])
        #expect(box.pendingCount == 0)
        #expect(box.drain().isEmpty)
    }

    @Test("Untranslated items keep a nil translation for the app to fill in")
    func untranslated() throws {
        let box = mailbox()
        try box.post(item("hello", at: .now, translated: nil), maxAge: 900, keepLatestOnly: false)
        #expect(box.drain().first?.translatedText == nil)
    }

    @Test("Items past the retention window are pruned when new ones arrive")
    func ageLimit() throws {
        let box = mailbox()
        let now = Date()
        try box.post(item("old", at: now.addingTimeInterval(-1000)), maxAge: 900, keepLatestOnly: false, now: now)
        try box.post(item("new", at: now), maxAge: 900, keepLatestOnly: false, now: now)
        #expect(box.drain().map(\.originalText) == ["new"])
    }

    @Test("Zero history keeps only the newest waiting item")
    func zeroHistory() throws {
        let box = mailbox()
        let now = Date()
        for i in 0..<5 {
            try box.post(item("line \(i)", at: now.addingTimeInterval(Double(i))), maxAge: nil, keepLatestOnly: true, now: now)
        }
        #expect(box.drain().map(\.originalText) == ["line 4"])
    }

    @Test("The mailbox never holds more than its limit")
    func countLimit() throws {
        let box = mailbox(limit: 3)
        let now = Date()
        for i in 0..<10 {
            try box.post(item("line \(i)", at: now.addingTimeInterval(Double(i))), maxAge: nil, keepLatestOnly: false, now: now)
        }
        #expect(box.drain().map(\.originalText) == ["line 7", "line 8", "line 9"])
    }

    @Test("Wipe removes everything waiting")
    func wipe() throws {
        let box = mailbox()
        try box.post(item("secret", at: .now), maxAge: 900, keepLatestOnly: false)
        box.wipeItems()
        #expect(box.pendingCount == 0)
    }

    @Test("Settings and status round-trip")
    func settingsAndStatus() throws {
        let box = mailbox()
        var settings = BroadcastSettings.fallback
        settings.targetLanguage = "ar"
        settings.appInForeground = true
        settings.updated = Date(timeIntervalSince1970: 1_800_000_000)
        try box.writeSettings(settings)
        #expect(box.readSettings() == settings)
        let status = BroadcastStatus(phase: .running, heartbeat: Date(timeIntervalSince1970: 1_800_000_000), message: nil)
        try box.writeStatus(status)
        #expect(box.readStatus() == status)
    }

    @Test("Frames are skipped while Mova is in front, unless that flag is stale")
    func foregroundGate() {
        let now = Date()
        var settings = BroadcastSettings.fallback
        settings.appInForeground = false
        #expect(settings.shouldProcessFrames(now: now))
        settings.appInForeground = true
        settings.updated = now.addingTimeInterval(-5)
        #expect(!settings.shouldProcessFrames(now: now))
        settings.updated = now.addingTimeInterval(-(BroadcastSettings.foregroundStaleAfter + 1))
        #expect(settings.shouldProcessFrames(now: now))
    }

    @Test("A broadcast whose heartbeat stopped counts as ended")
    func staleStatus() {
        let now = Date()
        #expect(BroadcastStatus(phase: .running, heartbeat: now.addingTimeInterval(-5)).effectivePhase(now: now) == .running)
        #expect(BroadcastStatus(phase: .running, heartbeat: now.addingTimeInterval(-60)).effectivePhase(now: now) == .idle)
    }
}
