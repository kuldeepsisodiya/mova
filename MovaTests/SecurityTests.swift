import Testing
import Foundation
@testable import Mova

@Suite("Security")
struct SecurityTests {
    func makeAuth(_ clock: TestClock = TestClock()) -> DashboardAuth {
        DashboardAuth(keychain: KeychainStore(service: "app.mova.tests.\(UUID())"), clock: { clock.now })
    }

    @Test("PBKDF2-HMAC-SHA256 matches the published test vector")
    func pbkdf2Vector() {
        let derived = PasswordHash.derive("password", salt: Data("salt".utf8), iterations: 1)
        #expect(derived.map { String(format: "%02x", $0) }.joined() ==
                "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
    }

    @Test("Hashes use unique salts")
    func uniqueSalt() {
        let a = PasswordHash.make("same", iterations: 1000)
        let b = PasswordHash.make("same", iterations: 1000)
        #expect(a.salt != b.salt)
        #expect(a.hash != b.hash)
        #expect(a.matches("same"))
        #expect(!a.matches("Same"))
    }

    @Test("Generated passwords are long and varied")
    func generatedPassword() {
        let p = SecureRandom.password()
        #expect(p.count == 23)
        #expect(p != SecureRandom.password())
    }

    @Test("Constant-time compare")
    func constantTime() {
        #expect(ConstantTime.equals(Data([1, 2, 3]), Data([1, 2, 3])))
        #expect(!ConstantTime.equals(Data([1, 2, 3]), Data([1, 2, 4])))
        #expect(!ConstantTime.equals(Data([1, 2]), Data([1, 2, 3])))
    }

    @Test("Bootstrap generates a password once and never returns it again")
    func bootstrap() async {
        let keychain = KeychainStore(service: "app.mova.tests.\(UUID())")
        let first = DashboardAuth(keychain: keychain)
        let generated = await first.bootstrap()
        #expect(generated != nil)
        let second = DashboardAuth(keychain: keychain)
        #expect(await second.bootstrap() == nil)
        #expect(await second.hasPassword)
        // Stored value is a hash, not the plaintext.
        let stored = try? keychain.read(account: "dashboard-password")
        #expect(stored.map { String(decoding: $0, as: UTF8.self).contains(generated!) } == false)
    }

    @Test("Brute force triggers a lockout that grows")
    func lockout() async throws {
        let clock = TestClock()
        let auth = makeAuth(clock)
        try await auth.setPassword("correct-horse")
        for attempt in 1..<DashboardAuth.maxAttempts {
            let result = await auth.login(password: "nope", address: "10.0.0.2", userAgent: "", trusted: false)
            #expect(result == .wrongPassword(remainingAttempts: DashboardAuth.maxAttempts - attempt))
        }
        let locked = await auth.login(password: "nope", address: "10.0.0.2", userAgent: "", trusted: false)
        #expect(locked == .lockedOut(retryAfter: 30))
        // Even the right password is refused while locked out.
        if case .success = await auth.login(password: "correct-horse", address: "10.0.0.2", userAgent: "", trusted: false) {
            Issue.record("Login succeeded during lockout")
        }
        // Other clients aren't affected.
        if case .success = await auth.login(password: "correct-horse", address: "10.0.0.3", userAgent: "", trusted: false) {} else {
            Issue.record("Lockout leaked to another address")
        }
        clock.advance(31)
        for _ in 0..<DashboardAuth.maxAttempts { _ = await auth.login(password: "nope", address: "10.0.0.2", userAgent: "", trusted: false) }
        let second = await auth.login(password: "nope", address: "10.0.0.2", userAgent: "", trusted: false)
        #expect(second == .lockedOut(retryAfter: 60))
    }

    @Test("Sessions validate, expire, and are revoked by a password change")
    func sessions() async throws {
        let clock = TestClock()
        let auth = makeAuth(clock)
        try await auth.setPassword("pw-123456")
        guard case .success(let token, _) = await auth.login(password: "pw-123456", address: "127.0.0.1", userAgent: "Macintosh", trusted: false) else {
            Issue.record("login failed"); return
        }
        #expect(await auth.validate(token: token) != nil)
        #expect(await auth.validate(token: token + "x") == nil)
        #expect(await auth.validate(token: nil) == nil)

        try await auth.setPassword("new-password")
        #expect(await auth.validate(token: token) == nil, "Password change must invalidate sessions")

        guard case .success(let token2, _) = await auth.login(password: "new-password", address: "127.0.0.1", userAgent: "", trusted: false) else {
            Issue.record("login failed"); return
        }
        clock.advance(DashboardAuth.standardSessionLifetime + 1)
        #expect(await auth.validate(token: token2) == nil, "Expired token must be rejected")
    }

    @Test("Individual and all-device revocation")
    func revocation() async throws {
        let auth = makeAuth()
        try await auth.setPassword("pw-abcdef")
        guard case .success(let a, let sessionA) = await auth.login(password: "pw-abcdef", address: "1", userAgent: "iPhone", trusted: false),
              case .success(let b, _) = await auth.login(password: "pw-abcdef", address: "2", userAgent: "Windows", trusted: true) else {
            Issue.record("login failed"); return
        }
        #expect(await auth.activeSessions().count == 2)
        await auth.revoke(sessionA.id)
        #expect(await auth.validate(token: a) == nil)
        #expect(await auth.validate(token: b) != nil)
        await auth.revokeAll()
        #expect(await auth.validate(token: b) == nil)
    }

    @Test("Emergency wipe destroys credentials")
    func wipe() async throws {
        let auth = makeAuth()
        try await auth.setPassword("pw-wipe-me")
        guard case .success(let token, _) = await auth.login(password: "pw-wipe-me", address: "1", userAgent: "", trusted: false) else { return }
        await auth.destroyCredentials()
        #expect(await auth.validate(token: token) == nil)
        #expect(await auth.hasPassword == false)
        if case .success = await auth.login(password: "pw-wipe-me", address: "1", userAgent: "", trusted: false) {
            Issue.record("Old password still works after wipe")
        }
    }
}
