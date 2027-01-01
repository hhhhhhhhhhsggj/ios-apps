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
    var effortNotice: String? = nil
}

enum LLMError: LocalizedError {
    case noKey, badURL, http(Int, String), decode(String)
    /// 图片要发给不接收图片的模型/协议时明确报错，不静默丢弃、不用文字假装看过
    case unsupportedImage(String)
    var errorDescription: String? {
        switch self {
        case .noKey:            return "未填写 API Key"
        case .badURL:           return "Base URL 无效"
        case .http(let c, let s): return "HTTP \(c): \(s)"
        case .decode(let s):    return "解析失败: \(s)"
        case .unsupportedImage(let s): return s
        }
    }
}

actor LLMService {
    static let shared = LLMService()

    #if canImport(UIKit)
    var session:URLSession {LumoNetworkPolicy.session(scope:"models")}
    #else
    let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 180
        c.timeoutIntervalForResource = 1800
        return URLSession(configuration: c)
    }()
    #endif

    // MARK: 入口

    func chat(provider: Provider, key: String,
              system: String,
              messages: [ChatMessage],
              tools: [ToolSpec]) async throws -> LLMReply {

        #if canImport(UIKit)
        if provider.kind == .localGGUF {
            let localMessages = Self.sanitize(messages.filter { $0.modelVisible })
            try Self.ensureImagesDeliverable(localMessages, provider: provider)
            return try await localGGUF(provider: provider, system: system, messages: localMessages, tools: tools)
        }
        #endif
        guard !key.isEmpty else { throw LLMError.noKey }

        let messages = Self.sanitize(messages.filter { $0.modelVisible })
        let provider = Self.applyDevOverrides(provider)
        // 校验发送策略，不根据模型名猜测其输入能力。
        try Self.ensureImagesDeliverable(messages, provider: provider)
        switch provider.kind {
        case .openAI:
            #if canImport(UIKit)
            return try await withEffortPolicy(provider) { configured in
                try await self.openAI(configured, key, system, messages, tools)
            }
            #else
            return try await openAI(provider, key, system, messages, tools)
            #endif
        case .anthropic: return try await anthropic(provider, key, system, messages, tools)
        case .gemini:    return try await gemini(provider, key, system, messages, tools)
        #if canImport(UIKit)
        case .localGGUF: return try await localGGUF(provider: provider, system: system, messages: messages, tools: tools)
        #else
        case .localGGUF: throw LLMError.decode("本地 GGUF 仅在 iOS App 目标可用")
        #endif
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

    // MARK: 图片与附件（各协议共用）

    /// 一条用户消息拆出来的有序内容块。文字、图片、文件附件各自独立，
    /// 任何一项都不会把另一项挤掉（截图 + 附件的组合以前会丢文件）。
    enum UserPiece: Equatable {
        case text(String)
        case image(Data, String)   // 原始数据 + 真实 MIME
    }

    /// 按文件头判断图片真实格式：App 自己压的是 JPEG，但分享/文件导入可能是 PNG / HEIC。
    static func imageFormat(of data: Data) -> String? {
        guard data.count > 12 else { return nil }
        let b = [UInt8](data.prefix(12))
        if b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return "image/jpeg" }
        if b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return "image/png" }
        if b[0] == 0x47, b[1] == 0x49, b[2] == 0x46, b[3] == 0x38 { return "image/gif" }
        if b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return "image/webp" }
        if b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 {
            let brand = String(bytes: b[8..<12], encoding: .ascii)?.lowercased() ?? ""
            if ["heic", "heix", "hevc", "hevx", "heim", "heis"].contains(brand) { return "image/heic" }
            if ["mif1", "msf1", "heif"].contains(brand) { return "image/heif" }
        }
        return nil
    }

    /// 该服务商协议真正接受的图片 MIME。
    static func imageMimeSupported(_ mime: String, provider: Provider) -> Bool {
        switch provider.kind {
        case .openAI:    return ["image/jpeg", "image/png", "image/webp", "image/gif"].contains(mime)
        case .anthropic: return ["image/jpeg", "image/png", "image/gif", "image/webp"].contains(mime)
        case .gemini:    return ["image/jpeg", "image/png", "image/webp", "image/heic", "image/heif"].contains(mime)
        case .localGGUF: return false
        }
    }

    /// 这是发送策略，不是能力声明。代理模型别名常常与上游名称不同。
    static func visionKey(_ p: Provider) -> String {
        let model = p.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return "vision.input.v2." + p.id.uuidString + "." + p.kind.rawValue + "." + Data(model.utf8).base64EncodedString()
    }

    static func visionSupport(for provider: Provider) -> Bool {
        let defaults = UserDefaults.standard
        if let value = defaults.object(forKey: visionKey(provider)) as? Bool { return value }
        return defaults.string(forKey: "llm.visionMode") != "off"
    }

    /// 文件附件文字：名称 + 原文，原样送进上下文。
    static func attachmentBlock(_ m: ChatMessage) -> String? {
        guard let ft = m.fileText, !ft.isEmpty else { return nil }
        let raw = m.fileName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "[附件 \(raw.isEmpty ? "文件" : raw)]\n\(ft)"
    }

    /// 把一条用户/系统消息拆成文字、图片、文件附件三部分（顺序：正文 → 图片 → 附件）。
    /// 历史里的图片如果当前模型/协议收不了，就留下明确的未发送说明，不伪造观看结果。
    static func userPieces(_ m: ChatMessage, provider p: Provider) -> [UserPiece] {
        var out: [UserPiece] = []
        if !m.text.isEmpty { out.append(.text(m.text)) }

        if m.role == .user, let data = m.imageData, !data.isEmpty {
            let mime = imageFormat(of: data)
            let vision = visionSupport(for: p)
            if vision, let mime, imageMimeSupported(mime, provider: p) {
                out.append(.image(data, mime))
            } else {
                let why: String
                if !vision {
                    why = "此模型的图片发送已关闭"
                } else if let mime {
                    why = "\(p.name.isEmpty ? "当前服务商" : p.name) 不支持 \(mime)"
                } else {
                    why = "图片格式无法识别，请转成 JPEG 或 PNG"
                }
                out.append(.text("[图片附件：\(why)，本次未发送给模型]"))
            }
        }

        if m.role == .user, let block = attachmentBlock(m) {
            out.append(.text(block))
        }

        if out.isEmpty { out.append(.text(m.text)) }
        return out
    }

    /// 本轮图片先校验开关及格式，是否支持识图由实际接口决定。
    static func ensureImagesDeliverable(_ msgs: [ChatMessage], provider: Provider) throws {
        guard let last = msgs.last(where: { $0.role == .user }) else { return }
        guard let data = last.imageData, !data.isEmpty else { return }
        guard visionSupport(for: provider) else {
            throw LLMError.unsupportedImage("已关闭「\(provider.model)」的图片发送。请在模型参数中打开“发送图片”再试；此次未向服务商发送图片。")
        }
        guard let mime = imageFormat(of: data) else {
            throw LLMError.unsupportedImage("这张图片的格式无法识别，未发送给模型。请转成 JPEG 或 PNG 后重试。")
        }
        guard imageMimeSupported(mime, provider: provider) else {
            let allow = provider.kind == .gemini ? "JPEG / PNG / WebP / HEIC" : "JPEG / PNG / WebP / GIF"
            throw LLMError.unsupportedImage("「\(provider.name)」不支持 \(mime) 图片，未发送给模型。请转成 \(allow) 后重试。")
        }
    }

    /// 工具参数 JSON → 对象。畸形参数不编造内容，给出空对象让服务端决定。
    static func jsonObject(_ raw: String) -> [String: Any] {
        guard let d = raw.data(using: .utf8),
              let v = try? JSONSerialization.jsonObject(with: d),
              let o = v as? [String: Any] else { return [:] }
        return o
    }

    /// Gemini functionResponse 的 response 字段必须是对象。
    static func geminiResponse(_ text: String) -> Any {
        if let d = text.data(using: .utf8),
           let v = try? JSONSerialization.jsonObject(with: d) {
            return v
        }
        return ["result": text]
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

        #if canImport(UIKit)
        try LumoAgentPolicy.requireNetwork()
        #endif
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
                // 文字、截图、文件附件一起序列化：以前有图片时附件会被整段挤掉。
                let pieces = Self.userPieces(m, provider: provider)
                let hasImage = pieces.contains {
                    if case .image(_, _) = $0 { return true }
                    return false
                }
                if hasImage {
                    var parts: [[String: Any]] = []
                    for piece in pieces {
                        switch piece {
                        case .text(let t):
                            if !t.isEmpty { parts.append(["type": "text", "text": t]) }
                        case .image(let data, let mime):
                            parts.append([
                                "type": "image_url",
                                "image_url": ["url": "data:\(mime);base64,\(data.base64EncodedString())"]
                            ])
                        }
                    }
                    out.append(["role": "user", "content": parts])
                } else {
                    let body = pieces.reduce(into: "") { acc, piece in
                        guard case .text(let t) = piece, !t.isEmpty else { return }
                        acc += acc.isEmpty ? t : "\n\n" + t
                    }
                    out.append(["role": "user", "content": body.isEmpty ? m.text : body])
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
            "messages": anthropicMessages(msgs, provider: p)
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

        #if canImport(UIKit)
        try LumoAgentPolicy.requireNetwork()
        #endif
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

    /// 相邻同角色消息合并成一条：Anthropic 要求 user / assistant 严格交替，
    /// 且并行工具调用的多条 tool_result 必须在同一条 user 消息里。
    static func anthropicAppend(_ out: inout [[String: Any]], role: String,
                                blocks: [[String: Any]]) {
        guard !blocks.isEmpty else { return }
        if let last = out.last, (last["role"] as? String) == role,
           var content = last["content"] as? [[String: Any]] {
            content.append(contentsOf: blocks)
            out[out.count - 1] = ["role": role, "content": content]
            return
        }
        out.append(["role": role, "content": blocks])
    }

    func anthropicMessages(_ msgs: [ChatMessage], provider: Provider) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for m in msgs {
            switch m.role {
            case .user, .system:
                var blocks: [[String: Any]] = []
                for piece in Self.userPieces(m, provider: provider) {
                    switch piece {
                    case .text(let t):
                        if !t.isEmpty { blocks.append(["type": "text", "text": t]) }
                    case .image(let data, let mime):
                        blocks.append([
                            "type": "image",
                            "source": [
                                "type": "base64",
                                "media_type": mime,
                                "data": data.base64EncodedString()
                            ]
                        ])
                    }
                }
                if blocks.isEmpty { blocks = [["type": "text", "text": " "]] }
                Self.anthropicAppend(&out, role: "user", blocks: blocks)
            case .assistant:
                var parts: [[String: Any]] = []
                if !m.text.isEmpty { parts.append(["type": "text", "text": m.text]) }
                for tc in m.toolCalls {
                    let input = Self.jsonObject(tc.arguments)
                    parts.append(["type": "tool_use", "id": tc.id,
                                  "name": tc.name, "input": input])
                }
                if parts.isEmpty { parts = [["type": "text", "text": " "]] }
                Self.anthropicAppend(&out, role: "assistant", blocks: parts)
            case .tool:
                let result = m.text.isEmpty ? "（工具没有返回文本）" : m.text
                Self.anthropicAppend(&out, role: "user", blocks: [[
                    "type": "tool_result",
                    "tool_use_id": m.toolCallID ?? "",
                    "content": result
                ]])
            }
        }
        // Anthropic 要求第一条消息必须是 user
        if let first = out.first, (first["role"] as? String) == "assistant" {
            out.insert(["role": "user", "content": [["type": "text", "text": "(对话继续)"]]],
                       at: 0)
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
        var body: [String: Any] = ["contents": geminiContents(msgs, provider: p)]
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

        #if canImport(UIKit)
        try LumoAgentPolicy.requireNetwork()
        #endif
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

    /// Gemini 同样要求 user / model 交替：连续同角色必须合并 parts，
    /// 并行工具调用的 functionResponse 与后续用户文字放进同一个 user 轮次。
    static func geminiAppend(_ out: inout [[String: Any]], role: String,
                             parts: [[String: Any]]) {
        guard !parts.isEmpty else { return }
        if let last = out.last, (last["role"] as? String) == role,
           var content = last["parts"] as? [[String: Any]] {
            content.append(contentsOf: parts)
            out[out.count - 1] = ["role": role, "parts": content]
            return
        }
        out.append(["role": role, "parts": parts])
    }

    func geminiContents(_ msgs: [ChatMessage], provider: Provider) -> [[String: Any]] {
        var out: [[String: Any]] = []
        // 工具调用 id → 函数名：functionResponse 必须带对应的函数名，不能一律写 "tool"
        var callNames: [String: String] = [:]
        for m in msgs {
            switch m.role {
            case .user, .system:
                var parts: [[String: Any]] = []
                for piece in Self.userPieces(m, provider: provider) {
                    switch piece {
                    case .text(let t):
                        if !t.isEmpty { parts.append(["text": t]) }
                    case .image(let data, let mime):
                        parts.append([
                            "inline_data": [
                                "mime_type": mime,
                                "data": data.base64EncodedString()
                            ]
                        ])
                    }
                }
                if parts.isEmpty { parts = [["text": " "]] }
                Self.geminiAppend(&out, role: "user", parts: parts)
            case .assistant:
                var parts: [[String: Any]] = []
                callNames.removeAll()
                if !m.text.isEmpty { parts.append(["text": m.text]) }
                for tc in m.toolCalls {
                    let args = Self.jsonObject(tc.arguments)
                    parts.append(["functionCall": ["name": tc.name, "args": args]])
                    callNames[tc.id] = tc.name
                }
                if parts.isEmpty { parts = [["text": " "]] }
                Self.geminiAppend(&out, role: "model", parts: parts)
            case .tool:
                let explicit = m.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let mapped = m.toolCallID.flatMap { callNames[$0] } ?? ""
                let name = explicit.isEmpty ? (mapped.isEmpty ? "tool" : mapped) : explicit
                Self.geminiAppend(&out, role: "user", parts: [[
                    "functionResponse": ["name": name,
                                         "response": ["result": Self.geminiResponse(m.text)]]
                ]])
            }
        }
        // Gemini 要求首轮是 user
        if let first = out.first, (first["role"] as? String) == "model" {
            out.insert(["role": "user", "parts": [["text": "(对话继续)"]]], at: 0)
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
        #if canImport(UIKit)
        try LumoAgentPolicy.requireNetwork()
        #endif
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
        if let re = p.reasoningEffort, !re.isEmpty, re != "default" {
            // 自定义词也原样传给兼容网关；关闭由网关能力决定，不能悄悄改成另一个强度。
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

    // MARK: 本地 GGUF 统一路由

    func localPrompt(system: String, messages: [ChatMessage], tools: [ToolSpec], contextLimit: Int = 2048) -> String {
        // GGUF 手机上下文小：system/tool definitions/历史都需从预算反推，不可拿云模型完整 prompt。
        let cap = max(512, contextLimit)
        let inputBudget = max(160, Int(Double(cap) * 0.30))
        let sysBudget = max(72, min(140, inputBudget / 3))
        let compactSystem = String(system.prefix(sysBudget))
        let priority = ["fs_list", "fs_read", "fs_search", "fs_write", "console_exec", "python_exec", "js_eval", "web_search", "web_read", "browser_navigate", "browser_text"]
        let byName = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let maxTools = cap < 1800 ? 2 : 3
        let selected = priority.compactMap { byName[$0] }.prefix(maxTools)
        let toolText = selected.map { tool in
            let keys = tool.parameters.keys.sorted().joined(separator: ",")
            return "- \(tool.name)(\(keys)): \(String(tool.description.prefix(54)))"
        }.joined(separator: "\n")
        let header = "[系统]\n\(compactSystem)\n[工具]\n\(toolText)\n调用工具仅输出 JSON {\"tool\":\"名\",\"arguments\":{}}。\n\n"
        var recent = Self.sanitize(messages.filter { $0.modelVisible }).suffix(6)
        func render(_ history: ArraySlice<ChatMessage>) -> String {
            header + history.map { message in
                let role = message.role == .user ? "用户" : message.role == .assistant ? "助手" : message.role == .tool ? "工具" : "系统"
                let bodyText = [message.text,
                                Self.attachmentBlock(message) ?? "",
                                message.role == .user && message.imageData != nil ? "[图片附件：此 GGUF 路由当前不支持图片输入。]" : ""]
                    .filter { !$0.isEmpty }.joined(separator: "\n")
                return "[\(role)]\n\(String(bodyText.suffix(500)))"
            }.joined(separator: "\n")
        }
        var prompt = render(recent)
        // Estimate 按 CJK≈1、ASCII≈4；再留足真实 tokenizer 差异余量。
        while TokenEstimate.of(prompt) > inputBudget && recent.count > 1 {
            recent = recent.dropFirst()
            prompt = render(recent)
        }
        if TokenEstimate.of(prompt) > inputBudget {
            let charBudget = max(160, inputBudget * 2)
            prompt = String(prompt.suffix(charBudget))
        }
        return prompt
    }

    func localReply(_ output: String, tools: [ToolSpec]) -> LLMReply {
        var reply = LLMReply(); reply.text = output
        guard !tools.isEmpty else { return reply }
        let candidates = [output] + output.split(separator: "\n").map(String.init)
        var obj: [String: Any]?
        for candidate in candidates {
            guard let data = candidate.data(using: .utf8),
                  let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            obj = value; break
        }
        guard let obj,
              let name = (obj["tool"] as? String) ?? (obj["name"] as? String),
              tools.contains(where: { $0.name == name }) else { return reply }
        let args: String
        if let value = obj["arguments"] {
            args = (try? String(data: JSONSerialization.data(withJSONObject: value), encoding: .utf8)) ?? "{}"
        } else { args = "{}" }
        reply.text = ""
        reply.toolCalls = [ToolCall(id: UUID().uuidString, name: name, arguments: args)]
        return reply
    }

    #if canImport(UIKit)
    private func localGGUF(provider p: Provider, system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> LLMReply {
        guard let id = p.localModelID,
              let url = await MainActor.run(body: { LocalModelStore.shared.fileURL(for: id) }) else {
            throw GGUFError.modelMissing("未选择已安装的 GGUF 模型")
        }
        let contextLimit = await MainActor.run { GGUFEngine.shared.budget.maxContextTokens }
        let prompt = localPrompt(system: system, messages: messages, tools: tools, contextLimit: contextLimit)
        let output = try await GGUFEngine.shared.generate(model: url, prompt: prompt) { _ in }
        return localReply(output, tools: tools)
    }
    #endif

    // MARK: 拉取可用模型

    func fetchModels(provider: Provider, key: String) async throws -> [String] {
        #if canImport(UIKit)
        if provider.kind == .localGGUF {
            return await MainActor.run {
                LocalModelStore.shared.entries.compactMap { entry in
                    if case .installed = entry.status { return entry.title }
                    return nil
                }
            }
        }
        #endif
        guard !key.isEmpty else { throw LLMError.noKey }

        switch provider.kind {
        case .openAI:
            guard let u = Self.openAIModelsEndpoint(provider.baseURL) else {
                throw LLMError.badURL
            }
            var r = URLRequest(url: u)
            r.timeoutInterval = 25
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            #if canImport(UIKit)
            try LumoAgentPolicy.requireNetwork()
            #endif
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
            #if canImport(UIKit)
            try LumoAgentPolicy.requireNetwork()
            #endif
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
            #if canImport(UIKit)
            try LumoAgentPolicy.requireNetwork()
            #endif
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
        #if canImport(UIKit)
        case .localGGUF:
            return await MainActor.run {
                LocalModelStore.shared.entries.compactMap { entry in
                    if case .installed = entry.status { return entry.title }
                    return nil
                }
            }
        #else
        case .localGGUF:
            return []
        #endif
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
