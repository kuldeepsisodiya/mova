import Testing
import Foundation
@testable import Mova

struct StubDataSource: DashboardDataSource {
    func status() async -> DashboardStatus {
        DashboardStatus(active: true, paused: false, mode: "screen", sourceLanguage: "en", targetLanguage: "hi",
                        startedAt: nil, retention: "15 minutes", retentionSeconds: 900, encrypted: false, networkMode: "localOnly")
    }
    func languages() async -> [DashboardLanguage] { [DashboardLanguage(code: "hi", name: "Hindi")] }
}

func request(_ method: String, _ path: String, headers: [String: String] = [:], body: String = "") -> HTTPRequest {
    var all = ["host": "127.0.0.1:8765"]
    for (k, v) in headers { all[k.lowercased()] = v }
    return HTTPRequest(method: method, path: path, query: [:], headers: all, body: Data(body.utf8))
}

@Suite("HTTP and WebSocket primitives")
struct ProtocolTests {
    @Test("Parses a request with a body")
    func parse() throws {
        let raw = "POST /api/login?x=1 HTTP/1.1\r\nHost: 127.0.0.1:8765\r\nContent-Type: application/json\r\nContent-Length: 4\r\n\r\nabcdEXTRA"
        let (req, consumed) = try #require(try HTTPParser.parse(Data(raw.utf8)))
        #expect(req.method == "POST")
        #expect(req.path == "/api/login")
        #expect(req.query["x"] == "1")
        #expect(req.header("Content-Type") == "application/json")
        #expect(String(decoding: req.body, as: UTF8.self) == "abcd")
        #expect(consumed == raw.utf8.count - 5)
    }

    @Test("Waits for more bytes when the request is incomplete")
    func incomplete() throws {
        #expect(try HTTPParser.parse(Data("GET / HTTP/1.1\r\nHost: x".utf8)) == nil)
        #expect(try HTTPParser.parse(Data("POST / HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc".utf8)) == nil)
    }

    @Test("Rejects malformed and oversized requests")
    func rejects() {
        #expect(throws: HTTPParseError.malformed) { try HTTPParser.parse(Data("NOPE\r\n\r\n".utf8)) }
        #expect(throws: HTTPParseError.malformed) { try HTTPParser.parse(Data("TRACE / HTTP/1.1\r\n\r\n".utf8)) }
        #expect(throws: HTTPParseError.tooLarge) {
            try HTTPParser.parse(Data("POST / HTTP/1.1\r\nContent-Length: 999999\r\n\r\n".utf8))
        }
    }

    @Test("Cookies are parsed")
    func cookies() {
        let req = request("GET", "/", headers: ["Cookie": "a=1; mova_session=tok; b=2"])
        #expect(req.cookies["mova_session"] == "tok")
    }

    @Test("Responses always carry no-store and a strict CSP")
    func securityHeaders() {
        let text = String(decoding: HTTPResponse.json(["a": "b"]).serialized(), as: UTF8.self)
        #expect(text.contains("Cache-Control: no-store"))
        #expect(text.contains("Content-Security-Policy: default-src 'none'"))
        #expect(text.contains("X-Frame-Options: DENY"))
    }

    @Test("WebSocket accept key matches RFC 6455 §1.3")
    func acceptKey() {
        #expect(WebSocket.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    @Test("Decodes a masked client frame (RFC 6455 §5.7 example)")
    func decodeMasked() throws {
        let frame = Data([0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58])
        let (decoded, consumed) = try #require(try WebSocket.decode(frame))
        #expect(decoded.opcode == .text)
        #expect(String(decoding: decoded.payload, as: UTF8.self) == "Hello")
        #expect(consumed == frame.count)
    }

    @Test("Rejects unmasked client frames")
    func unmasked() {
        #expect(throws: WebSocket.DecodeError.unmasked) { try WebSocket.decode(Data([0x81, 0x05, 0x48, 0x65, 0x6c, 0x6c, 0x6f])) }
    }

    @Test("Encodes short, medium and long server frames")
    func encodeLengths() {
        #expect(WebSocket.encode(.text, Data(count: 5)).prefix(2) == Data([0x81, 5]))
        #expect(WebSocket.encode(.text, Data(count: 300)).prefix(4) == Data([0x81, 126, 0x01, 0x2C]))
        let long = WebSocket.encode(.text, Data(count: 70_000))
        #expect(long[1] == 127)
        #expect(long.count == 70_000 + 10)
    }
}

