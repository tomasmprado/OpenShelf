import Foundation
import Network

// A Model Context Protocol server, so AI assistants (Claude, Hermes, Cursor…)
// can read your shelves and update Goodreads through the app — the same
// signed-in session and the same code the window uses.
//
// Transport: MCP "Streamable HTTP" on 127.0.0.1 only, answering every POST
// with a plain JSON response (no server-sent events, which the spec allows).
// Every request needs `Authorization: Bearer <token>`; the token is in
// ~/Library/Application Support/GoodreadsGUI/mcp-token (readable only by you)
// and shown in Settings → Assistants. Off until you turn it on.

@MainActor
final class MCPServer: ObservableObject {
    static let shared = MCPServer()
    nonisolated static let port: UInt16 = 48151

    @Published private(set) var isRunning = false
    @Published private(set) var lastError: String?

    private var listener: NWListener?
    private init() { }

    nonisolated static var endpoint: String { "http://127.0.0.1:\(port)/mcp" }

    /// The bearer token lives in a file only you can read (0600), not the
    /// Keychain: assistants' config scripts need to read it without a
    /// Keychain prompt, the same way Jupyter and Docker handle local tokens.
    nonisolated static let tokenFile: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("GoodreadsGUI/mcp-token")

    /// The bearer token clients must send. Made on first use.
    nonisolated static var token: String {
        if let existing = try? String(contentsOf: tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), existing.count >= 32 {
            return existing
        }
        let fresh = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let manager = FileManager.default
        try? manager.createDirectory(at: tokenFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        manager.createFile(atPath: tokenFile.path, contents: Data(fresh.utf8),
                           attributes: [.posixPermissions: 0o600])
        return fresh
    }

    /// A new token; clients using the old one stop working.
    func resetToken() {
        try? FileManager.default.removeItem(at: Self.tokenFile)
        _ = Self.token
        objectWillChange.send()
    }

    /// Follows the Settings switch.
    func apply() {
        Preferences.shared.mcpServer ? start() : stop()
    }

    func start() {
        guard listener == nil else { return }
        do {
            let listener = try Self.makeListener { [weak self] running, error in
                Task { @MainActor in
                    self?.isRunning = running
                    self?.lastError = error
                }
            }
            self.listener = listener
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            isRunning = false
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    /// Built outside the main actor: Network calls these handlers on its own
    /// queue, and a closure that inherited main-actor isolation would trap.
    private nonisolated static func makeListener(
        onState: @escaping @Sendable (Bool, String?) -> Void
    ) throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { connection in
            MCPConnection(connection).start()
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: onState(true, nil)
            case .failed(let error): onState(false, error.localizedDescription)
            case .cancelled: onState(false, nil)
            default: break
            }
        }
        listener.start(queue: DispatchQueue(label: "openshelf.mcp.listener"))
        return listener
    }
}

// MARK: - HTTP

/// One client connection: parses HTTP/1.1 requests (keep-alive), checks the
/// token and origin, and hands JSON-RPC bodies to `MCPTools`.
private final class MCPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "openshelf.mcp.connection")
    private var buffer = Data()
    private static let maxBody = 4 * 1024 * 1024

    init(_ connection: NWConnection) { self.connection = connection }

    func start() {
        // The listener is loopback-only already; refuse anything else anyway.
        guard Self.isLocal(connection.endpoint) else { connection.cancel(); return }
        connection.start(queue: queue)
        receive()
    }

    private static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address): return address.isLoopback || address.asIPv4?.isLoopback == true
        case .name(let name, _): return name == "localhost"
        @unknown default: return false
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [self] data, _, done, error in
            if let data { buffer.append(data) }
            if let request = HTTPRequest.take(from: &buffer) {
                handle(request)
                return
            }
            if done || error != nil || buffer.count > Self.maxBody {
                connection.cancel()
                return
            }
            receive()
        }
    }

    private func handle(_ request: HTTPRequest) {
        // A web page can't reach us with the user's token, but it can try:
        // refuse anything a browser sends from a non-local origin.
        if let origin = request.headers["origin"],
           !(origin.hasPrefix("http://127.0.0.1") || origin.hasPrefix("http://localhost")) {
            return send(403, json: #"{"error":"origin not allowed"}"#)
        }
        guard request.path.split(separator: "?").first == "/mcp" else {
            return send(404, json: #"{"error":"not found, use /mcp"}"#)
        }
        let auth = request.headers["authorization"] ?? ""
        guard auth == "Bearer \(MCPServer.token)" else {
            return send(401, json: #"{"error":"missing or wrong bearer token"}"#,
                        extra: ["WWW-Authenticate": "Bearer"])
        }
        switch request.method {
        case "POST":
            let body = request.body
            Task {
                let reply = await MCPTools.handle(body)
                self.queue.async {
                    if let reply { self.send(200, body: reply) } else { self.send(202, body: Data()) }
                }
            }
        case "GET":
            // No server-initiated stream: every answer comes back on the POST.
            send(405, json: #"{"error":"no event stream; POST JSON-RPC to /mcp"}"#, extra: ["Allow": "POST"])
        case "DELETE":
            send(200, body: Data())
        default:
            send(405, json: #"{"error":"method not allowed"}"#, extra: ["Allow": "POST"])
        }
    }

    private func send(_ status: Int, json: String, extra: [String: String] = [:]) {
        send(status, body: Data(json.utf8), extra: extra)
    }

    private func send(_ status: Int, body: Data, extra: [String: String] = [:]) {
        let reason = [200: "OK", 202: "Accepted", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed"][status] ?? "OK"
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        if !body.isEmpty { head += "Content-Type: application/json\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        for (key, value) in extra { head += "\(key): \(value)\r\n" }
        head += "\r\n"
        var packet = Data(head.utf8)
        packet.append(body)
        connection.send(content: packet, completion: .contentProcessed { [self] error in
            if error != nil { connection.cancel() } else { receive() }
        })
    }
}

struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]   // lower-cased names
    let body: Data

    /// A complete request from the front of `buffer`, removing it — or nil
    /// while more bytes are still to come.
    static func take(from buffer: inout Data) -> HTTPRequest? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return nil }
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        let body = Data(buffer[bodyStart..<bodyEnd])
        buffer = Data(buffer[bodyEnd...])
        return HTTPRequest(method: String(start[0]), path: String(start[1]), headers: headers, body: body)
    }
}
