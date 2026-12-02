import Foundation
import Network

/// Snapshot of app state the dashboard is allowed to read.
nonisolated struct DashboardStatus: Codable, Sendable {
    var active: Bool
    var paused: Bool
    var mode: String
    var sourceLanguage: String
    var targetLanguage: String
    var startedAt: Date?
    var retention: String
    var retentionSeconds: Double?
    var encrypted: Bool
    var networkMode: String
    /// True when the content is canned demo data (DEBUG builds only). The dashboard labels it.
    var demo: Bool = false
}

nonisolated struct DashboardLanguage: Codable, Sendable {
    var code: String
    var name: String
}

/// What the server needs from the rest of the app.
protocol DashboardDataSource: Sendable {
    func status() async -> DashboardStatus
    func languages() async -> [DashboardLanguage]
}

nonisolated enum ServerMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case localOnly, localNetwork
    var id: String { rawValue }
    var title: String { self == .localOnly ? "This iPhone only" : "Devices on this Wi-Fi" }
}

nonisolated enum ServerState: Sendable, Equatable {
    case stopped
    case starting
    case running(port: UInt16)
    case failed(String)
}

/// Messages pushed to authenticated dashboards.
nonisolated struct ServerMessage: Encodable, Sendable {
    var type: String
    var event: TranslationEvent?
    var events: [TranslationEvent]?
    var ids: [UUID]?
    var status: DashboardStatus?
    var sentAt: Date = .now
}

