import Foundation

/// 统一的模型响应
/// token 用量
struct Usage: Equatable {
    var prompt = 0
    var completion = 0
    var cached = 0
    var total: Int { prompt + completion }
    var isEmpty: Bool { prompt == 0 && completion == 0 }

    static func + (a: Usage, b: Usage) -> Usage {
        Usage(prompt: a.prompt + b.prompt,
              completion: a.completion + b.completion,
              cached: a.cached + b.cached)
    }
}

struct LLMReply {
    var text: String = ""
    /// 模型输出前的思考过程（DeepSeek/R1 的 reasoning_content、Claude 的 thinking 等）
    var reasoning: String = ""
    var toolCalls: [ToolCall] = []
    var usage: Usage = Usage()
}

enum LLMError: LocalizedError {
    case noKey, badURL, http(Int, String), decode(String)
    var errorDescription: String? {
        switch self {
        case .noKey:            return "未填写 API Key"
        case .badURL:           return "Base URL 无效"
        case .http(let c, let s): return "HTTP \(c): \(s)"
        case .decode(let s):    return "解析失败: \(s)"
        }
    }
}

actor LLMService {
    static let shared = LLMService()

    let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 300
        return URLSession(configuration: c)
    }()

    // MARK: 入口

    func chat(provider: Provider, key: String,
              system: String,
              messages: [ChatMessage],
              tools: [ToolSpec]) async throws -> LLMReply {

        guard !key.isEmpty else { throw LLMError.noKey }

        let messages = Self.sanitize(messages.filter { $0.modelVisible })
        let provider = Self.applyDevOverrides(provider)
        switch provider.kind {
        case .openAI:    return try await openAI(provider, key, system, messages, tools)
        case .anthropic: return try await anthropic(provider, key, system, messages, tools)
        case .gemini:    return try await gemini(provider, key, system, messages, tools)
        }
    }

    // MARK: 开发者覆盖

    /// 开发者选项里的全局温度 / 最大输出，优先级高于单个 Provider
    static func applyDevOverrides(_ p: Provider) -> Provider {
        let d = UserDefaults.standard
        var out = p
        let t = d.double(forKey: "dev.temp")
        if d.object(forKey: "dev.temp") != nil, t >= 0 {
            out.temperature = t
        }
        let m = d.integer(forKey: "dev.maxTokens")
        if m > 0 { out.maxTokens = m }
        return out
    }

    // MARK: 历史清洗

    /// 修补不完整的工具调用历史。
    /// 服务端要求：assistant 的每个 tool_call 后面必须有对应的 tool 消息，
    /// 否则整次请求会被 400 拒绝（比如生成中途停止、切换对话、网络中断）。
    static func sanitize(_ input: [ChatMessage]) -> [ChatMessage] {
        var out: [ChatMessage] = []
        var i = 0

        while i < input.count {
            let m = input[i]

            // tool 消息只能由前面的 assistant(tool_calls) 带进来。
            // 走到这里说明它是孤儿（历史被裁剪、消息被删），直接丢弃，
            // 否则服务端会以 400 拒绝整个请求。
            if m.role == .tool {
                i += 1
                continue
            }

            out.append(m)

            guard m.role == .assistant, !m.toolCalls.isEmpty else {
                i += 1
                continue
            }

            var missing = Set(m.toolCalls.map { $0.id })
            var j = i + 1
            while j < input.count, input[j].role == .tool {
                // 只有 id 确实属于这一组才收下；对不上的、为空的都丢掉，
                // 否则服务端会认为它们是“没有对应 tool_calls 的 tool 消息”
                if let id = input[j].toolCallID, !id.isEmpty, missing.contains(id) {
                    missing.remove(id)
                    out.append(input[j])
                }
                j += 1
            }

            // 没等到结果的工具，补一条占位，保证协议完整
            for id in missing {
                var filler = ChatMessage(role: .tool,
                                         text: "(该工具调用被中断，没有返回结果)")
                filler.toolCallID = id
                filler.toolName = m.toolCalls.first { $0.id == id }?.name
                out.append(filler)
            }
            i = j
        }
        return out
    }

    // MARK: 工具 schema

    func schema(_ t: ToolSpec) -> [String: Any] {
        ["type": "object",
         "properties": t.parameters,
         "required": t.required]
    }

    // MARK: OpenAI 兼容

    private func openAI(_ p: Provider, _ key: String, _ system: String,
                        _ msgs: [ChatMessage], _ tools: [ToolSpec]) async throws -> LLMReply {
        guard let url = LLMService.openAIEndpoint(p.baseURL) else {
            throw LLMError.badURL
        }

        let sys = (p.systemOverride?.isEmpty == false) ? p.systemOverride! : system
        var body: [String: Any] = [
            "model": p.model,
            "messages": openAIMessages(sys, msgs, provider: p, hasTools: !tools.isEmpty)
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
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        Self.applyHeaders(&req, p.extraHeaders)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        try checkHTTP(resp, data)

        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any] else {
            throw LLMError.decode(String(data: data.prefix(300), encoding: .utf8) ?? "")
        }

        var reply = LLMReply()
        reply.text = msg["content"] as? String ?? ""
        // DeepSeek R1 / 硅基流动 / 通义 等返回的思考内容
        if let rc = msg["reasoning_content"] as? String, !rc.isEmpty {
            reply.reasoning = rc
        } else if let rc = msg["reasoning"] as? String, !rc.isEmpty {
            reply.reasoning = rc
        }
        if let u = obj["usage"] as? [String: Any] {
            reply.usage = Self.parseOpenAIUsage(u)
        }
        if let tcs = msg["tool_calls"] as? [[String: Any]] {
            for tc in tcs {
                guard let fn = tc["function"] as? [String: Any],
                      let name = fn["name"] as? String else { continue }
                let id = tc["id"] as? String ?? UUID().uuidString
                let args = fn["arguments"] as? String ?? "{}"
                reply.toolCalls.append(ToolCall(id: id, name: name, arguments: args))
            }
        }
        return reply
    }

    func openAIMessages(_ system: String, _ msgs: [ChatMessage], provider: Provider, hasTools: Bool) -> [[String: Any]] {
        var out: [[String: Any]] = []
        if !system.isEmpty { out.append(["role": "system", "content": system]) }
        for m in msgs {
            switch m.role {
            case .user, .system:
                if let img = m.imageData, m.role == .user {
                    let b64 = img.base64EncodedString()
                    var parts: [[String: Any]] = []
                    if !m.text.isEmpty {
                        parts.append(["type": "text", "text": m.text])
                    }
                    parts.append([
                        "type": "image_url",
                        "image_url": ["url": "data:image/jpeg;base64,\(b64)"]
                    ])
                    out.append(["role": "user", "content": parts])
                } else if let ft = m.fileText, m.role == .user {
                    let body = "\(m.text)\n\n[附件 \(m.fileName ?? "文件")]\n\(ft)"
                    out.append(["role": "user", "content": body])
                } else {
                    out.append(["role": "user", "content": m.text])
                }
            case .assistant:
                if !m.modelVisible { continue }
                var d: [String: Any] = ["role": "assistant", "content": m.text]
                // DeepSeek 历史中的思考字段必须与 assistant 平级，不能写进正文或工具消息。
                let sameModel = m.reasoningScope == provider.wireScope
                let legacy = m.reasoningScope == nil && provider.isDeepSeek
                let needReplay = hasTools || !m.toolCalls.isEmpty
                if needReplay && (sameModel || legacy), let rc = m.reasoning, !rc.isEmpty {
                    d["reasoning_content"] = rc
                } else if needReplay && provider.isDeepSeek {
                    // 旧存档及非思考模式没有原值，不编造模型输出。
                    d["reasoning_content"] = ""
                }
                if !m.toolCalls.isEmpty {
                    d["tool_calls"] = m.toolCalls.map {
                        ["id": $0.id, "type": "function",
                         "function": ["name": $0.name, "arguments": $0.arguments]]
                    }
                    if m.text.isEmpty { d["content"] = NSNull() }
                }
                out.append(d)
            case .tool:
                out.append(["role": "tool",
                            "tool_call_id": m.toolCallID ?? "",
                            "content": m.text])
            }
        }
        return out
    }

    // MARK: Anthropic

    private func anthropic(_ p: Provider, _ key: String, _ system: String,
                           _ msgs: [ChatMessage], _ tools: [ToolSpec]) async throws -> LLMReply {
        guard let url = LLMService.anthropicEndpoint(p.baseURL) else {
            throw LLMError.badURL
        }

        let sys = (p.systemOverride?.isEmpty == false) ? p.systemOverride! : system
        var body: [String: Any] = [
            "model": p.model,
            "max_tokens": p.maxTokens ?? 4096,
            "messages": anthropicMessages(msgs)
        ]
        if !sys.isEmpty { body["system"] = sys }
        if let t = p.temperature { body["temperature"] = t }
        if let tp = p.topP { body["top_p"] = tp }
        if let b = p.thinkingBudget, b >= 1024 {
            body["thinking"] = ["type": "enabled", "budget_tokens": b]
            let mt = (body["max_tokens"] as? Int) ?? 4096
            if mt <= b { body["max_tokens"] = b + 1024 }
        }
        Self.mergeExtra(&body, p.extraBody)
        if !tools.isEmpty {
            body["tools"] = tools.map {
                ["name": $0.name, "description": $0.description, "input_schema": schema($0)]
            }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        Self.applyHeaders(&req, p.extraHeaders)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        try checkHTTP(resp, data)

        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = obj["content"] as? [[String: Any]] else {
            throw LLMError.decode(String(data: data.prefix(300), encoding: .utf8) ?? "")
        }

        var reply = LLMReply()
        if let u = obj["usage"] as? [String: Any] {
            reply.usage = Usage(
                prompt: (u["input_tokens"] as? Int) ?? 0,
                completion: (u["output_tokens"] as? Int) ?? 0,
                cached: (u["cache_read_input_tokens"] as? Int) ?? 0)
        }
        for b in blocks {
            switch b["type"] as? String {
            case "text":
                reply.text += (b["text"] as? String ?? "")
            case "thinking":
                reply.reasoning += (b["thinking"] as? String ?? "")
            case "tool_use":
                guard let name = b["name"] as? String else { continue }
                let id = b["id"] as? String ?? UUID().uuidString
                let input = b["input"] ?? [:]
                let args = (try? JSONSerialization.data(withJSONObject: input))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                reply.toolCalls.append(ToolCall(id: id, name: name, arguments: args))
            default: break
            }
        }
        return reply
    }

    private func anthropicMessages(_ msgs: [ChatMessage]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for m in msgs {
            switch m.role {
            case .user, .system:
                if let img = m.imageData, m.role == .user {
                    var parts: [[String: Any]] = []
                    if !m.text.isEmpty {
                        parts.append(["type": "text", "text": m.text])
                    }
                    parts.append([
                        "type": "image",
                        "source": [
                            "type": "base64",
                            "media_type": "image/jpeg",
                            "data": img.base64EncodedString()
                        ]
                    ])
                    out.append(["role": "user", "content": parts])
                } else if let ft = m.fileText, m.role == .user {
                    let body = "\(m.text)\n\n[附件 \(m.fileName ?? "文件")]\n\(ft)"
                    out.append(["role": "user", "content": body])
                } else {
                    out.append(["role": "user", "content": m.text])
                }
            case .assistant:
                var parts: [[String: Any]] = []
                if !m.text.isEmpty { parts.append(["type": "text", "text": m.text]) }
                for tc in m.toolCalls {
                    let input = (try? JSONSerialization.jsonObject(
                        with: Data(tc.arguments.utf8))) ?? [:]
                    parts.append(["type": "tool_use", "id": tc.id,
                                  "name": tc.name, "input": input])
                }
                if parts.isEmpty { parts = [["type": "text", "text": " "]] }
                out.append(["role": "assistant", "content": parts])
            case .tool:
                out.append(["role": "user", "content": [
                    ["type": "tool_result",
                     "tool_use_id": m.toolCallID ?? "",
                     "content": m.text]
                ]])
            }
        }
        return out
    }

    // MARK: Gemini

    private func gemini(_ p: Provider, _ key: String, _ system: String,
                        _ msgs: [ChatMessage], _ tools: [ToolSpec]) async throws -> LLMReply {
        guard let url = LLMService.geminiEndpoint(p.baseURL, p.model, key) else {
            throw LLMError.badURL
        }

        let sys = (p.systemOverride?.isEmpty == false) ? p.systemOverride! : system
        var body: [String: Any] = ["contents": geminiContents(msgs)]
        if !sys.isEmpty {
            body["systemInstruction"] = ["parts": [["text": sys]]]
        }
        var gen: [String: Any] = [:]
        if let t = p.temperature { gen["temperature"] = t }
        if let tp = p.topP { gen["topP"] = tp }
        if let mt = p.maxTokens { gen["maxOutputTokens"] = mt }
        if let b = p.thinkingBudget { gen["thinkingConfig"] = ["thinkingBudget": b] }
        if !gen.isEmpty { body["generationConfig"] = gen }
        Self.mergeExtra(&body, p.extraBody)
        if !tools.isEmpty {
            body["tools"] = [["functionDeclarations": tools.map {
                ["name": $0.name, "description": $0.description, "parameters": schema($0)]
            }]]
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        Self.applyHeaders(&req, p.extraHeaders)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        try checkHTTP(resp, data)

        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cands = obj["candidates"] as? [[String: Any]],
              let content = cands.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw LLMError.decode(String(data: data.prefix(300), encoding: .utf8) ?? "")
        }

        var reply = LLMReply()
        if let u = obj["usageMetadata"] as? [String: Any] {
            reply.usage = Usage(
                prompt: (u["promptTokenCount"] as? Int) ?? 0,
                completion: (u["candidatesTokenCount"] as? Int) ?? 0,
                cached: (u["cachedContentTokenCount"] as? Int) ?? 0)
        }
        for part in parts {
            if let t = part["text"] as? String {
                if (part["thought"] as? Bool) == true {
                    reply.reasoning += t
                } else {
                    reply.text += t
                }
            }
            if let fc = part["functionCall"] as? [String: Any],
               let name = fc["name"] as? String {
                let args = (try? JSONSerialization.data(withJSONObject: fc["args"] ?? [:]))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                reply.toolCalls.append(ToolCall(id: UUID().uuidString,
                                                name: name, arguments: args))
            }
        }
        return reply
    }

    private func geminiContents(_ msgs: [ChatMessage]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for m in msgs {
            switch m.role {
            case .user, .system:
                if let img = m.imageData, m.role == .user {
                    var parts: [[String: Any]] = []
                    if !m.text.isEmpty {
                        parts.append(["text": m.text])
                    }
                    parts.append([
                        "inline_data": [
                            "mime_type": "image/jpeg",
                            "data": img.base64EncodedString()
                        ]
                    ])
                    out.append(["role": "user", "parts": parts])
                } else if let ft = m.fileText, m.role == .user {
                    let body = "\(m.text)\n\n[附件 \(m.fileName ?? "文件")]\n\(ft)"
                    out.append(["role": "user", "parts": [["text": body]]])
                } else {
                    out.append(["role": "user", "parts": [["text": m.text]]])
                }
            case .assistant:
                var parts: [[String: Any]] = []
                if !m.text.isEmpty { parts.append(["text": m.text]) }
                for tc in m.toolCalls {
                    let args = (try? JSONSerialization.jsonObject(
                        with: Data(tc.arguments.utf8))) ?? [:]
                    parts.append(["functionCall": ["name": tc.name, "args": args]])
                }
                if parts.isEmpty { parts = [["text": " "]] }
                out.append(["role": "model", "parts": parts])
            case .tool:
                let obj = (try? JSONSerialization.jsonObject(
                    with: Data(m.text.utf8))) ?? ["result": m.text]
                out.append(["role": "user", "parts": [
                    ["functionResponse": ["name": m.toolName ?? "tool",
                                          "response": ["result": obj]]]
                ]])
            }
        }
        return out
    }

    // MARK: 余额（DeepSeek）

    func deepseekBalance(key: String, baseURL: String) async throws -> BalanceResult {
        guard !key.isEmpty else { throw LLMError.noKey }
        guard let url = LLMService.balanceEndpoint(baseURL) else {
            throw LLMError.badURL
        }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        try checkHTTP(resp, data)

        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.decode("非 JSON")
        }
        let avail = obj["is_available"] as? Bool ?? false
        var infos: [BalanceInfo] = []
        for b in (obj["balance_infos"] as? [[String: Any]] ?? []) {
            infos.append(BalanceInfo(
                currency: b["currency"] as? String ?? "?",
                total:    b["total_balance"] as? String ?? "-",
                granted:  b["granted_balance"] as? String ?? "-",
                toppedUp: b["topped_up_balance"] as? String ?? "-"))
        }
        return BalanceResult(available: avail, infos: infos)
    }

    // MARK: 参数合并

    static func applyCommon(_ body: inout [String: Any], _ p: Provider) {
        if let t = p.temperature { body["temperature"] = t }
        if let tp = p.topP { body["top_p"] = tp }
        if let mt = p.maxTokens { body["max_tokens"] = mt }
        if let re = p.reasoningEffort, !re.isEmpty, re != "none" {
            body["reasoning_effort"] = re
        }
        mergeExtra(&body, p.extraBody)
    }

    static func mergeExtra(_ body: inout [String: Any], _ json: String?) {
        guard let j = json, !j.isEmpty,
              let d = j.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { return }
        for (k, v) in obj { body[k] = v }
    }

    static func applyHeaders(_ req: inout URLRequest, _ json: String?) {
        guard let j = json, !j.isEmpty,
              let d = j.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: String]
        else { return }
        for (k, v) in obj { req.setValue(v, forHTTPHeaderField: k) }
    }

    static func parseOpenAIUsage(_ u: [String: Any]) -> Usage {
        var cached = 0
        // OpenAI / 兼容层
        if let det = u["prompt_tokens_details"] as? [String: Any],
           let c = det["cached_tokens"] as? Int { cached = c }
        // DeepSeek 用自己的字段名
        if cached == 0, let c = u["prompt_cache_hit_tokens"] as? Int { cached = c }

        var prompt = (u["prompt_tokens"] as? Int) ?? 0
        // DeepSeek 有时把命中/未命中分开给
        if prompt == 0 {
            let hit = (u["prompt_cache_hit_tokens"] as? Int) ?? 0
            let miss = (u["prompt_cache_miss_tokens"] as? Int) ?? 0
            prompt = hit + miss
        }
        return Usage(prompt: prompt,
                     completion: (u["completion_tokens"] as? Int) ?? 0,
                     cached: cached)
    }

    // MARK: 端点构造（统一处理 /v1 与完整 URL）

    private static func trim(_ s: String) -> String {
        var b = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        return b
    }

    static func openAIEndpoint(_ raw: String) -> URL? {
        let b = trim(raw)
        guard !b.isEmpty else { return nil }
        if b.hasSuffix("/chat/completions") { return URL(string: b) }
        if b.hasSuffix("/v1") || b.contains("/v1/") {
            return URL(string: b + "/chat/completions")
        }
        return URL(string: b + "/v1/chat/completions")
    }

    static func openAIModelsEndpoint(_ raw: String) -> URL? {
        let b = trim(raw)
        guard !b.isEmpty else { return nil }
        if b.hasSuffix("/models") { return URL(string: b) }
        if b.hasSuffix("/v1") || b.contains("/v1/") {
            return URL(string: b + "/models")
        }
        return URL(string: b + "/v1/models")
    }

    static func anthropicEndpoint(_ raw: String) -> URL? {
        var b = trim(raw)
        guard !b.isEmpty else { return nil }
        if b.hasSuffix("/messages") { return URL(string: b) }
        if b.hasSuffix("/v1") { b.removeLast(3) }
        return URL(string: b + "/v1/messages")
    }

    static func anthropicModelsEndpoint(_ raw: String) -> URL? {
        var b = trim(raw)
        guard !b.isEmpty else { return nil }
        if b.hasSuffix("/v1") { b.removeLast(3) }
        return URL(string: b + "/v1/models?limit=100")
    }

    static func geminiEndpoint(_ raw: String, _ model: String, _ key: String) -> URL? {
        var b = trim(raw)
        guard !b.isEmpty else { return nil }
        if b.hasSuffix("/v1beta") { b.removeLast(7) }
        let m = model.replacingOccurrences(of: "models/", with: "")
        return URL(string: "\(b)/v1beta/models/\(m):generateContent?key=\(key)")
    }

    static func geminiModelsEndpoint(_ raw: String, _ key: String) -> URL? {
        var b = trim(raw)
        guard !b.isEmpty else { return nil }
        if b.hasSuffix("/v1beta") { b.removeLast(7) }
        return URL(string: "\(b)/v1beta/models?key=\(key)&pageSize=200")
    }

    static func balanceEndpoint(_ raw: String) -> URL? {
        var b = trim(raw)
        guard !b.isEmpty else { return nil }
        if b.hasSuffix("/v1") { b.removeLast(3) }
        return URL(string: b + "/user/balance")
    }

    // MARK: 拉取可用模型

    func fetchModels(provider: Provider, key: String) async throws -> [String] {
        guard !key.isEmpty else { throw LLMError.noKey }

        switch provider.kind {
        case .openAI:
            guard let u = Self.openAIModelsEndpoint(provider.baseURL) else {
                throw LLMError.badURL
            }
            var r = URLRequest(url: u)
            r.timeoutInterval = 25
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (d, resp) = try await session.data(for: r)
            try checkHTTP(resp, d)
            guard let obj = try JSONSerialization.jsonObject(with: d) as? [String: Any]
            else { throw LLMError.decode("models 非 JSON") }
            let arr = (obj["data"] as? [[String: Any]])
                ?? (obj["models"] as? [[String: Any]]) ?? []
            let ids = arr.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
            if ids.isEmpty {
                throw LLMError.decode("返回里没有模型字段")
            }
            return ids.sorted()

        case .anthropic:
            guard let u = Self.anthropicModelsEndpoint(provider.baseURL) else {
                throw LLMError.badURL
            }
            var r = URLRequest(url: u)
            r.timeoutInterval = 25
            r.setValue(key, forHTTPHeaderField: "x-api-key")
            r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let (d, resp) = try await session.data(for: r)
            try checkHTTP(resp, d)
            guard let obj = try JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let arr = obj["data"] as? [[String: Any]] else {
                throw LLMError.decode("models 结构异常")
            }
            return arr.compactMap { $0["id"] as? String }.sorted()

        case .gemini:
            guard let u = Self.geminiModelsEndpoint(provider.baseURL, key) else {
                throw LLMError.badURL
            }
            var r = URLRequest(url: u)
            r.timeoutInterval = 25
            let (d, resp) = try await session.data(for: r)
            try checkHTTP(resp, d)
            guard let obj = try JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let arr = obj["models"] as? [[String: Any]] else {
                throw LLMError.decode("models 结构异常")
            }
            return arr.compactMap { ($0["name"] as? String)?
                .replacingOccurrences(of: "models/", with: "") }
                .filter { !$0.contains("embedding") }
                .sorted()
        }
    }

    // MARK: 工具

    private func checkHTTP(_ resp: URLResponse, _ data: Data) throws {
        guard let h = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(h.statusCode) else {
            let s = String(data: data.prefix(400), encoding: .utf8) ?? ""
            throw LLMError.http(h.statusCode, s)
        }
    }
}
