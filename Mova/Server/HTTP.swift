import Foundation
import CryptoKit

nonisolated struct HTTPRequest: Sendable {
    var method: String
    var path: String
    var query: [String: String]
    /// Header names are lower-cased.
    var headers: [String: String]
    var body: Data

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    var cookies: [String: String] {
        guard let raw = header("cookie") else { return [:] }
        var result: [String: String] = [:]
        for part in raw.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 { result[pair[0]] = pair[1] }
        }
        return result
    }

    var isWebSocketUpgrade: Bool {
        header("upgrade")?.lowercased() == "websocket" &&
        (header("connection")?.lowercased().contains("upgrade") ?? false)
    }
}

nonisolated enum HTTPParseError: Error, Equatable {
    case malformed
    case tooLarge
}

nonisolated enum HTTPParser {
    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 16 * 1024

    /// Parses one request from the front of `buffer`.
    /// Returns nil when more bytes are needed.
    static func parse(_ buffer: Data) throws -> (HTTPRequest, consumed: Int)? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: separator) else {
            if buffer.count > maxHeaderBytes { throw HTTPParseError.tooLarge }
            return nil
        }
        let headerData = buffer[buffer.startIndex..<headerEnd.lowerBound]
        guard headerData.count <= maxHeaderBytes,
              let headerText = String(data: headerData, encoding: .utf8) else { throw HTTPParseError.malformed }

        var lines = headerText.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { throw HTTPParseError.malformed }
        let method = String(requestLine[0])
        guard ["GET", "POST", "HEAD", "OPTIONS", "DELETE"].contains(method) else { throw HTTPParseError.malformed }

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { throw HTTPParseError.malformed }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains(" ") else { throw HTTPParseError.malformed }
            headers[name] = value
        }

        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { throw HTTPParseError.malformed }
        guard length <= maxBodyBytes else { throw HTTPParseError.tooLarge }
        let bodyStart = headerEnd.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return nil }
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        let body = Data(buffer[bodyStart..<bodyEnd])

        let target = String(requestLine[1])
        guard target.hasPrefix("/") else { throw HTTPParseError.malformed }
        let components = URLComponents(string: "http://localhost" + target)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let path = components?.path ?? "/"

        let request = HTTPRequest(method: method, path: path.isEmpty ? "/" : path, query: query, headers: headers, body: body)
        return (request, buffer.distance(from: buffer.startIndex, to: bodyEnd))
    }
}

nonisolated struct HTTPResponse: Sendable {
    var status: Int
    var headers: [(String, String)] = []
    var body: Data = Data()

    static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
        let data = (try? JSONEncoder.mova.encode(value)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: [("Content-Type", "application/json; charset=utf-8")], body: data)
    }

    static func text(_ text: String, status: Int, contentType: String = "text/plain; charset=utf-8") -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", contentType)], body: Data(text.utf8))
    }

    static func error(_ status: Int, _ message: String) -> HTTPResponse {
        .json(["error": message], status: status)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 101: "Switching Protocols"
        case 200: "OK"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Payload Too Large"
        case 429: "Too Many Requests"
        default: "Error"
        }
    }

    /// Serializes the response with Mova's security headers applied to every reply.
    func serialized(includeBody: Bool = true) -> Data {
        var lines = ["HTTP/1.1 \(status) \(Self.reason(status))"]
        var all = headers
        all.append(("Content-Length", "\(body.count)"))
        all.append(("Cache-Control", "no-store, max-age=0"))
        all.append(("Pragma", "no-cache"))
        all.append(("X-Content-Type-Options", "nosniff"))
        all.append(("X-Frame-Options", "DENY"))
        all.append(("Referrer-Policy", "no-referrer"))
        all.append(("Cross-Origin-Opener-Policy", "same-origin"))
        all.append(("Cross-Origin-Resource-Policy", "same-origin"))
        all.append(("Content-Security-Policy",
                    "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"))
        all.append(("Connection", "close"))
        for (name, value) in all { lines.append("\(name): \(value)") }
        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        if includeBody { data.append(body) }
        return data
    }
}

// MARK: - WebSocket (RFC 6455)

nonisolated enum WebSocket {
    static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    static func acceptKey(for key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + guid).utf8))
        return Data(digest).base64EncodedString()
    }

    static func handshakeResponse(for key: String) -> Data {
        let text = "HTTP/1.1 101 Switching Protocols\r\n" +
            "Upgrade: websocket\r\nConnection: Upgrade\r\n" +
            "Sec-WebSocket-Accept: \(acceptKey(for: key))\r\n" +
            "Cache-Control: no-store\r\n\r\n"
        return Data(text.utf8)
    }

    nonisolated enum Opcode: UInt8, Sendable {
        case continuation = 0x0, text = 0x1, binary = 0x2, close = 0x8, ping = 0x9, pong = 0xA
    }

    nonisolated struct Frame: Sendable, Equatable {
        var fin: Bool
        var opcode: Opcode
        var payload: Data
    }

    static let maxIncomingPayload = 64 * 1024

    /// Server-to-client frames are never masked.
    static func encode(_ opcode: Opcode, _ payload: Data) -> Data {
        var data = Data([0x80 | opcode.rawValue])
        let count = payload.count
        if count < 126 {
            data.append(UInt8(count))
        } else if count <= 0xFFFF {
            data.append(126)
            data.append(UInt8((count >> 8) & 0xFF)); data.append(UInt8(count & 0xFF))
        } else {
            data.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { data.append(UInt8((UInt64(count) >> UInt64(shift)) & 0xFF)) }
        }
        data.append(payload)
        return data
    }

    static func text(_ string: String) -> Data { encode(.text, Data(string.utf8)) }

    nonisolated enum DecodeError: Error, Equatable { case unmasked, tooLarge, badOpcode }

    /// Decodes one client frame from the front of `buffer`. Clients must mask (RFC 6455 §5.1).
    static func decode(_ buffer: Data) throws -> (Frame, consumed: Int)? {
        let bytes = [UInt8](buffer)
        guard bytes.count >= 2 else { return nil }
        let fin = bytes[0] & 0x80 != 0
        guard let opcode = Opcode(rawValue: bytes[0] & 0x0F) else { throw DecodeError.badOpcode }
        let masked = bytes[1] & 0x80 != 0
        guard masked else { throw DecodeError.unmasked }
        var length = Int(bytes[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard bytes.count >= 4 else { return nil }
            length = Int(bytes[2]) << 8 | Int(bytes[3]); offset = 4
        } else if length == 127 {
            guard bytes.count >= 10 else { return nil }
            var value: UInt64 = 0
            for i in 2..<10 { value = value << 8 | UInt64(bytes[i]) }
            guard value <= UInt64(maxIncomingPayload) else { throw DecodeError.tooLarge }
            length = Int(value); offset = 10
        }
        guard length <= maxIncomingPayload else { throw DecodeError.tooLarge }
        guard bytes.count >= offset + 4 + length else { return nil }
        let mask = Array(bytes[offset..<offset + 4])
        offset += 4
        var payload = [UInt8](repeating: 0, count: length)
        for i in 0..<length { payload[i] = bytes[offset + i] ^ mask[i % 4] }
        return (Frame(fin: fin, opcode: opcode, payload: Data(payload)), offset + length)
    }
}
