import Foundation
import Network

public enum PhaseInfo {
    public static let version = "1.0.0"
    public static let defaultPort: UInt16 = 7341
    public static var port: UInt16 {
        if let s = ProcessInfo.processInfo.environment["PHASE_MCP_PORT"], let p = UInt16(s) { return p }
        let stored = UserDefaults.standard.integer(forKey: "mcpPort")
        return stored > 0 && stored < 65536 ? UInt16(stored) : defaultPort
    }
}

/// JSON-RPC 2.0 / MCP message handling, independent of transport.
@MainActor
public final class MCPDispatcher {
    public static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public let studio: Studio
    public let tools: MCPTools
    public private(set) var clientName: String?

    public init(studio: Studio) {
        self.studio = studio
        self.tools = MCPTools(studio: studio)
    }

    /// Handles one HTTP body (a message or batch). Returns nil when no response is due.
    public func handle(_ data: Data) async -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return encode(errorResponse(id: NSNull(), code: -32700, message: "Parse error"))
        }
        if let batch = json as? [Any] {
            var out: [Any] = []
            for item in batch {
                if let r = await handleMessage(item) { out.append(r) }
            }
            return out.isEmpty ? nil : encode(out)
        }
        guard let r = await handleMessage(json) else { return nil }
        return encode(r)
    }

    private func encode(_ obj: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])) ?? Data()
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func handleMessage(_ msg: Any) async -> [String: Any]? {
        guard let m = msg as? [String: Any], let method = m["method"] as? String else {
            if let m = msg as? [String: Any], m["result"] != nil || m["error"] != nil { return nil } // client response
            return errorResponse(id: NSNull(), code: -32600, message: "Invalid Request")
        }
        guard let id = m["id"] else { return nil } // notification
        let params = m["params"] as? [String: Any] ?? [:]
        func ok(_ result: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? MCPDispatcher.supportedVersions[0]
            let version = MCPDispatcher.supportedVersions.contains(requested) ? requested : MCPDispatcher.supportedVersions[0]
            if let info = params["clientInfo"] as? [String: Any] { clientName = info["name"] as? String }
            studio.log("initialize", "Client connected: \(clientName ?? "unknown")")
            return ok([
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "phase", "title": "Phase Synth Studio", "version": PhaseInfo.version],
                "instructions": MCPTools.instructions,
            ])
        case "ping":
            return ok([String: Any]())
        case "tools/list":
            return ok(["tools": tools.definitions])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return errorResponse(id: id, code: -32602, message: "Missing tool name")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            return ok(await tools.call(name, args))
        case "resources/list":
            return ok(["resources": [Any]()])
        case "resources/templates/list":
            return ok(["resourceTemplates": [Any]()])
        case "prompts/list":
            return ok(["prompts": [Any]()])
        default:
            return errorResponse(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }
}

// MARK: - HTTP transport

/// Minimal HTTP/1.1 server bound to the loopback interface implementing MCP Streamable HTTP
/// (POST JSON-RPC, JSON responses; no server-initiated SSE stream).
public final class MCPHTTPServer {
    public enum State: Equatable { case starting, listening(UInt16), failed(String) }

    public let port: UInt16
    private let dispatcher: MCPDispatcher
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "phase.mcp.http")
    public var onState: (@MainActor (State) -> Void)?

    public init(port: UInt16, dispatcher: MCPDispatcher) {
        self.port = port
        self.dispatcher = dispatcher
    }

    public func start() {
        do {
            let params = NWParameters.tcp
            params.requiredInterfaceType = .loopback
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                let s: State?
                switch state {
                case .ready: s = .listening(self.port)
                case .failed(let e): s = .failed(e.localizedDescription)
                default: s = nil
                }
                if let s { Task { @MainActor in self.onState?(s) } }
            }
            l.newConnectionHandler = { [weak self] conn in
                guard let self else { return }
                HTTPConnection(conn, queue: self.queue, handler: self.route).start()
            }
            l.start(queue: queue)
            listener = l
        } catch {
            let msg = error.localizedDescription
            Task { @MainActor in self.onState?(.failed(msg)) }
        }
    }

    public func stop() { listener?.cancel() }

    private func route(_ req: HTTPRequest, _ respond: @escaping (HTTPResponse) -> Void) {
        if let origin = req.headers["origin"], !origin.isEmpty, origin != "null" {
            let host = URL(string: origin)?.host ?? ""
            if !["localhost", "127.0.0.1", "::1"].contains(host) {
                respond(HTTPResponse(status: 403, body: Data("Forbidden origin".utf8)))
                return
            }
        }
        let path = req.path.split(separator: "?").first.map(String.init) ?? req.path
        switch (req.method, path) {
        case ("POST", "/mcp"), ("POST", "/"):
            let body = req.body
            let dispatcher = self.dispatcher
            Task { @MainActor in
                let out = await dispatcher.handle(body)
                if let out {
                    respond(HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: out))
                } else {
                    respond(HTTPResponse(status: 202, body: Data()))
                }
            }
        case ("GET", "/mcp"), ("DELETE", "/mcp"):
            respond(HTTPResponse(status: 405, headers: ["Allow": "POST"], body: Data()))
        case ("GET", "/"), ("GET", "/health"):
            respond(HTTPResponse(status: 200, headers: ["Content-Type": "text/plain"],
                                 body: Data("Phase MCP server \(PhaseInfo.version). POST JSON-RPC to /mcp\n".utf8)))
        default:
            respond(HTTPResponse(status: 404, body: Data("Not found".utf8)))
        }
    }
}

struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data
}

struct HTTPResponse {
    var status: Int
    var headers: [String: String] = [:]
    var body: Data
}

private final class HTTPConnection {
    private let conn: NWConnection
    private let queue: DispatchQueue
    private let handler: (HTTPRequest, @escaping (HTTPResponse) -> Void) -> Void
    private var buffer = Data()
    private var busy = false
    private var closed = false
    private var keepAlive = true

    init(_ conn: NWConnection, queue: DispatchQueue, handler: @escaping (HTTPRequest, @escaping (HTTPResponse) -> Void) -> Void) {
        self.conn = conn
        self.queue = queue
        self.handler = handler
    }

    func start() {
        conn.stateUpdateHandler = { [self] state in
            if case .failed = state { close() }
            if case .cancelled = state { closed = true }
        }
        conn.start(queue: queue)
        receive()
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, isComplete, error in
            if let data, !data.isEmpty {
                buffer.append(data)
                processBuffer()
            }
            if isComplete || error != nil {
                if !busy { close() }
                return
            }
            receive()
        }
    }

    private func close() {
        guard !closed else { return }
        closed = true
        conn.cancel()
    }

    private func processBuffer() {
        guard !busy, let req = parse() else { return }
        busy = true
        keepAlive = req.headers["connection"]?.lowercased() != "close"
        handler(req) { [self] resp in
            queue.async { self.send(resp) }
        }
    }

    private func send(_ r: HTTPResponse) {
        let reason = [200: "OK", 202: "Accepted", 204: "No Content", 400: "Bad Request", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed", 500: "Internal Server Error"][r.status] ?? "OK"
        var head = "HTTP/1.1 \(r.status) \(reason)\r\n"
        var headers = r.headers
        headers["Content-Length"] = "\(r.body.count)"
        headers["Connection"] = keepAlive ? "keep-alive" : "close"
        headers["Cache-Control"] = "no-store"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(r.body)
        conn.send(content: out, completion: .contentProcessed { [self] _ in
            busy = false
            if keepAlive && !closed { processBuffer() } else { close() }
        })
    }

    private func parse() -> HTTPRequest? {
        let sep = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: sep) else { return nil }
        guard let headerStr = String(data: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .utf8) else {
            buffer.removeAll(); return nil
        }
        var lines = headerStr.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { buffer.removeAll(); return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let bodyStart = headerEnd.upperBound
        var body = Data()
        var consumed = bodyStart
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            var idx = bodyStart
            while true {
                guard let lineEnd = buffer[idx...].range(of: Data("\r\n".utf8)) else { return nil }
                let sizeStr = String(data: buffer[idx..<lineEnd.lowerBound], encoding: .utf8)?
                    .split(separator: ";").first.map(String.init) ?? ""
                guard let size = Int(sizeStr.trimmingCharacters(in: .whitespaces), radix: 16) else { buffer.removeAll(); return nil }
                let chunkStart = lineEnd.upperBound
                if size == 0 {
                    guard let end = buffer[chunkStart...].range(of: Data("\r\n".utf8)) else { return nil }
                    consumed = end.upperBound
                    break
                }
                guard buffer.endIndex >= chunkStart + size + 2 else { return nil }
                body.append(buffer[chunkStart..<chunkStart + size])
                idx = chunkStart + size + 2
            }
        } else {
            let length = Int(headers["content-length"] ?? "0") ?? 0
            guard buffer.endIndex - bodyStart >= length else { return nil }
            body = buffer[bodyStart..<bodyStart + length]
            consumed = bodyStart + length
        }
        buffer = Data(buffer[consumed...])
        return HTTPRequest(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers, body: Data(body))
    }
}
