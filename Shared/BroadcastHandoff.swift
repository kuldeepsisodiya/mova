import Foundation

/// Identifiers shared by the app and the broadcast upload extension.
nonisolated enum BroadcastShared {
    static let appGroup = "group.app.mova.Mova"
    static let extensionBundleID = "app.mova.Mova.Broadcast"
    /// Posted by the extension when new items are in the mailbox.
    static let itemsChanged = "app.mova.broadcast.items"
    /// Posted by the extension when the broadcast starts, pauses, resumes or ends.
    static let statusChanged = "app.mova.broadcast.status"
    /// Posted by the app when the settings change, including when it enters or leaves the foreground.
    static let settingsChanged = "app.mova.broadcast.settings"
}

/// What the app tells the extension. Written by the app, read by the extension.
nonisolated struct BroadcastSettings: Codable, Sendable, Equatable {
    var sourceLanguage: String?
    var targetLanguage: String
    var framesPerSecond: Double
    /// How long an untranslated or unread item may wait in the mailbox. `nil` means no time limit.
    var maxAge: TimeInterval?
    /// Zero history: only the newest item is kept.
    var keepLatestOnly: Bool
    /// While Mova itself is on screen the broadcast would capture Mova's own
    /// translations and translate them again, so the extension skips frames.
    var appInForeground: Bool
    /// When `appInForeground` was last confirmed. A stale value (the app crashed or was
    /// killed while in front) is ignored, so capture doesn't stop forever.
    var updated: Date

    static let foregroundStaleAfter: TimeInterval = 30

    static let fallback = BroadcastSettings(sourceLanguage: "en", targetLanguage: "hi", framesPerSecond: 1,
                                            maxAge: 15 * 60, keepLatestOnly: false, appInForeground: false,
                                            updated: .distantPast)

    /// Whether the extension should run OCR on frames right now.
    func shouldProcessFrames(now: Date = .now) -> Bool {
        !(appInForeground && now.timeIntervalSince(updated) < Self.foregroundStaleAfter)
    }
}

nonisolated enum BroadcastPhase: String, Codable, Sendable {
    case idle, running, paused
}

/// What the extension tells the app.
nonisolated struct BroadcastStatus: Codable, Sendable, Equatable {
    var phase: BroadcastPhase
    /// Refreshed with every processed frame and at least every few seconds while running.
    var heartbeat: Date
    /// A problem the user should know about, in plain words.
    var message: String?

    static let staleAfter: TimeInterval = 20

    /// A broadcast whose heartbeat stopped (the extension was killed) is reported as idle.
    func effectivePhase(now: Date = .now) -> BroadcastPhase {
        phase != .idle && now.timeIntervalSince(heartbeat) > Self.staleAfter ? .idle : phase
    }
}

/// One block of text recognized by the extension, translated there if possible.
nonisolated struct BroadcastItem: Codable, Sendable, Identifiable, Equatable {
    var id: UUID
    var timestamp: Date
    var originalText: String
    /// `nil` when the extension couldn't translate (the app then translates on receipt).
    var translatedText: String?
    var sourceLanguage: String?
    var targetLanguage: String
    var latencyMs: Int?
    var box: TextBox?
}