/// Embedded HTTP + WebSocket server on Network.framework.
///
/// Security model:
/// - Binds to 127.0.0.1 unless LAN mode is explicitly enabled.
/// - Every content endpoint and the WebSocket require a session cookie
///   (HttpOnly, SameSite=Strict). Credentials never appear in URLs.
/// - Host and Origin are validated to block DNS-rebinding and cross-site requests.
/// - LAN traffic is plain HTTP and is labelled "not encrypted" everywhere it shows.
nonisolated final class LocalServer: @unchecked Sendable {
    static let defaultPort: UInt16 = 8765
    static let cookieName = "mova_session"

    let auth: DashboardAuth
    let store: RetentionStore
    let dataSource: DashboardDataSource
    private let queue = DispatchQueue(label: "app.mova.server")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: ServerConnection] = [:]
    private var historyTask: Task<Void, Never>?
    private(set) var mode: ServerMode = .localOnly
    private(set) var port: UInt16 = defaultPort
    private var stateHandler: (@Sendable (ServerState) -> Void)?
    /// LAN address the server answers on, used for Host validation.
    private var lanHost: String?

    init(auth: DashboardAuth, store: RetentionStore, dataSource: DashboardDataSource) {
        self.auth = auth
        self.store = store
        self.dataSource = dataSource
    }

    func onStateChange(_ handler: @escaping @Sendable (ServerState) -> Void) {
        queue.async { self.stateHandler = handler }
    }

    // MARK: Lifecycle

    func start(mode: ServerMode, port: UInt16 = defaultPort, lanAddress: String?) {
        queue.async { self.startOnQueue(mode: mode, port: port, lanAddress: lanAddress) }
    }

    private func startOnQueue(mode: ServerMode, port: UInt16, lanAddress: String?) {
        // Already listening with the same configuration: nothing to do.
        if let listener, listener.state != .cancelled, self.mode == mode, self.port == port, self.lanHost == lanAddress {
            if case .failed = listener.state {} else { return }
        }
        // Rebinding the same port before the old socket is released fails with
        // EADDRINUSE, so wait for the previous listener to finish cancelling.
        if let old = listener {
            stopOnQueue(notify: false)
            old.stateUpdateHandler = { [weak self] state in
                switch state {
                case .cancelled, .failed: self?.bind(mode: mode, port: port, lanAddress: lanAddress)
                default: break
                }
            }
            if old.state == .cancelled { bind(mode: mode, port: port, lanAddress: lanAddress) }
            return
        }
        stopOnQueue(notify: false)
        bind(mode: mode, port: port, lanAddress: lanAddress)
    }

    private func bind(mode: ServerMode, port: UInt16, lanAddress: String?) {
        guard listener == nil else { return }
        self.mode = mode
        self.port = port
        self.lanHost = lanAddress
        stateHandler?(.starting)
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            if mode == .localOnly {
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
                parameters.requiredInterfaceType = .loopback
            } else {
                // Never reachable over cellular. Wi-Fi and wired only.
                parameters.prohibitedInterfaceTypes = [.cellular]
            }
            let listener = mode == .localOnly
                ? try NWListener(using: parameters)
                : try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready: self.stateHandler?(.running(port: listener.port?.rawValue ?? port))
                case .failed(let error): self.stateHandler?(.failed(error.localizedDescription))
                case .cancelled: self.stateHandler?(.stopped)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: queue)
            self.listener = listener
            startHistoryForwarding()
        } catch {
            stateHandler?(.failed(error.localizedDescription))
        }
    }

    func stop() {
        queue.async { self.stopOnQueue(notify: true) }
    }

    private func stopOnQueue(notify: Bool) {
        historyTask?.cancel()
        historyTask = nil
        for client in clients.values { client.close() }
        clients.removeAll()
        listener?.cancel()
        listener = nil
        if notify { stateHandler?(.stopped) }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        let client = ServerConnection(connection: connection, queue: queue, server: self)
        let key = ObjectIdentifier(client)
        clients[key] = client
        // onClose always runs on `queue`, so the dictionary can be touched directly.
        client.onClose = { [weak self] in self?.clients[key] = nil }
        client.start()
    }

    var connectedSocketCount: Int { queue.sync { clients.values.filter(\.isWebSocket).count } }

    /// Closes sockets that belong to revoked sessions.
    func disconnect(sessionIDs: Set<UUID>? = nil) {
        queue.async {
            for client in self.clients.values where client.isWebSocket {
                if let ids = sessionIDs, let sid = client.sessionID, !ids.contains(sid) { continue }
                client.sendJSON(ServerMessage(type: "logout"))
                client.close()
            }
        }
    }

    func broadcast(_ message: ServerMessage) {
        queue.async {
            for client in self.clients.values where client.isWebSocket { client.sendJSON(message) }
        }
    }

    private func startHistoryForwarding() {
        let store = self.store
        historyTask = Task { [weak self] in
            for await change in await store.changes() {
                let message: ServerMessage
                switch change {
                case .added(let event): message = ServerMessage(type: "event", event: event)
                case .updated(let event): message = ServerMessage(type: "update", event: event)
                case .expired(let ids): message = ServerMessage(type: "expired", ids: ids)
                case .cleared: message = ServerMessage(type: "cleared")
                }
                self?.broadcast(message)
            }
        }
    }

    // MARK: Request validation

    /// Accepts only Host values that point at this server. Blocks DNS rebinding.
    func isAllowedHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        var allowed = ["127.0.0.1:\(port)", "localhost:\(port)", "[::1]:\(port)"]
        if mode == .localNetwork, let lanHost { allowed.append("\(lanHost):\(port)") }
        return allowed.contains(host)
    }

    /// For state-changing requests and WebSocket upgrades the Origin must match the Host.
    func isSameOrigin(_ request: HTTPRequest) -> Bool {
        guard let origin = request.header("origin"), let host = request.header("host") else { return false }
        return origin.lowercased() == "http://\(host.lowercased())"
    }

    // MARK: Routing

    func handle(_ request: HTTPRequest, from address: String) async -> HTTPResponse {
        guard isAllowedHost(request.header("host")) else { return .error(403, "Host not allowed") }
        let token = request.cookies[Self.cookieName]

        switch (request.method, request.path) {
        case ("GET", "/"), ("HEAD", "/"):
            // The page itself contains no translation content; it shows the lock screen until authenticated.
            return asset("dashboard", "html", "text/html; charset=utf-8")
        case ("GET", "/dashboard.css"): return asset("dashboard", "css", "text/css; charset=utf-8")
        case ("GET", "/dashboard.js"): return asset("dashboard", "js", "text/javascript; charset=utf-8")
        case ("GET", "/health"):
            return .json(["ok": "true"])
        case ("POST", "/api/login"):
            return await login(request, address: address)
        case ("POST", "/api/logout"):
            guard isSameOrigin(request) else { return .error(403, "Cross-origin request blocked") }
            await auth.logout(token: token)
            var response = HTTPResponse.json(["ok": "true"])
            response.headers.append(("Set-Cookie", "\(Self.cookieName)=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict"))
            return response
        default:
            break
        }

        guard request.method == "GET" else { return .error(405, "Method not allowed") }
        guard await auth.validate(token: token) != nil else { return .error(401, "Locked") }

        switch request.path {
        case "/api/status": return .json(await dataSource.status())
        case "/api/languages": return .json(await dataSource.languages())
        case "/api/session":
            let status = await dataSource.status()
            return .json(["active": status.active ? "true" : "false", "startedAt": status.startedAt.map { ISO8601DateFormatter().string(from: $0) } ?? ""])
        case "/api/history":
            return .json(await store.validEvents())
        default:
            return .error(404, "Not found")
        }
    }

    private func login(_ request: HTTPRequest, address: String) async -> HTTPResponse {
        guard isSameOrigin(request) else { return .error(403, "Cross-origin request blocked") }
        guard request.header("content-type")?.hasPrefix("application/json") == true,
              let body = try? JSONDecoder().decode(LoginBody.self, from: request.body),
              body.password.count <= 256 else { return .error(400, "Invalid request") }
        let result = await auth.login(password: body.password, address: address,
                                      userAgent: request.header("user-agent") ?? "", trusted: body.trusted ?? false)
        switch result {
        case .success(let token, let session):
            var response = HTTPResponse.json(["ok": "true"])
            let maxAge = Int(session.expires.timeIntervalSince(session.created))
            response.headers.append(("Set-Cookie", "\(Self.cookieName)=\(token); Path=/; Max-Age=\(maxAge); HttpOnly; SameSite=Strict"))
            return response
        case .wrongPassword(let remaining):
            return .json(["error": "Wrong password", "remaining": "\(remaining)"], status: 401)
        case .lockedOut(let retry):
            return .json(["error": "Too many attempts", "retryAfter": "\(Int(retry.rounded(.up)))"], status: 429)
        }
    }

    private struct LoginBody: Decodable { var password: String; var trusted: Bool? }

    private func asset(_ name: String, _ ext: String, _ type: String) -> HTTPResponse {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext),
              let data = try? Data(contentsOf: url) else { return .error(404, "Missing asset") }
        return HTTPResponse(status: 200, headers: [("Content-Type", type)], body: data)
    }

    /// Validates a WebSocket upgrade. Returns the session id when it may proceed.
    func authorizeUpgrade(_ request: HTTPRequest) async -> UUID? {
        guard request.path == "/ws/translation", isAllowedHost(request.header("host")),
              isSameOrigin(request), request.header("sec-websocket-version") == "13",
              request.header("sec-websocket-key") != nil else { return nil }
        return await auth.validate(token: request.cookies[Self.cookieName])?.id
    }

    /// First message to a new socket: only events that are still inside the retention window.
    func snapshot() async -> ServerMessage {
        ServerMessage(type: "snapshot", events: await store.validEvents(), status: await dataSource.status())
    }
}

