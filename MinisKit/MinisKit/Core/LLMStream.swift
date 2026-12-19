import Foundation

/// 流式对话：OpenAI 兼容走 SSE 增量；其余协议回退一次性返回
extension LLMService {

    /// 逐块返回正文与思考。SSE 在服务 actor 合并，最多约 20 次/秒回到 MainActor，末尾强制冲刷。
    func streamChat(provider p: Provider, key: String,
                    system: String,
                    messages: [ChatMessage],
                    tools: [ToolSpec],
                    onDelta: @escaping @MainActor (String, String) -> Void) async throws -> LLMReply {

        guard !key.isEmpty else { throw LLMError.noKey }

        let p = LLMService.applyDevOverrides(p)

        // 非 OpenAI 兼容的协议暂时整段返回，行为不变
        guard p.kind == .openAI else {
            let r = try await chat(provider: p, key: key, system: system,
                                   messages: messages, tools: tools)
            if !r.reasoning.isEmpty { await onDelta("", r.reasoning) }
            if !r.text.isEmpty { await onDelta(r.text, "") }
            return r
        }

        return try await openAIStream(p, key, system, Self.sanitize(messages.filter { $0.modelVisible }), tools, onDelta)
    }

    // MARK: - OpenAI 兼容 SSE

    private func openAIStream(_ p: Provider, _ key: String, _ system: String,
                              _ msgs: [ChatMessage], _ tools: [ToolSpec],
                              _ onDelta: @escaping @MainActor (String, String) -> Void) async throws -> LLMReply {
        guard let url = LLMService.openAIEndpoint(p.baseURL) else {
            throw LLMError.badURL
        }

        let sys = (p.systemOverride?.isEmpty == false) ? p.systemOverride! : system
        var body: [String: Any] = [
            "model": p.model,
            "messages": openAIMessages(sys, msgs, provider: p, hasTools: !tools.isEmpty),
            "stream": true,
            // 让服务端在最后一帧带上用量
            "stream_options": ["include_usage": true]
        ]
        if !tools.isEmpty {
            body["tools"] = tools.map {
                ["type": "function",
                 "function": ["name": $0.name,
                              "description": $0.description,
                              "parameters": schema($0)]]
            }
        }
        Self.applyCommon(&body, p)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        Self.applyHeaders(&req, p.extraHeaders)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, resp) = try await session.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 {
            // 错误体也是流，先拼出来
            var raw = ""
            for try await line in bytes.lines {
                raw += line
                if raw.count > 1200 { break }
            }
            throw LLMError.http(code, String(raw.prefix(400)))
        }

        var reply = LLMReply()
        var buffered = "", thoughts = ""
        var lastUpdate: TimeInterval = 0
        var acc: [Int: (id: String, name: String, args: String)] = [:]

        for try await line in bytes.lines {
            try Task.checkCancellation()

            guard line.hasPrefix("data:") else { continue }
            var payload = line.dropFirst(5)
            if payload.hasPrefix(" ") { payload = payload.dropFirst() }
            if payload == "[DONE]" { break }
            guard let d = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            else { continue }

            if let u = obj["usage"] as? [String: Any] {
                reply.usage = Self.parseOpenAIUsage(u)
            }

            guard let choices = obj["choices"] as? [[String: Any]],
                  let ch = choices.first else { continue }

            let delta = ch["delta"] as? [String: Any] ?? [:]
            if let c = delta["content"] as? String, !c.isEmpty {
                reply.text += c
                buffered += c
            }
            if let rc = delta["reasoning_content"] as? String, !rc.isEmpty {
                reply.reasoning += rc
                thoughts += rc
            } else if let rc = delta["reasoning"] as? String, !rc.isEmpty {
                reply.reasoning += rc
                thoughts += rc
            }

            let now = ProcessInfo.processInfo.systemUptime
            if now - lastUpdate >= 0.05, !buffered.isEmpty || !thoughts.isEmpty {
                await onDelta(buffered, thoughts)
                buffered = ""; thoughts = ""; lastUpdate = now
            }
            if let tcs = delta["tool_calls"] as? [[String: Any]] {
                for tc in tcs {
                    let i = tc["index"] as? Int ?? 0
                    var cur = acc[i] ?? ("", "", "")
                    if let id = tc["id"] as? String, !id.isEmpty { cur.id = id }
                    if let fn = tc["function"] as? [String: Any] {
                        if let n = fn["name"] as? String { cur.name += n }
                        if let a = fn["arguments"] as? String { cur.args += a }
                    }
                    acc[i] = cur
                }
            }
        }

        try Task.checkCancellation()
        if !buffered.isEmpty || !thoughts.isEmpty { await onDelta(buffered, thoughts) }
        reply.toolCalls = acc.keys.sorted().compactMap { k in
            guard let v = acc[k], !v.name.isEmpty else { return nil }
            return ToolCall(id: v.id.isEmpty ? UUID().uuidString : v.id,
                            name: v.name,
                            arguments: v.args.isEmpty ? "{}" : v.args)
        }
        return reply
    }
}
