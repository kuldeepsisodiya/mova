import Foundation
import CryptoKit

protocol HistoryPersisting: Sendable {
    func load() throws -> [TranslationEvent]
    func save(_ events: [TranslationEvent]) throws
    /// Deletes the file and destroys the key, so any copy left on flash is unreadable.
    func wipe() throws
}

/// Stores history encrypted with AES-GCM. The key lives in the Keychain
/// (this-device-only, so it is not migrated to backups or other devices).
/// The file uses complete Data Protection and is excluded from backups.
///
/// Destroying the key is the practical form of erasure. Flash storage
/// cannot guarantee that the overwritten ciphertext is gone.
nonisolated final class EncryptedHistoryFile: HistoryPersisting, @unchecked Sendable {
    private let url: URL
    private let keychain: KeychainStore
    private let keyAccount = "history-key"
    private let lock = NSLock()

    init(directory: URL? = nil, keychain: KeychainStore = KeychainStore()) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.url = base.appendingPathComponent("history.mova", isDirectory: false)
        self.keychain = keychain
    }

    private func key(create: Bool) throws -> SymmetricKey? {
        if let data = try keychain.read(account: keyAccount) { return SymmetricKey(data: data) }
        guard create else { return nil }
        let key = SymmetricKey(size: .bits256)
        try keychain.write(key.withUnsafeBytes { Data($0) }, account: keyAccount)
        return key
    }

    func load() throws -> [TranslationEvent] {
        lock.lock(); defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: url.path), let key = try key(create: false) else { return [] }
        let sealed = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
        let plain = try AES.GCM.open(sealed, using: key)
        return try JSONDecoder.mova.decode([TranslationEvent].self, from: plain)
    }

    func save(_ events: [TranslationEvent]) throws {
        lock.lock(); defer { lock.unlock() }
        guard let key = try key(create: true) else { return }
        let plain = try JSONEncoder.mova.encode(events)
        guard let combined = try AES.GCM.seal(plain, using: key).combined else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try combined.write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try mutableURL.setResourceValues(values)
    }

    func wipe() throws {
        lock.lock(); defer { lock.unlock() }
        try keychain.delete(account: keyAccount)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
