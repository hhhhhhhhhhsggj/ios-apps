import Foundation
import CoreFoundation

/// Stateless Streamable HTTP: one JSON-RPC message per POST, no SSE or session IDs.
/// No site routes, cookie/query auth, redirects, browser CORS or generic tool dispatch.
enum MCPWire {
    typealias Object = [String: Any]
    static let versions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    static let delimiter = Data("\r\n\r\n".utf8)
    static let bodyLimit = 128 * 1024
    enum Manual: String { case schema = "/schema", skill = "/skill" }
    enum Frame { case more, reject(Int), body(Data), manual(Manual) }

    static func frame(_ bytes: Data, authority: String, secret: String) -> Frame {
        guard let split = bytes.range(of: delimiter) else {
            return bytes.count > DevRequestParser.maxHeaderBytes ? .reject(431) : .more
        }
        guard split.lowerBound <= DevRequestParser.maxHeaderBytes else { return .reject(431) }
        let head = bytes.prefix(upTo: split.lowerBound)
        // Require a single canonical copy of each header, in particular auth and length.
        guard head.allSatisfy({ $0 == 13 || $0 == 10 || $0 == 9 || (32...126).contains($0) }) else { return .reject(400) }
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
        guard lines.count <= 65, let first = lines.first else { return .reject(431) }
        let words = first.components(separatedBy: " ")
        guard words.count == 3, ["HTTP/1.1", "HTTP/1.0"].contains(words[2]) else { return .reject(400) }
        let manual = Manual(rawValue:words[1])
        guard words[1] == "/mcp" || manual != nil else { return .reject(404) }
        var fields = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  !line.contains("\r"), !line.contains("\n") else { return .reject(400) }
            let name = line[..<colon].lowercased()
            guard name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
                  fields[name] == nil else { return .reject(400) }
            fields[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard fields["host"] == authority, fields["origin"] == nil || fields["origin"] == "http://" + authority else { return .reject(403) }
        guard !secret.isEmpty, let auth = fields["authorization"], auth.prefix(7).lowercased() == "bearer ",
              DevServerCrypto.constantTimeEquals(String(auth.dropFirst(7)), secret) else { return .reject(401) }
        if let manual {
            guard words[0] == "GET" else { return .reject(405) }
            guard fields["transfer-encoding"] == nil, fields["expect"] == nil,
                  fields["content-encoding"] == nil, (fields["content-length"] ?? "0") == "0",
                  split.upperBound == bytes.endIndex else {return .reject(400)}
            return .manual(manual)
        }
        guard words[0] == "POST" else { return .reject(405) }
        if let version = fields["mcp-protocol-version"], !versions.contains(version) { return .reject(400) }
        guard fields["transfer-encoding"] == nil, fields["expect"] == nil else { return .reject(400) }
        let type = fields["content-type"]?.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard type == "application/json", (fields["content-encoding"] ?? "identity").lowercased() == "identity" else { return .reject(415) }
        guard let raw = fields["content-length"], raw.utf8.allSatisfy({ (48...57).contains($0) }), let length = Int(raw) else { return .reject(411) }
        guard length <= bodyLimit else { return .reject(413) }
        let actual = bytes.count - split.upperBound
        if actual < length { return .more }
        guard actual == length else { return .reject(400) }
        return .body(Data(bytes.suffix(length)))
    }

    struct Reply {
        let status: Int
        let json: Object?
        init(_ status: Int, _ json: Object? = nil) { self.status = status; self.json = json }
        static func result(_ id: Any, _ value: Object) -> Self {
            Self(200, ["jsonrpc": "2.0", "id": id, "result": value])
        }
        static func failure(_ id: Any, _ code: Int, _ message: String) -> Self {
            Self(code == -32700 || code == -32600 ? 400 : 200, ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as Object])
        }
        static func output(_ id: Any, _ text: String) -> Self {
            let bytes = text.utf8
            let limited = bytes.count <= 64_000 ? text : String(decoding: bytes.prefix(32_000), as: UTF8.self) + "\n[中段已截断，请分段读取]\n" + String(decoding: bytes.suffix(32_000),as:UTF8.self)
            let exitCode = text.hasPrefix("exit_code=") ? Int(text.dropFirst(10).prefix(while: { $0.isNumber })) : nil
            let failed = text.hasPrefix("error:") || (exitCode ?? 0) != 0
            return result(id, ["content": [["type": "text", "text": limited]], "isError": failed])
        }
        var data: Data {
            let body = json.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
            let reason = status == 200 ? "OK" : status == 202 ? "Accepted" : "Error"
            var lines = ["HTTP/1.1 \(status) \(reason)", "Content-Type: application/json; charset=utf-8", "Content-Length: \(body.count)", "Connection: close", "Cache-Control: no-store", "X-Content-Type-Options: nosniff"]
            if status == 401 { lines.append("WWW-Authenticate: Bearer realm=\"Lumo MCP\"") }
            if status == 405 { lines.append("Allow: POST") }
            return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
        }
    }

    static func integer(_ raw: Any) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Int(number.stringValue) else { return nil }
        return value
    }
    static func validID(_ raw: Any) -> Bool {
        if let string = raw as? String { return string.utf8.count <= 256 }
        return integer(raw) != nil
    }
    enum Action {
        case manual(Manual)
        case reply(Reply)
        case list(Any)
        case call(Any, String, Object)
        case cancel(Any)
    }
    static func parse(_ data: Data) -> Action {
        guard let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return .reply(.failure(NSNull(), -32700, "Parse error"))
        }
        guard let rpc = json as? Object, rpc["jsonrpc"] as? String == "2.0",
              let method = rpc["method"] as? String, rpc["result"] == nil, rpc["error"] == nil else {
            return .reply(.failure(NSNull(), -32600, "Invalid request"))
        }
        let params = rpc["params"] as? Object ?? [:]
        guard let id = rpc["id"] else {
            if method == "notifications/cancelled", let rid = params["requestId"], validID(rid) { return .cancel(rid) }
            // Notifications, including initialized, never execute a tool.
            return .reply(Reply(202))
        }
        guard validID(id) else { return .reply(.failure(NSNull(), -32600, "Invalid ID")) }
        guard rpc["params"] == nil || rpc["params"] is Object else { return .reply(.failure(id, -32602, "Invalid params")) }
        switch method {
        case "initialize":
            guard let v = params["protocolVersion"] as? String else { return .reply(.failure(id, -32602, "protocolVersion required")) }
            return .reply(.result(id, ["protocolVersion": versions.contains(v) ? v : versions[0],
                                       "serverInfo": ["name": "lumo", "version": "1.0.0"],
                                       "capabilities": ["tools": ["listChanged": false]],
                                       "instructions": "Only user-enabled tools. Keep Lumo active. Sensitive actions require one-time confirmation. Refresh tools after changing permissions."]))
        case "ping": return .reply(.result(id, [:]))
        case "tools/list": return .list(id)
        case "tools/call":
            guard let name = params["name"] as? String, params["arguments"] == nil || params["arguments"] is Object else {
                return .reply(.failure(id, -32602, "Expected tool name and arguments object"))
            }
            return .call(id, name, params["arguments"] as? Object ?? [:])
        default: return .reply(.failure(id, -32601, "Method not found"))
        }
    }
}
