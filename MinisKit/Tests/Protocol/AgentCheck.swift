import Foundation

/// Standalone checks for production parsers. No network, API keys or app data.
@main struct AgentCheck {
    typealias JSON = [String:Any]
    static func main() async throws {
        let secret = DevServerCrypto.randomHex(byteCount:32)
        let host = "127.0.0.1:8092"
        let sample = Data(#"{"jsonrpc":"2.0","id":"测试","method":"tools/list"}"#.utf8)
        let header = "POST /mcp HTTP/1.1\r\nHost: \(host)\r\nAuthorization: Bearer \(secret)\r\nContent-Length: \(sample.count)\r\nContent-Type: application/json; charset=utf-8\r\n"
        func frame(_ data: Data) -> MCPWire.Frame { MCPWire.frame(data,authority:host,secret:secret) }
        let packet = Data((header+"\r\n").utf8)+sample
        for i in 0..<packet.count {
            guard case .more = frame(packet.prefix(i)) else { fatalError("premature dispatch at byte \(i)") }
        }
        guard case let .body(body) = frame(packet), case let .list(id) = MCPWire.parse(body), id as? String == "测试" else { fatalError("headers/multibyte") }
        func reject(_ altered: String, _ expected: Int) {
            guard case .reject(let n) = frame(Data((altered+"\r\n").utf8)+sample), n == expected else { fatalError("HTTP validation \(expected)") }
        }
        reject(header.replacingOccurrences(of:secret,with:"test"),401)
        reject(header.replacingOccurrences(of:host,with:"example.org"),403)
        reject(header+"Origin: https://example.org\r\n",403)
        reject(header+"Content-Length: 1\r\n",400)
        reject(header+"Transfer-Encoding: chunked\r\n",400)
        reject(header.replacingOccurrences(of:"POST",with:"GET"),405)
        reject(header.replacingOccurrences(of:"/mcp",with:"/mcp?key=abc"),404)
        reject(header+"MCP-Protocol-Version: 0\r\n",400)
        func action(_ json: JSON) throws -> MCPWire.Action { MCPWire.parse(try JSONSerialization.data(withJSONObject:json)) }
        guard case .reply(let reply) = try action(["jsonrpc":"2.0","method":"initialize","id":1,"params":["protocolVersion":"2025-06-18"]]),
              let result = reply.json?["result"] as? JSON, result["protocolVersion"] as? String == "2025-06-18" else { fatalError("version negotiation") }
        guard case .reply(let notification) = try action(["jsonrpc":"2.0","method":"tools/call","params":["name":"linux_exec"]]), notification.status == 202, notification.json == nil else { fatalError("notification executed") }
        guard case .call(_,let name,_) = try action(["jsonrpc":"2.0","method":"tools/call","id":2,"params":["name":"linux_status"]]), name == "linux_status" else { fatalError("call") }
        precondition(!MCPWire.validID(true) && MCPWire.validID(3))
        let failed = MCPWire.Reply.output(42,"exit_code=7\nfailed").json?["result"] as? JSON
        precondition(failed?["isError"] as? Bool == true)
        try await checkEffort()
        print("MCP wire and effort checks passed")
    }

    @MainActor static func checkEffort() async throws {
        var p = Provider(); p.reasoningEffort = "ultra"
        var body: JSON = [:]; LLMService.applyCommon(&body,p)
        precondition(body["reasoning_effort"] as? String == "ultra")
        let sample = Data(#"{"choices":[{"message":{"content":"43"}}],"usage":{"completion_tokens_details":{"reasoning_tokens":9}}}"#.utf8)
        let accepted = EffortEvidence.classify(word:"high",code:200,data:sample)
        precondition(accepted.state == .accepted && accepted.reasoningTokens == 9)
        let bad = EffortEvidence.classify(word:"ultra",code:400,data:Data("unsupported value for reasoning_effort".utf8))
        precondition(bad.state == .rejected)
        precondition(!EffortEvidence.rejected(429,"unsupported reasoning_effort"))
        precondition(!EffortEvidence.rejected(400,"invalid temperature"))
        precondition(!EffortEvidence.rejected(400,"missing reasoning_content"))
        precondition(EffortEvidence.classify(word:"ultra",code:200,data:Data("{}".utf8)).state == .unknown)
        let alias = Data(#"{"choices":[{"message":{"content":"43"}}],"reasoning":{"effort":"high"}}"#.utf8)
        precondition(EffortEvidence.classify(word:"ultra",code:200,data:alias).state == .remapped)
        let pref = EffortEvidence.fallbackKey(p)
        defer { EffortEvidence.clear(p); UserDefaults.standard.removeObject(forKey:pref) }
        EffortEvidence.update(p,word:"high",observation:accepted)
        precondition(EffortEvidence.replacement(p) == nil)
        UserDefaults.standard.set(true,forKey:pref)
        precondition(EffortEvidence.replacement(p) == "high")
        var other = p; other.model += "-other"
        precondition(EffortEvidence.read(other).isEmpty)
        other = p; other.extraBody = #"{"reasoning_effort":"none"}"#
        precondition(EffortEvidence.conflict(other))
        let reply = try await LLMService.shared.withEffortPolicy(p) { profile in
            if profile.reasoningEffort == "ultra" { throw LLMError.http(422,"invalid reasoning_effort") }
            precondition(profile.reasoningEffort == "high")
            return LLMReply(text:"ok")
        }
        precondition(reply.effortNotice != nil && p.reasoningEffort == "ultra")
        precondition(EffortEvidence.read(p,now:Date().addingTimeInterval(8*86400)).isEmpty)
    }
}