/// A small file-based mailbox in the App Group container.
///
/// Each item is its own file, written atomically, so the extension and the app never
/// see a half-written item and never need a shared lock. The app deletes items as it
/// reads them, and the extension prunes anything past the retention limit, so the
/// mailbox never holds more than `limit` items or anything older than `maxAge`.
/// Files use complete Data Protection: unreadable while the iPhone is locked.
nonisolated final class BroadcastMailbox: @unchecked Sendable {
    let directory: URL
    private var items: URL { directory.appendingPathComponent("items", isDirectory: true) }
    private var settingsURL: URL { directory.appendingPathComponent("settings.json") }
    private var statusURL: URL { directory.appendingPathComponent("status.json") }
    let limit: Int

    init(directory: URL, limit: Int = 200) {
        self.directory = directory
        self.limit = limit
        try? FileManager.default.createDirectory(at: directory.appendingPathComponent("items", isDirectory: true),
                                                 withIntermediateDirectories: true)
    }

    /// The shared mailbox, or `nil` if the App Group isn't available (for example, unsigned builds).
    static func shared() -> BroadcastMailbox? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: BroadcastShared.appGroup)
        else { return nil }
        var url = container.appendingPathComponent("Broadcast", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return BroadcastMailbox(directory: url)
    }

    // MARK: Settings and status

    func writeSettings(_ settings: BroadcastSettings) throws {
        try JSONEncoder.mova.encode(settings).write(to: settingsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func readSettings() -> BroadcastSettings? {
        guard let data = try? Data(contentsOf: settingsURL) else { return nil }
        return try? JSONDecoder.mova.decode(BroadcastSettings.self, from: data)
    }

    func writeStatus(_ status: BroadcastStatus) throws {
        try JSONEncoder.mova.encode(status).write(to: statusURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func readStatus() -> BroadcastStatus? {
        guard let data = try? Data(contentsOf: statusURL) else { return nil }
        return try? JSONDecoder.mova.decode(BroadcastStatus.self, from: data)
    }

    // MARK: Items

    func post(_ item: BroadcastItem, maxAge: TimeInterval?, keepLatestOnly: Bool, now: Date = .now) throws {
        let millis = Int64(item.timestamp.timeIntervalSince1970 * 1000)
        let name = String(format: "%013lld-%@.json", millis, item.id.uuidString)
        try JSONEncoder.mova.encode(item).write(to: items.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
        prune(maxAge: maxAge, keepLatestOnly: keepLatestOnly, now: now)
    }

    /// Reads every waiting item, oldest first, and deletes it.
    func drain() -> [BroadcastItem] {
        itemFiles().compactMap { url in
            defer { try? FileManager.default.removeItem(at: url) }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder.mova.decode(BroadcastItem.self, from: data)
        }
        .sorted { $0.timestamp < $1.timestamp }
    }

    var pendingCount: Int { itemFiles().count }

    /// Removes items past the age limit, and the oldest items beyond the count limit.
    func prune(maxAge: TimeInterval?, keepLatestOnly: Bool, now: Date = .now) {
        let files = itemFiles()
        let keep = keepLatestOnly ? 1 : limit
        var survivors = files
        if let maxAge {
            let cutoff = Int64((now.timeIntervalSince1970 - maxAge) * 1000)
            for url in files where Self.millis(of: url) < cutoff {
                try? FileManager.default.removeItem(at: url)
                survivors.removeAll { $0 == url }
            }
        }
        if survivors.count > keep {
            for url in survivors.prefix(survivors.count - keep) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Deletes every waiting item (Clear history, Emergency wipe).
    func wipeItems() {
        for url in itemFiles() { try? FileManager.default.removeItem(at: url) }
    }

    private func itemFiles() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: items, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func millis(of url: URL) -> Int64 {
        Int64(url.lastPathComponent.prefix(13)) ?? 0
    }
}

/// Darwin notifications carry no payload, only a name, which is all the mailbox needs.
nonisolated enum DarwinNotifier {
    static func post(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(name as CFString), nil, nil, true)
    }
}

/// Observes Darwin notifications by name and calls the handler on the main queue.
nonisolated final class DarwinObserver: @unchecked Sendable {
    private let names: [String]
    private let handler: @Sendable (String) -> Void

    init(names: [String], handler: @escaping @Sendable (String) -> Void) {
        self.names = names
        self.handler = handler
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        for name in names {
            CFNotificationCenterAddObserver(center, observer, { _, observer, name, _, _ in
                guard let observer, let name else { return }
                let me = Unmanaged<DarwinObserver>.fromOpaque(observer).takeUnretainedValue()
                let value = name.rawValue as String
                DispatchQueue.main.async { me.handler(value) }
            }, name as CFString, nil, .deliverImmediately)
        }
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                                Unmanaged.passUnretained(self).toOpaque())
    }
}
