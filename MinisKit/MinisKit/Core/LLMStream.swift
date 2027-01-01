import Foundation

@MainActor
private final class LocalStreamSink {
    private let onDelta: (String, String) -> Void
    private(set) var text = ""

    init(onDelta: @escaping @MainActor (String, String) -> Void) {
        self.onDelta = onDelta
    }

    func append(_ chunk: String) {
        text += chunk
        onDelta(chunk, "")
    }
}

/// 流式对话：OpenAI 兼容走 SSE 增量；本地 GGUF 走同一套 UI 回调；其余协议回退一次性返回
extension LLMService {

    /// 逐块返回正文与思考。SSE 在服务 actor 合并，最多约 20 次/秒回到 MainActor，末尾强制冲刷。
    func streamChat(provider p: Provider, key: String,
                    system: String,
                    messages: [ChatMessage],
                    tools: [ToolSpec],
                    onDelta: @escaping @MainActor (String, String) -> Void) async throws -> LLMReply {

        let p = LLMService.applyDevOverrides(p)

        if p.kind == .localGGUF {
            guard let id = p.localModelID,
                  let url = await MainActor.run(body: { LocalModelStore.shared.fileURL(for: id) }) else {
                throw GGUFError.modelMissing("未选择已安装的 GGUF 模型")
            }
            let contextLimit = await MainActor.run { GGUFEngine.shared.budget.maxContextTokens }
            let prompt = localPrompt(system: system, messages: messages, tools: tools, contextLimit: contextLimit)
            if tools.isEmpty {
                let output = try await GGUFEngine.shared.generate(model: url, prompt: prompt) { chunk in
                    onDelta(chunk, "")
                }
                var reply = LLMReply(); reply.text = output
                return reply
            }
            let output = try await GGUFEngine.shared.generate(model: url, prompt: prompt) { _ in }
            return localReply(output, tools: tools)
        }

        guard !key.isEmpty else { throw LLMError.noKey }

        // 非 OpenAI 兼容的协议暂时整段返回，行为不变（chat 内部同样会检查图片）
        guard p.kind == .openAI else {
            let r = try await chat(provider: p, key: key, system: system,
                                   messages: messages, tools: tools)
            if !r.reasoning.isEmpty { await onDelta("", r.reasoning) }
            if !r.text.isEmpty { await onDelta(r.text, "") }
            return r
        }

        let clean = Self.sanitize(messages.filter { $0.modelVisible })
        // 带图片 / 截图的一轮只交给支持图像输入的模型，和整段返回保持同一套判断。
        try Self.ensureImagesDeliverable(clean, provider: p)
        return try await withEffortPolicy(p) { configured in
            try await self.openAIStream(configured, key, system, clean, tools, onDelta)
        }
    }

    // MARK: - OpenAI 兼容 SSE

    /// 个别兼容网关不认 stream_options，会在建流阶段直接 400。
    /// 这种情况（还没吐出任何增量）自动去掉该字段重试一次。
    private func openAIStream(_ p: Provider, _ key: String, _ system: String,
                              _ msgs: [ChatMessage], _ tools: [ToolSpec],
                              _ onDelta: @escaping @MainActor (String, String) -> Void) async throws -> LLMReply {
        do {
            return try await openAIStreamAttempt(p, key, system, msgs, tools, onDelta,
                                                 includeUsage: true)
        } catch let e as LLMError {
            if case .http(let code, let body) = e, code == 400,
               body.contains("stream_options") || body.contains("include_usage") {
                return try await openAIStreamAttempt(p, key, system, msgs, tools, onDelta,
                                                     includeUsage: false)
            }
            throw e
        }
    }

    private func openAIStreamAttempt(_ p: Provider, _ key: String, _ system: String,
                                     _ msgs: [ChatMessage], _ tools: [ToolSpec],
                                     _ onDelta: @escaping @MainActor (String, String) -> Void,
                                     includeUsage: Bool) async throws -> LLMReply {
        guard let url = LLMService.openAIEndpoint(p.baseURL) else {
            throw LLMError.badURL
        }

        let sys = (p.systemOverride?.isEmpty == false) ? p.systemOverride! : system
        var body: [String: Any] = [
            "model": p.model,
            "messages": openAIMessages(sys, msgs, provider: p, hasTools: !tools.isEmpty),
            "stream": true
        ]
        if includeUsage {
            // 让服务端在最后一帧带上用量
            body["stream_options"] = ["include_usage": true]
        }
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
        req.timeoutInterval = 1800
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        Self.applyHeaders(&req, p.extraHeaders)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        #if canImport(UIKit)
        try LumoAgentPolicy.requireNetwork()
        #endif
        let (bytes, resp) = try await session.bytes(for: req)
        // 网络错误或解析超限离开作用域时，显式结束底层请求任务，别让半开的 SSE 占着连接。
        defer { bytes.task.cancel() }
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
        // 有的网关 HTTP 200 却返回一段普通 JSON 或错误体：先留证，空回复时明确报错
        var rawData = ""

        for try await line in bytes.lines {
            try Task.checkCancellation()

            guard line.hasPrefix("data:") else { continue }
            var payload = line.dropFirst(5)
            if payload.hasPrefix(" ") { payload = payload.dropFirst() }
            if payload == "[DONE]" { break }
            guard let d = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            else {
                if rawData.count < 400 { rawData += String(payload.prefix(400)) + "\n" }
                continue
            }

            if let err = obj["error"] {
                if rawData.count < 400 {
                    rawData += String(data: (try? JSONSerialization.data(withJSONObject: err)) ?? Data(),
                                      encoding: .utf8) ?? "error"
                }
            }

            if let u = obj["usage"] as? [String: Any] {
                reply.usage = Self.parseOpenAIUsage(u)
            }

            guard let choices = obj["choices"] as? [[String: Any]],
                  let ch = choices.first else {
                if rawData.isEmpty, obj["usage"] == nil, obj["error"] == nil {
                    rawData += String(payload.prefix(400)) + "\n"
                }
                continue
            }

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
                        // 有的网关每个分片都重复完整函数名：只在需要时拼接，避免出现 ai_sayai_say
                        if let n = fn["name"] as? String, !n.isEmpty {
                            if cur.name.isEmpty { cur.name = n }
                            else if cur.name != n, !cur.name.hasSuffix(n) { cur.name += n }
                        }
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
        // 既没有正文也没有思考或工具调用，却收到了非 SSE 的内容：不要假装成功
        if reply.text.isEmpty && reply.reasoning.isEmpty && reply.toolCalls.isEmpty,
           !rawData.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw LLMError.decode(String(rawData.prefix(400)))
        }
        return reply
    }
}
