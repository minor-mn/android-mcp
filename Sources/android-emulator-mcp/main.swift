import Foundation

// Minimal MCP server over stdio: newline-delimited JSON-RPC 2.0, tools only.

let serverInfo: [String: Any] = ["name": "android-emulator", "version": "0.2.0"]
let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

signal(SIGPIPE, SIG_IGN)

let outputLock = NSLock()

func send(_ message: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])
    else { return }
    outputLock.lock()
    defer { outputLock.unlock() }
    try? FileHandle.standardOutput.write(contentsOf: data + Data([0x0A]))
}

func sendResult(_ id: Any, _ result: [String: Any]) {
    send(["jsonrpc": "2.0", "id": id, "result": result])
}

func sendError(_ id: Any, code: Int, _ message: String) {
    send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as [String: Any]])
}

func callTool(_ tool: Tool, _ arguments: Args) -> [String: Any] {
    do {
        return ["content": try tool.handler(arguments)]
    } catch {
        return ["content": [["type": "text", "text": "\(error)"]], "isError": true]
    }
}

func handle(_ message: [String: Any]) {
    // Responses to requests we never send, and malformed messages, are ignored.
    guard let method = message["method"] as? String else { return }
    let params = message["params"] as? [String: Any] ?? [:]
    // No id means a notification: never reply.
    guard let id = message["id"], !(id is NSNull) else { return }

    switch method {
    case "initialize":
        let requested = params["protocolVersion"] as? String ?? ""
        sendResult(id, [
            "protocolVersion": supportedProtocolVersions.contains(requested) ? requested : supportedProtocolVersions[0],
            "capabilities": ["tools": [String: Any]()],
            "serverInfo": serverInfo,
        ])
    case "ping":
        sendResult(id, [:])
    case "tools/list":
        sendResult(id, ["tools": tools.map(\.definition)])
    case "tools/call":
        guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
            sendError(id, code: -32602, "Unknown tool: \(params["name"] as? String ?? "")")
            return
        }
        let arguments = params["arguments"] as? Args ?? [:]
        // Tools can block for minutes (emulator boot); keep the read loop responsive.
        DispatchQueue.global().async {
            sendResult(id, callTool(tool, arguments))
        }
    default:
        sendError(id, code: -32601, "Method not found: \(method)")
    }
}

while let line = readLine(strippingNewline: true) {
    if line.allSatisfy(\.isWhitespace) { continue }
    guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
        sendError(NSNull(), code: -32700, "Parse error")
        continue
    }
    if let message = object as? [String: Any] {
        handle(message)
    } else {
        sendError(NSNull(), code: -32600, "Invalid request")
    }
}