/// One TCP connection. Handles a single HTTP request, or is upgraded to a WebSocket.
nonisolated final class ServerConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private weak var server: LocalServer?
    private var buffer = Data()
    private(set) var isWebSocket = false
    private(set) var sessionID: UUID?
    private var closed = false
    var onClose: (() -> Void)?

    init(connection: NWConnection, queue: DispatchQueue, server: LocalServer) {
        self.connection = connection
        self.queue = queue
        self.server = server
    }

    private var remoteAddress: String {
        if case .hostPort(let host, _) = connection.endpoint { return "\(host)" }
        return "unknown"
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
        // Idle HTTP connections are dropped after 10 seconds.
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, !self.isWebSocket, !self.closed else { return }
            self.close()
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.process()
            }
            if isComplete || error != nil { self.close(); return }
            if !self.closed { self.receive() }
        }
    }

    private func process() {
        if isWebSocket { processFrames(); return }
        do {
            guard let (request, consumed) = try HTTPParser.parse(buffer) else { return }
            buffer.removeFirst(consumed)
            route(request)
        } catch HTTPParseError.tooLarge {
            send(HTTPResponse.error(413, "Too large").serialized()) { self.close() }
        } catch {
            send(HTTPResponse.error(400, "Bad request").serialized()) { self.close() }
        }
    }

    private func route(_ request: HTTPRequest) {
        guard let server else { close(); return }
        let address = remoteAddress
        Task {
            if request.isWebSocketUpgrade {
                guard let sessionID = await server.authorizeUpgrade(request),
                      let key = request.header("sec-websocket-key") else {
                    self.queue.async { self.send(HTTPResponse.error(401, "Locked").serialized()) { self.close() } }
                    return
                }
                let snapshot = await server.snapshot()
                self.queue.async {
                    self.isWebSocket = true
                    self.sessionID = sessionID
                    self.send(WebSocket.handshakeResponse(for: key))
                    self.sendJSON(snapshot)
                    self.processFrames()
                }
            } else {
                let response = await server.handle(request, from: address)
                self.queue.async {
                    self.send(response.serialized(includeBody: request.method != "HEAD")) { self.close() }
                }
            }
        }
    }

    private func processFrames() {
        while !closed {
            do {
                guard let (frame, consumed) = try WebSocket.decode(buffer) else { return }
                buffer.removeFirst(consumed)
                switch frame.opcode {
                case .ping: send(WebSocket.encode(.pong, frame.payload))
                case .close: send(WebSocket.encode(.close, Data())) { self.close() }
                default: break // The dashboard is read-only; client messages are ignored.
                }
            } catch {
                close()
                return
            }
        }
    }

    func sendJSON(_ message: ServerMessage) {
        guard isWebSocket, !closed, let data = try? JSONEncoder.mova.encode(message),
              let text = String(data: data, encoding: .utf8) else { return }
        send(WebSocket.text(text))
    }

    private func send(_ data: Data, then: (@Sendable () -> Void)? = nil) {
        guard !closed else { return }
        connection.send(content: data, completion: .contentProcessed { _ in then?() })
    }

    func close() {
        guard !closed else { return }
        closed = true
        buffer.removeAll()
        connection.cancel()
        onClose?()
    }
}
