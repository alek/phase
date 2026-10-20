import Foundation

// stdio ↔ HTTP bridge for MCP clients that only speak stdio. Each newline-delimited JSON-RPC
// message on stdin is POSTed to the running Phase app; responses are written to stdout.
// Launches Phase automatically if it is not running.

let port = ProcessInfo.processInfo.environment["PHASE_MCP_PORT"] ?? "7341"
let endpoint = URL(string: "http://127.0.0.1:\(port)/mcp")!
var launchAttempted = false

func log(_ s: String) {
    FileHandle.standardError.write(Data("[phase-mcp] \(s)\n".utf8))
}

func post(_ body: Data) -> Result<Data, Error> {
    var req = URLRequest(url: endpoint, timeoutInterval: 300)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    req.httpBody = body
    let sem = DispatchSemaphore(value: 0)
    var result: Result<Data, Error> = .failure(URLError(.unknown))
    URLSession.shared.dataTask(with: req) { data, _, error in
        if let error { result = .failure(error) } else { result = .success(data ?? Data()) }
        sem.signal()
    }.resume()
    sem.wait()
    return result
}

func launchApp() {
    launchAttempted = true
    log("Phase is not running; launching it")
    // Prefer the app bundle next to this binary (Phase.app/Contents/MacOS/phase-mcp).
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let bundle = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = bundle.pathExtension == "app" ? ["-g", bundle.path] : ["-g", "-a", "Phase"]
    try? p.run()
    p.waitUntilExit()
}

func forward(_ line: String) -> Data? {
    let body = Data(line.utf8)
    for attempt in 0..<40 {
        switch post(body) {
        case .success(let data):
            return data
        case .failure(let error):
            if !launchAttempted { launchApp() }
            if attempt == 39 {
                log("Could not reach Phase at \(endpoint): \(error.localizedDescription)")
            } else {
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
    }
    // Synthesize a JSON-RPC error for requests so the client doesn't hang.
    if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let id = obj["id"] {
        let err: [String: Any] = ["jsonrpc": "2.0", "id": id,
                                  "error": ["code": -32000, "message": "Phase app is not running and could not be launched."]]
        return try? JSONSerialization.data(withJSONObject: err)
    }
    return nil
}

setvbuf(stdout, nil, _IOLBF, 0)
while let line = readLine(strippingNewline: true) {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { continue }
    if let out = forward(trimmed), !out.isEmpty, let s = String(data: out, encoding: .utf8) {
        print(s.replacingOccurrences(of: "\n", with: ""))
        fflush(stdout)
    }
}
