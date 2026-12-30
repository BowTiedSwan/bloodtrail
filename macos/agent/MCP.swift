import Foundation

// Minimal MCP tools server: newline-delimited JSON-RPC on stdio, no network listener.
private struct Session {
    private enum Phase { case new, initializing, ready }
    private var phase = Phase.new
    private let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    let allowAddresses: Bool

    init(allowAddresses: Bool) { self.allowAddresses = allowAddresses }

    mutating func reply(_ data: Data) -> JSON? {
        var id: Any = NSNull()
        func errorReply(_ code: Int, _ message: String) -> JSON {
            ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
        }
        func success(_ result: JSON) -> JSON {
            ["jsonrpc": "2.0", "id": id, "result": result]
        }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        else { return errorReply(-32700, "Parse error") }
        guard let msg = object as? JSON, msg["jsonrpc"] as? String == "2.0",
              let method = msg["method"] as? String else { return errorReply(-32600, "Invalid Request") }
        guard let requestID = msg["id"] else {
            if method == "notifications/initialized" && phase == .initializing { phase = .ready }
            return nil
        }
        guard requestID is String || (requestID is Int && CFGetTypeID(requestID as CFTypeRef) != CFBooleanGetTypeID())
        else { return errorReply(-32600, "Invalid request id") }
        id = requestID
        guard let params = (msg["params"] ?? JSON()) as? JSON else { return errorReply(-32602, "Expected object") }
        if method == "ping" { return success([:]) }
        if method == "initialize" {
            guard phase == .new, let version = params["protocolVersion"] as? String
            else { return errorReply(-32602, "Invalid initialization") }
            phase = .initializing
            _ = Collector().start() // A separate serve process or MCP session may already own the socket.
            return success(["protocolVersion": versions.contains(version) ? version : versions[0],
                            "capabilities": ["tools": ["listChanged": false]],
                            "serverInfo": ["name": "bloodtrail", "version": "0.1.0"]])
        }
        guard phase == .ready else { return errorReply(-32002, "Initialize first") }
        switch method {
        case "tools/list": return success(["tools": Query.allCases.map { $0.tool(allowAddresses: allowAddresses) }])
        case "tools/call":
            guard let name = params["name"] as? String, let query = Query(rawValue: name),
                  let args = (params["arguments"] ?? JSON()) as? JSON
            else { return errorReply(-32602, "Unknown tool or invalid arguments") }
            if !allowAddresses && args["include_addresses"] != nil {
                return errorReply(-32602, "Address access disabled for this server")
            }
            do { try query.validate(args) }
            catch { return errorReply(-32602, "\(error)") }
            do {
                let json = try encode(query.run(args))
                return success(["content": [["type": "text", "text": String(decoding: json, as: UTF8.self)]]])
            } catch {
                return success(["isError": true, "content": [["type": "text", "text": "\(error)"]]])
            }
        default: return errorReply(-32601, "Method not found")
        }
    }
}

func runMCP(allowAddresses: Bool) {
    var session = Session(allowAddresses: allowAddresses)
    while let line = readLine() {
        autoreleasepool {
            guard let response = session.reply(Data(line.utf8)), let bytes = try? encode(response) else { return }
            print(String(decoding: bytes, as: UTF8.self))
            fflush(stdout)
        }
    }
}