@Suite("Server routing and authorization")
struct RoutingTests {
    func makeServer() async throws -> (LocalServer, DashboardAuth, RetentionStore) {
        let auth = DashboardAuth(keychain: KeychainStore(service: "app.mova.tests.\(UUID())"))
        try await auth.setPassword("dash-pass-1")
        let store = RetentionStore(policy: .fifteenMinutes)
        return (LocalServer(auth: auth, store: store, dataSource: StubDataSource()), auth, store)
    }

    @Test("Content endpoints require authentication")
    func unauthorized() async throws {
        let (server, _, _) = try await makeServer()
        for path in ["/api/status", "/api/history", "/api/languages", "/api/session"] {
            #expect(await server.handle(request("GET", path), from: "127.0.0.1").status == 401, "\(path)")
        }
        #expect(await server.handle(request("GET", "/health"), from: "127.0.0.1").status == 200)
    }

    @Test("Foreign Host headers are refused (DNS rebinding)")
    func host() async throws {
        let (server, _, _) = try await makeServer()
        var req = request("GET", "/health")
        req.headers["host"] = "evil.example:8765"
        #expect(await server.handle(req, from: "127.0.0.1").status == 403)
    }

    @Test("Cross-origin login is refused")
    func crossOriginLogin() async throws {
        let (server, _, _) = try await makeServer()
        let req = request("POST", "/api/login", headers: ["Origin": "http://evil.example", "Content-Type": "application/json"],
                          body: #"{"password":"dash-pass-1"}"#)
        #expect(await server.handle(req, from: "127.0.0.1").status == 403)
    }

    @Test("Login sets an HttpOnly cookie and unlocks history")
    func login() async throws {
        let (server, _, store) = try await makeServer()
        await store.record(makeEvent("hello", at: .now))
        let wrong = request("POST", "/api/login", headers: ["Origin": "http://127.0.0.1:8765", "Content-Type": "application/json"],
                            body: #"{"password":"wrong"}"#)
        #expect(await server.handle(wrong, from: "127.0.0.1").status == 401)

        let good = request("POST", "/api/login", headers: ["Origin": "http://127.0.0.1:8765", "Content-Type": "application/json"],
                           body: #"{"password":"dash-pass-1"}"#)
        let response = await server.handle(good, from: "127.0.0.1")
        #expect(response.status == 200)
        let cookie = try #require(response.headers.first { $0.0 == "Set-Cookie" }?.1)
        #expect(cookie.contains("HttpOnly"))
        #expect(cookie.contains("SameSite=Strict"))
        #expect(!String(decoding: response.body, as: UTF8.self).contains("mova_session"), "Token must not appear in the body")
        let token = String(cookie.split(separator: ";")[0].split(separator: "=")[1])

        let history = await server.handle(request("GET", "/api/history", headers: ["Cookie": "mova_session=\(token)"]), from: "127.0.0.1")
        #expect(history.status == 200)
        let events = try JSONDecoder.mova.decode([TranslationEvent].self, from: history.body)
        #expect(events.map(\.originalText) == ["hello"])
    }

    @Test("WebSocket upgrades need the session cookie and a same-origin Origin")
    func upgradeAuthorization() async throws {
        let (server, auth, _) = try await makeServer()
        guard case .success(let token, _) = await auth.login(password: "dash-pass-1", address: "x", userAgent: "", trusted: false) else { return }
        var headers = ["Upgrade": "websocket", "Connection": "Upgrade", "Sec-WebSocket-Version": "13",
                       "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==", "Origin": "http://127.0.0.1:8765"]
        #expect(await server.authorizeUpgrade(request("GET", "/ws/translation", headers: headers)) == nil)
        headers["Cookie"] = "mova_session=\(token)"
        #expect(await server.authorizeUpgrade(request("GET", "/ws/translation", headers: headers)) != nil)
        headers["Origin"] = "http://evil.example"
        #expect(await server.authorizeUpgrade(request("GET", "/ws/translation", headers: headers)) == nil)
    }
}

/// Talks to a real listener over loopback with URLSession.
@Suite("Live server", .serialized)
struct LiveServerTests {
    static let port: UInt16 = 18_765

    func waitForServer(_ server: LocalServer) async throws {
        let ready = AsyncStream<Bool> { continuation in
            server.onStateChange { state in
                if case .running = state { continuation.yield(true); continuation.finish() }
                if case .failed = state { continuation.yield(false); continuation.finish() }
            }
        }
        server.start(mode: .localOnly, port: Self.port, lanAddress: nil)
        for await ok in ready { #expect(ok, "Server failed to start"); return }
    }

    @Test("End to end: health, lock, login, WebSocket snapshot, live event and expiry")
    func endToEnd() async throws {
        let auth = DashboardAuth(keychain: KeychainStore(service: "app.mova.tests.\(UUID())"))
        try await auth.setPassword("live-pass-1")
        let clock = TestClock(Date())
        let store = RetentionStore(policy: .fiveMinutes, clock: { clock.now })
        await store.record(makeEvent("before connect", at: clock.now))
        let server = LocalServer(auth: auth, store: store, dataSource: StubDataSource())
        try await waitForServer(server)
        defer { server.stop() }

        let base = URL(string: "http://127.0.0.1:\(Self.port)")!
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config)

        let (_, health) = try await session.data(from: base.appendingPathComponent("health"))
        #expect((health as? HTTPURLResponse)?.statusCode == 200)
        #expect((health as? HTTPURLResponse)?.value(forHTTPHeaderField: "Cache-Control")?.contains("no-store") == true)

        let (_, locked) = try await session.data(from: base.appendingPathComponent("api/history"))
        #expect((locked as? HTTPURLResponse)?.statusCode == 401)

        var login = URLRequest(url: base.appendingPathComponent("api/login"))
        login.httpMethod = "POST"
        login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.setValue("http://127.0.0.1:\(Self.port)", forHTTPHeaderField: "Origin")
        login.httpBody = Data(#"{"password":"live-pass-1"}"#.utf8)
        let (_, loginResponse) = try await session.data(for: login)
        #expect((loginResponse as? HTTPURLResponse)?.statusCode == 200)

        let (historyData, history) = try await session.data(from: base.appendingPathComponent("api/history"))
        #expect((history as? HTTPURLResponse)?.statusCode == 200)
        #expect(try JSONDecoder.mova.decode([TranslationEvent].self, from: historyData).count == 1)

        var wsRequest = URLRequest(url: URL(string: "ws://127.0.0.1:\(Self.port)/ws/translation")!)
        wsRequest.setValue("http://127.0.0.1:\(Self.port)", forHTTPHeaderField: "Origin")
        let socket = session.webSocketTask(with: wsRequest)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }

        func nextJSON() async throws -> [String: Any] {
            guard case .string(let text) = try await socket.receive(),
                  let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [:] }
            return object
        }

        let snapshot = try await nextJSON()
        #expect(snapshot["type"] as? String == "snapshot")
        #expect((snapshot["events"] as? [Any])?.count == 1)

        let sent = Date()
        let live = makeEvent("live", at: clock.now)
        await store.record(live)
        let pushed = try await nextJSON()
        let deliveryMs = Date().timeIntervalSince(sent) * 1000
        #expect(pushed["type"] as? String == "event")
        #expect(deliveryMs < 200, "Dashboard delivery took \(Int(deliveryMs)) ms")
        TestMetrics.record("websocket_delivery_ms", deliveryMs)

        clock.advance(301)
        await store.purge()
        let expired = try await nextJSON()
        #expect(expired["type"] as? String == "expired")
        #expect((expired["ids"] as? [String])?.count == 2)
    }

    @Test("Starting twice keeps one working listener (regression: EADDRINUSE on restart)")
    func doubleStart() async throws {
        let auth = DashboardAuth(keychain: KeychainStore(service: "app.mova.tests.\(UUID())"))
        try await auth.setPassword("twice-pass-1")
        let server = LocalServer(auth: auth, store: RetentionStore(), dataSource: StubDataSource())
        try await waitForServer(server)
        defer { server.stop() }
        server.start(mode: .localOnly, port: Self.port, lanAddress: nil)
        server.start(mode: .localOnly, port: Self.port, lanAddress: nil)
        try await Task.sleep(for: .milliseconds(400))
        let url = URL(string: "http://127.0.0.1:\(Self.port)/health")!
        let (_, response) = try await URLSession(configuration: .ephemeral).data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
    }

    @Test("Unauthenticated WebSocket is refused")
    func socketRefused() async throws {
        let auth = DashboardAuth(keychain: KeychainStore(service: "app.mova.tests.\(UUID())"))
        try await auth.setPassword("x-pass-12")
        let server = LocalServer(auth: auth, store: RetentionStore(), dataSource: StubDataSource())
        try await waitForServer(server)
        defer { server.stop() }
        var req = URLRequest(url: URL(string: "ws://127.0.0.1:\(Self.port)/ws/translation")!)
        req.setValue("http://127.0.0.1:\(Self.port)", forHTTPHeaderField: "Origin")
        let socket = URLSession(configuration: .ephemeral).webSocketTask(with: req)
        socket.resume()
        await #expect(throws: (any Error).self) { _ = try await socket.receive() }
    }
}

enum TestMetrics {
    static func record(_ name: String, _ value: Double) {
        print("MOVA_METRIC \(name)=\(String(format: "%.1f", value))")
    }
}
