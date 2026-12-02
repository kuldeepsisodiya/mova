import Foundation
import CryptoKit
import CommonCrypto

/// A password hashed with PBKDF2-HMAC-SHA256 and a unique random salt.
nonisolated struct PasswordHash: Codable, Sendable, Equatable {
    var salt: Data
    var hash: Data
    var iterations: Int

    static let defaultIterations = 210_000

    static func make(_ password: String, iterations: Int = defaultIterations) -> PasswordHash {
        let salt = SecureRandom.bytes(16)
        return PasswordHash(salt: salt, hash: derive(password, salt: salt, iterations: iterations), iterations: iterations)
    }

    func matches(_ password: String) -> Bool {
        ConstantTime.equals(Self.derive(password, salt: salt, iterations: iterations), hash)
    }

    static func derive(_ password: String, salt: Data, iterations: Int) -> Data {
        let passwordBytes = Array(password.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBuffer in
            passwordBytes.withUnsafeBufferPointer { pw in
                pw.withMemoryRebound(to: Int8.self) { pwChars in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         pwChars.baseAddress, pw.count,
                                         saltBuffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                         UInt32(iterations), &derived, derived.count)
                }
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 failed")
        return Data(derived)
    }
}

nonisolated enum SecureRandom {
    static func bytes(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "Secure random generation failed")
        return data
    }

    static func token() -> String {
        bytes(32).base64URLEncoded
    }

    /// A strong, readable password: 4 groups of 5 from an unambiguous alphabet (~100 bits).
    static func password() -> String {
        let alphabet = Array("abcdefghjkmnpqrstuvwxyzACDEFGHJKLMNPQRTUVWXY2346789")
        var groups: [String] = []
        for _ in 0..<4 {
            var group = ""
            while group.count < 5 {
                // Rejection sampling avoids modulo bias.
                let byte = Int(bytes(1)[0])
                if byte < (256 / alphabet.count) * alphabet.count { group.append(alphabet[byte % alphabet.count]) }
            }
            groups.append(group)
        }
        return groups.joined(separator: "-")
    }
}

nonisolated enum ConstantTime {
    static func equals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[a.startIndex + i] ^ b[b.startIndex + i] }
        return diff == 0
    }
}

extension Data {
    nonisolated var base64URLEncoded: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// A browser that has unlocked the dashboard.
nonisolated struct DeviceSession: Sendable, Identifiable, Hashable {
    var id: UUID
    /// SHA-256 of the bearer token. The raw token is only ever held by the browser.
    var tokenHash: Data
    var created: Date
    var lastSeen: Date
    var expires: Date
    var userAgent: String
    var address: String
    var trusted: Bool

    var deviceName: String {
        let ua = userAgent
        if ua.contains("iPhone") { return "iPhone" }
        if ua.contains("iPad") { return "iPad" }
        if ua.contains("Android") { return "Android" }
        if ua.contains("Macintosh") { return "Mac" }
        if ua.contains("Windows") { return "Windows PC" }
        if ua.contains("SMART-TV") || ua.contains("Tizen") || ua.contains("Web0S") { return "TV" }
        return "Browser"
    }
}

nonisolated enum LoginResult: Sendable, Equatable {
    case success(token: String, session: DeviceSession)
    case wrongPassword(remainingAttempts: Int)
    case lockedOut(retryAfter: TimeInterval)
}

/// Owns the dashboard password and every browser session.
actor DashboardAuth {
    static let standardSessionLifetime: TimeInterval = 60 * 60 * 12
    static let trustedSessionLifetime: TimeInterval = 60 * 60 * 24 * 30
    static let maxAttempts = 5
    static let baseLockout: TimeInterval = 30

    private let keychain: KeychainStore
    private let account = "dashboard-password"
    private let clock: @Sendable () -> Date
    private var passwordHash: PasswordHash?
    private var sessions: [UUID: DeviceSession] = [:]
    private var failures: [String: (count: Int, lockedUntil: Date?, lockouts: Int)] = [:]

    init(keychain: KeychainStore = KeychainStore(), clock: @escaping @Sendable () -> Date = { Date() }) {
        self.keychain = keychain
        self.clock = clock
    }

    /// Loads the stored hash. Returns a newly generated password when none existed,
    /// so the app can show it once. The plaintext is never stored.
    func bootstrap() -> String? {
        if let data = try? keychain.read(account: account),
           let stored = try? JSONDecoder().decode(PasswordHash.self, from: data) {
            passwordHash = stored
            return nil
        }
        let generated = SecureRandom.password()
        try? setPassword(generated)
        return generated
    }

    var hasPassword: Bool { passwordHash != nil }

    /// Changes the password and logs every device out.
    func setPassword(_ password: String) throws {
        let hash = PasswordHash.make(password)
        try keychain.write(try JSONEncoder().encode(hash), account: account)
        passwordHash = hash
        sessions.removeAll()
    }

    func login(password: String, address: String, userAgent: String, trusted: Bool) -> LoginResult {
        let now = clock()
        var record = failures[address] ?? (0, nil, 0)
        if let until = record.lockedUntil, until > now {
            return .lockedOut(retryAfter: until.timeIntervalSince(now))
        }
        guard let passwordHash, passwordHash.matches(password) else {
            record.count += 1
            if record.count >= Self.maxAttempts {
                // Each lockout doubles: 30s, 60s, 120s…
                record.lockouts += 1
                let duration = Self.baseLockout * pow(2, Double(record.lockouts - 1))
                record.lockedUntil = now.addingTimeInterval(duration)
                record.count = 0
                failures[address] = record
                return .lockedOut(retryAfter: duration)
            }
            failures[address] = record
            return .wrongPassword(remainingAttempts: Self.maxAttempts - record.count)
        }
        failures[address] = nil
        let token = SecureRandom.token()
        let session = DeviceSession(
            id: UUID(), tokenHash: Self.hash(token), created: now, lastSeen: now,
            expires: now.addingTimeInterval(trusted ? Self.trustedSessionLifetime : Self.standardSessionLifetime),
            userAgent: String(userAgent.prefix(200)), address: address, trusted: trusted)
        sessions[session.id] = session
        return .success(token: token, session: session)
    }

    /// Validates a bearer token and refreshes `lastSeen`. Expired sessions are removed.
    func validate(token: String?) -> DeviceSession? {
        guard let token, !token.isEmpty else { return nil }
        let now = clock()
        let candidate = Self.hash(token)
        // Compare every session in constant time so timing doesn't reveal a partial match.
        var match: DeviceSession?
        for session in sessions.values where ConstantTime.equals(session.tokenHash, candidate) {
            match = session
        }
        guard var session = match else { return nil }
        if session.expires <= now {
            sessions[session.id] = nil
            return nil
        }
        session.lastSeen = now
        sessions[session.id] = session
        return session
    }

    func logout(token: String?) {
        guard let session = validate(token: token) else { return }
        sessions[session.id] = nil
    }

    func revoke(_ id: UUID) { sessions[id] = nil }

    func revokeAll() { sessions.removeAll() }

    func activeSessions() -> [DeviceSession] {
        let now = clock()
        sessions = sessions.filter { $0.value.expires > now }
        return sessions.values.sorted { $0.lastSeen > $1.lastSeen }
    }

    /// Emergency wipe: drop sessions and destroy the stored password.
    func destroyCredentials() {
        sessions.removeAll()
        failures.removeAll()
        try? keychain.delete(account: account)
        passwordHash = nil
    }

    static func hash(_ token: String) -> Data {
        Data(SHA256.hash(data: Data(token.utf8)))
    }
}
