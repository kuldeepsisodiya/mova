import Foundation
import Network

/// Live subtitles for OBS, as a Browser Source.
///
/// Serves a transparent page at http://127.0.0.1:7351/ that shows the newest translation, and
/// pushes each new one to it with Server-Sent Events, so the page updates the moment Mova
/// translates. It listens on the loopback address only: nothing else on the network can reach
/// it, and requests whose Host isn't this Mac are refused (DNS rebinding).
///
/// Page options, as query parameters: `style=bar|outline|box`, `size=` (px), `original=1` to show
/// the source text, `align=left|center`, `demo=1` for a sample line, `hold=` (seconds a line
/// stays up, 0 = until the next).
///
/// http://127.0.0.1:7351/feed is the iPhone itself, for OBS to show without any Mova window
/// open: the picture as a Motion JPEG stream, with the translations drawn over it by the page
/// as live text. Frames are only encoded while a feed page is open. Options: `translations=0`,
/// `bg=transparent|black|green`.
nonisolated final class OBSOverlayServer: @unchecked Sendable {
    static let port: UInt16 = 7351
    static var pageURL: String { "http://127.0.0.1:\(port)/" }

    private let queue = DispatchQueue(label: "app.mova.mac.obs", qos: .userInitiated)
    private var listener: NWListener?
    private var streams: [ObjectIdentifier: NWConnection] = [:]
    private var latest: (id: Int, translated: String, original: String)?
    private var counter = 0
    private var wantsToListen = false
    /// Called with a message when the page can't be served, and nil once it is.
    nonisolated(unsafe) var onProblem: (@Sendable (String?) -> Void)?
    private var viewers: [ObjectIdentifier: (connection: NWConnection, busy: Bool)] = [:]
    private var overlaysJSON = Data("{\"items\":[]}".utf8)
    private let viewerLock = NSLock()
    private var viewerCount = 0

    /// True while an OBS feed page is open, so Mova only encodes frames when someone watches.
    var wantsFrames: Bool { viewerLock.withLock { viewerCount > 0 } }

    /// One JPEG frame of the iPhone, to every open feed. A viewer still receiving the previous
    /// frame skips this one, so a slow reader never builds a backlog.
    func publishFrame(_ jpeg: Data) {
        queue.async {
            var part = Data("--movaframe\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8)
            part.append(jpeg)
            part.append(Data("\r\n".utf8))
            for (key, viewer) in self.viewers where !viewer.busy {
                self.viewers[key]?.busy = true
                viewer.connection.send(content: part, completion: .contentProcessed { [weak self] error in
                    self?.queue.async {
                        if error != nil { self?.dropViewer(key) } else { self?.viewers[key]?.busy = false }
                    }
                })
            }
        }
    }

    /// The translated blocks on screen now, as boxes in 0…1 of the picture.
    func publishOverlays(_ items: [(box: TextBox, text: String)]) {
        let list = items.map { ["x": $0.box.x, "y": $0.box.y, "w": $0.box.width, "h": $0.box.height, "t": $0.text] as [String: Any] }
        guard let json = try? JSONSerialization.data(withJSONObject: ["items": list]) else { return }
        queue.async {
            guard json != self.overlaysJSON else { return }
            self.overlaysJSON = json
            let event = self.overlayEvent()
            self.streams.values.forEach { $0.send(content: event, completion: .contentProcessed { _ in }) }
        }
    }

    /// For `Benchmark`: how many translations an OBS feed page shows now.
    var shownOverlays: Int {
        queue.sync {
            let object = try? JSONSerialization.jsonObject(with: overlaysJSON) as? [String: Any]
            return (object?["items"] as? [Any])?.count ?? 0
        }
    }

    private func overlayEvent() -> Data {
        var data = Data("event: overlays\ndata: ".utf8)
        data.append(overlaysJSON)
        data.append(Data("\n\n".utf8))
        return data
    }

    private func dropViewer(_ key: ObjectIdentifier) {
        guard viewers.removeValue(forKey: key) != nil else { return }
        viewerLock.withLock { viewerCount = viewers.count }
    }

    func start() {
        queue.async {
            self.wantsToListen = true
            self.listen()
        }
    }

    func stop() {
        queue.async {
            self.wantsToListen = false
            self.onProblem?(nil)
            self.listener?.cancel()
            self.listener = nil
            self.streams.values.forEach { $0.cancel() }
            self.streams.removeAll()
            self.viewers.values.forEach { $0.connection.cancel() }
            self.viewers.removeAll()
            self.viewerLock.withLock { self.viewerCount = 0 }
        }
    }

    /// Sends a new line to every open page.
    func publish(translated: String, original: String) {
        queue.async {
            self.counter += 1
            self.latest = (self.counter, translated, original)
            let event = self.eventData()
            for connection in self.streams.values {
                connection.send(content: event, completion: .contentProcessed { _ in })
            }
        }
    }

    func clear() {
        queue.async {
            self.counter += 1
            self.latest = (self.counter, "", "")
            let event = self.eventData()
            self.streams.values.forEach { $0.send(content: event, completion: .contentProcessed { _ in }) }
        }
    }

    // MARK: Listening

    private func listen() {
        guard wantsToListen, listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Self.port)!)
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: self?.onProblem?(nil)
                case .failed(let error): self?.listeningFailed(error)
                default: break
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            listeningFailed(error)
        }
    }

    /// Usually another app, or a second Mova, has the port. Try again until it's free.
    private func listeningFailed(_ error: Error) {
        listener?.cancel()
        listener = nil
        onProblem?("The OBS page can't use port \(Self.port): \(error.localizedDescription). Mova keeps trying.")
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.listen() }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(to: String(decoding: buffer[..<end.lowerBound], as: UTF8.self), on: connection)
            } else if done || error != nil || buffer.count > 16_384 {
                connection.cancel()
            } else {
                self.receiveRequest(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[0] == "GET" else { return send(status: "405 Method Not Allowed", on: connection) }
        let host = lines.dropFirst().first { $0.lowercased().hasPrefix("host:") }?
            .dropFirst(5).trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        let allowedHosts = ["127.0.0.1:\(Self.port)", "localhost:\(Self.port)"]
        guard allowedHosts.contains(host) else { return send(status: "403 Forbidden", on: connection) }

        let path = String(parts[1].split(separator: "?").first ?? "/")
        switch path {
        case "/", "/subtitles":
            send(status: "200 OK", type: "text/html; charset=utf-8", body: Data(OBSOverlayPage.html.utf8), on: connection)
        case "/events":
            let header = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\n"
                + "Connection: keep-alive\r\nX-Content-Type-Options: nosniff\r\n\r\n"
            var opening = Data(header.utf8)
            opening.append(Data("retry: 1000\n\n".utf8))
            if latest != nil { opening.append(eventData()) }
            opening.append(overlayEvent())
            connection.send(content: opening, completion: .contentProcessed { _ in })
            let key = ObjectIdentifier(connection)
            streams[key] = connection
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.queue.async { self?.streams[key] = nil }
                default: break
                }
            }
            // Keeps proxies and OBS from timing the stream out while the screen is quiet.
            keepAlive(key)
        case "/feed":
            send(status: "200 OK", type: "text/html; charset=utf-8", body: Data(OBSFeedPage.html.utf8), on: connection)
        case "/feed.mjpg":
            let header = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=movaframe\r\n"
                + "Cache-Control: no-store\r\nConnection: keep-alive\r\nX-Content-Type-Options: nosniff\r\n\r\n"
            connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in })
            let key = ObjectIdentifier(connection)
            viewers[key] = (connection, false)
            viewerLock.withLock { viewerCount = viewers.count }
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.queue.async { self?.dropViewer(key) }
                default: break
                }
            }
        case "/latest.json":
            send(status: "200 OK", type: "application/json", body: latestJSON(), on: connection)
        default:
            send(status: "404 Not Found", on: connection)
        }
    }

    private func keepAlive(_ key: ObjectIdentifier) {
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, let connection = self.streams[key] else { return }
            connection.send(content: Data(": keep-alive\n\n".utf8), completion: .contentProcessed { _ in })
            self.keepAlive(key)
        }
    }

    private func send(status: String, type: String = "text/plain; charset=utf-8", body: Data = Data(), on connection: NWConnection) {
        var response = Data(("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n").utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func latestJSON() -> Data {
        let object: [String: Any] = [
            "id": latest?.id ?? 0,
            "translated": latest?.translated ?? "",
            "original": latest?.original ?? "",
        ]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    private func eventData() -> Data {
        var data = Data("data: ".utf8)
        data.append(latestJSON())
        data.append(Data("\n\n".utf8))
        return data
    }
}

/// The Browser Source page. Plain HTML and CSS with no outside requests, transparent so OBS
/// composites it over the game.
nonisolated enum OBSOverlayPage {
    static let html = #"""
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Mova subtitles</title>
    <style>
      :root { --size: 46px; --ink: #fff; --shade: rgba(0,0,0,.72); }
      html, body { margin: 0; background: transparent; overflow: hidden; height: 100%; }
      body {
        display: flex; flex-direction: column; justify-content: flex-end;
        font-family: -apple-system, "SF Pro Display", "Helvetica Neue", Arial, sans-serif;
        padding: 0 4vw 5vh; box-sizing: border-box;
      }
      body.center { align-items: center; text-align: center; }
      body.left { align-items: flex-start; text-align: left; }
      #line { max-width: 92vw; transition: opacity .18s ease-out; }
      #line.empty { opacity: 0; }
      #translated { color: var(--ink); font-size: var(--size); font-weight: 700; line-height: 1.18; letter-spacing: -.01em; }
      #original { color: rgba(255,255,255,.78); font-size: calc(var(--size) * .5); font-weight: 500; line-height: 1.3; margin-top: .35em; }
      #original:empty { display: none; }
      .bar #line { background: var(--shade); padding: .32em .6em .38em; border-radius: .28em; box-decoration-break: clone; }
      .box #line { background: #000; padding: .4em .7em; }
      .outline #translated, .outline #original {
        -webkit-text-stroke: calc(var(--size) * .09) #000; paint-order: stroke fill;
        text-shadow: 0 .04em .12em rgba(0,0,0,.6);
      }
      @media (prefers-reduced-motion: reduce) { #line { transition: none; } }
    </style>
    </head>
    <body class="bar center">
    <div id="line" class="empty"><div id="translated"></div><div id="original"></div></div>
    <script>
      const params = new URLSearchParams(location.search);
      const style = ["bar", "outline", "box"].includes(params.get("style")) ? params.get("style") : "bar";
      const align = params.get("align") === "left" ? "left" : "center";
      const size = Math.min(160, Math.max(14, parseInt(params.get("size") || "46", 10) || 46));
      const showOriginal = params.get("original") === "1";
      const hold = Math.max(0, parseFloat(params.get("hold") || "0") || 0);
      document.body.className = style + " " + align;
      document.documentElement.style.setProperty("--size", size + "px");
      const line = document.getElementById("line");
      const translated = document.getElementById("translated");
      const original = document.getElementById("original");
      let timer = null;
      function show(item) {
        translated.textContent = item.translated || "";
        original.textContent = showOriginal ? (item.original || "") : "";
        line.classList.toggle("empty", !item.translated);
        clearTimeout(timer);
        if (hold > 0 && item.translated) timer = setTimeout(() => line.classList.add("empty"), hold * 1000);
      }
      const events = new EventSource("/events");
      events.onmessage = (message) => { try { show(JSON.parse(message.data)); } catch (e) {} };
      // ?demo=1 shows a sample line, to place and size the source in OBS before translating.
      if (params.get("demo") === "1") show({ translated: "This is how your subtitles will look", original: "字幕會這樣顯示" });
    </script>
    </body>
    </html>
    """#
}

/// The OBS feed page: the iPhone picture, with translations laid over the text they replace.
nonisolated enum OBSFeedPage {
    static let html = #"""
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Mova feed</title>
    <style>
      html, body { margin: 0; height: 100%; overflow: hidden; background: transparent; }
      body { display: flex; align-items: center; justify-content: center;
             font-family: -apple-system, "SF Pro Text", "Helvetica Neue", Arial, sans-serif; }
      body.black { background: #000; }
      body.green { background: #00ff00; }
      #screen { position: relative; line-height: 0; }
      #picture { display: block; max-width: 100vw; max-height: 100vh; }
      #chips { position: absolute; inset: 0; line-height: 1.15; }
      .chip { position: absolute; box-sizing: border-box; overflow: hidden; background: rgba(255,255,255,.95);
              color: #000; font-weight: 600; border-radius: 4px; padding: 0 .25em;
              display: flex; align-items: center; box-shadow: 0 1px 3px rgba(0,0,0,.3); }
      #waiting { position: fixed; inset: 0; display: flex; align-items: center; justify-content: center;
                 color: rgba(255,255,255,.7); font-size: 3vh; line-height: 1.3; text-align: center; }
      #waiting[hidden] { display: none; }
    </style>
    </head>
    <body>
    <div id="screen"><img id="picture" alt=""><div id="chips"></div></div>
    <div id="waiting">Start translating in Mova</div>
    <script>
      const params = new URLSearchParams(location.search);
      const bg = ["black", "green"].includes(params.get("bg")) ? params.get("bg") : "";
      const showTranslations = params.get("translations") !== "0";
      document.body.className = bg;
      const picture = document.getElementById("picture");
      const chips = document.getElementById("chips");
      const waiting = document.getElementById("waiting");
      let items = [];
      function connectPicture() { picture.src = "/feed.mjpg?t=" + Date.now(); }
      picture.onload = () => { waiting.hidden = true; layout(); };
      picture.onerror = () => { waiting.hidden = false; setTimeout(connectPicture, 1000); };
      function layout() {
        chips.textContent = "";
        if (!showTranslations) return;
        const height = picture.clientHeight;
        for (const item of items) {
          const chip = document.createElement("div");
          chip.className = "chip";
          chip.style.left = (item.x * 100) + "%";
          chip.style.top = (item.y * 100) + "%";
          chip.style.width = (item.w * 100) + "%";
          chip.style.minHeight = (item.h * 100) + "%";
          chip.style.fontSize = Math.max(9, item.h * height * 0.72) + "px";
          chip.textContent = item.t;
          chips.appendChild(chip);
          // Shrink until it fits its box.
          let size = parseFloat(chip.style.fontSize);
          while (chip.scrollWidth > chip.clientWidth + 1 && size > 8) { size -= 1; chip.style.fontSize = size + "px"; }
        }
      }
      window.addEventListener("resize", layout);
      const events = new EventSource("/events");
      events.addEventListener("overlays", (message) => {
        try { items = JSON.parse(message.data).items || []; layout(); } catch (e) {}
      });
      connectPicture();
    </script>
    </body>
    </html>
    """#
}
