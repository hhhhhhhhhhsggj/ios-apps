import Foundation

// MARK: - Provider

enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case openAI      // OpenAI 兼容：DeepSeek / Moonshot / 硅基流动 / 通义 / 本地 Ollama ...
    case anthropic   // Claude
    case gemini      // Google
    case localGGUF   // Lumo 内置 llama.cpp / GGUF，本机离线推理

    var id: String { rawValue }

    var label: String {
        switch self {
        case .openAI:    return "OpenAI 兼容"
        case .anthropic: return "Anthropic"
        case .gemini:    return "Google Gemini"
        case .localGGUF: return "本地 GGUF"
        }
    }
}

struct Provider: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: ProviderKind = .openAI
    var name: String = "OpenAI"
    var baseURL: String = "https://api.openai.com"
    var model: String = "gpt-4o-mini"
    /// 只存 Keychain 引用名，密钥本体不进 UserDefaults
    var keyRef: String = UUID().uuidString

    // 高级参数（nil = 用服务端默认）
    var temperature: Double? = nil
    var topP: Double? = nil
    var maxTokens: Int? = nil
    /// OpenAI 兼容接口的可选强度；ultra 与 xhigh 为不同的服务商值。
    var reasoningEffort: String? = nil
    /// 思考预算 tokens（Anthropic / Gemini）
    var thinkingBudget: Int? = nil
    /// 覆盖系统提示词
    var systemOverride: String? = nil
    /// 额外请求头，JSON 对象字符串
    var extraHeaders: String? = nil
    /// 额外请求体字段，JSON 对象字符串（会合并进 body）
    var extraBody: String? = nil
    /// 本地 GGUF 只保存 LocalModelStore 的稳定 id；不把绝对沙盒路径写进配置。
    var localModelID: String? = nil
    /// 从服务端拉取到的模型列表（用于切换）
    var models: [String] = []

    var wireScope: String { id.uuidString + ":" + (URL(string: baseURL)?.host?.lowercased() ?? "") + ":" + model }
    var isDeepSeek: Bool {
        model.lowercased().contains("deepseek") || URL(string: baseURL)?.host?.lowercased() == "api.deepseek.com"
    }

    static let presets: [Provider] = [
        Provider(kind: .openAI, name: "OpenAI",
                 baseURL: "https://api.openai.com", model: "gpt-4o-mini"),
        Provider(kind: .openAI, name: "DeepSeek",
                 baseURL: "https://api.deepseek.com", model: "deepseek-chat"),
        Provider(kind: .openAI, name: "Moonshot",
                 baseURL: "https://api.moonshot.cn/v1", model: "moonshot-v1-8k"),
        Provider(kind: .openAI, name: "硅基流动",
                 baseURL: "https://api.siliconflow.cn/v1", model: "Qwen/Qwen2.5-72B-Instruct"),
        Provider(kind: .openAI, name: "通义千问",
                 baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen-plus"),
        Provider(kind: .openAI, name: "本地 Ollama",
                 baseURL: "http://127.0.0.1:11434/v1", model: "llama3.1"),
        Provider(kind: .anthropic, name: "Claude",
                 baseURL: "https://api.anthropic.com", model: "claude-sonnet-4-20250514"),
        Provider(kind: .gemini, name: "Gemini",
                 baseURL: "https://generativelanguage.googleapis.com", model: "gemini-2.0-flash")
    ]
}

// MARK: - 消息

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable { case user, assistant, system, tool }
    var id = UUID()
    var role: Role
    var text: String = ""
    var toolCalls: [ToolCall] = []
    var toolName: String? = nil
    var toolCallID: String? = nil
    var elapsedMS: Int? = nil
    /// 用户附带的图片（已压缩的 JPEG）
    var imageData: Data? = nil
    /// 本地工具提示和手动插入内容不作为伪造的模型轮次发送。
    var localOrigin: String? = nil
    /// 限定兼容接口的回传范围，不跨服务商或模型复用。
    var reasoningScope: String? = nil
    var modelVisible: Bool { localOrigin == nil && !(role == .system && text == "已停止") }
    /// 服务端返回的 reasoning_content，工具循环按原值回传。
    var reasoning: String? = nil
    /// 发送时间（可选，兼容旧数据）
    var at: Date? = nil
    /// 用户附带的文本文件内容
    var fileText: String? = nil
    var fileName: String? = nil
    /// 群聊成员名称（普通对话留空，旧归档兼容）。
    var speaker: String? = nil

    static func local(_ text: String, origin: String) -> ChatMessage {
        var note = ChatMessage.assistant(text)
        note.localOrigin = origin
        note.at = Date()
        return note
    }

    static func user(_ t: String) -> ChatMessage { .init(role: .user, text: t) }
    static func assistant(_ t: String) -> ChatMessage { .init(role: .assistant, text: t) }
    static func system(_ t: String) -> ChatMessage { .init(role: .system, text: t) }
}

struct ToolCall: Identifiable, Equatable, Codable {
    var id: String
    var name: String
    /// 原始 JSON 字符串参数
    var arguments: String
}

// MARK: - 工具定义

struct ToolSpec: Identifiable {
    var id: String { name }
    var name: String
    var description: String
    /// JSON Schema 的 properties 片段（我们自己拼完整 schema）
    var parameters: [String: Any]
    var required: [String] = []
}

// MARK: - 余额

struct BalanceInfo: Identifiable {
    var id: String { currency }
    var currency: String
    var total: String
    var granted: String
    var toppedUp: String
}

struct BalanceResult {
    var available: Bool
    var infos: [BalanceInfo]
}

// MARK: - 容错编解码（新增字段不会让旧数据解码失败）

extension Provider {
    enum CodingKeys: String, CodingKey {
        case id, kind, name, baseURL, model, keyRef
        case temperature, topP, maxTokens, reasoningEffort, thinkingBudget
        case systemOverride, extraHeaders, extraBody, models, localModelID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(ProviderKind.self, forKey: .kind) ?? .openAI
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "OpenAI"
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL)
            ?? "https://api.openai.com"
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? "gpt-4o-mini"
        keyRef = try c.decodeIfPresent(String.self, forKey: .keyRef)
            ?? UUID().uuidString
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature)
        topP = try c.decodeIfPresent(Double.self, forKey: .topP)
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens)
        reasoningEffort = try c.decodeIfPresent(String.self, forKey: .reasoningEffort)
        thinkingBudget = try c.decodeIfPresent(Int.self, forKey: .thinkingBudget)
        systemOverride = try c.decodeIfPresent(String.self, forKey: .systemOverride)
        extraHeaders = try c.decodeIfPresent(String.self, forKey: .extraHeaders)
        extraBody = try c.decodeIfPresent(String.self, forKey: .extraBody)
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        localModelID = try c.decodeIfPresent(String.self, forKey: .localModelID)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(name, forKey: .name)
        try c.encode(baseURL, forKey: .baseURL)
        try c.encode(model, forKey: .model)
        try c.encode(keyRef, forKey: .keyRef)
        try c.encodeIfPresent(temperature, forKey: .temperature)
        try c.encodeIfPresent(topP, forKey: .topP)
        try c.encodeIfPresent(maxTokens, forKey: .maxTokens)
        try c.encodeIfPresent(reasoningEffort, forKey: .reasoningEffort)
        try c.encodeIfPresent(thinkingBudget, forKey: .thinkingBudget)
        try c.encodeIfPresent(systemOverride, forKey: .systemOverride)
        try c.encodeIfPresent(extraHeaders, forKey: .extraHeaders)
        try c.encodeIfPresent(extraBody, forKey: .extraBody)
        try c.encode(models, forKey: .models)
        try c.encodeIfPresent(localModelID, forKey: .localModelID)
    }
}

// MARK: - 常见模型建议

enum ModelSuggestions {
    static func forKind(_ k: ProviderKind, baseURL: String) -> [String] {
        let host = baseURL.lowercased()
        if host.contains("deepseek") {
            return ["deepseek-chat", "deepseek-reasoner"]
        }
        if host.contains("moonshot") {
            return ["moonshot-v1-8k", "moonshot-v1-32k", "kimi-k2"]
        }
        if host.contains("siliconflow") {
            return ["Qwen/Qwen2.5-72B-Instruct", "deepseek-ai/DeepSeek-V3"]
        }
        if host.contains("dashscope") {
            return ["qwen-plus", "qwen-max", "qwen-turbo"]
        }
        switch k {
        case .openAI:
            return ["gpt-4o-mini", "gpt-4o", "gpt-4.1", "o3-mini"]
        case .anthropic:
            return ["claude-sonnet-4-20250514", "claude-opus-4-20250514",
                    "claude-3-5-haiku-20241022"]
        case .gemini:
            return ["gemini-2.0-flash", "gemini-2.5-pro", "gemini-1.5-flash"]
        case .localGGUF:
            return ["lumo-local"]
        }
    }
}

// MARK: - Token 估算

/// 粗略估算 token：中日韩字符按 1 个算，其余按 4 字符 1 个。
/// 不追求精确，只用来决定"该不该压缩了"。
enum TokenEstimate {
    static func of(_ s: String) -> Int {
        guard !s.isEmpty else { return 0 }
        var cjk = 0
        var other = 0
        for u in s.unicodeScalars {
            if u.value >= 0x2E80 { cjk += 1 } else { other += 1 }
        }
        return cjk + other / 4 + 1
    }

    static func of(_ msgs: [ChatMessage]) -> Int {
        var n = 0
        for m in msgs {
            n += of(m.text)
            if let r = m.reasoning { n += of(r) / 2 }
            if let f = m.fileText { n += of(f) }
            n += m.toolCalls.count * 25
            n += 8
        }
        return n
    }
}

// MARK: - 会话

struct Conversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String = "新对话"
    /// 置顶（可选，兼容旧数据）
    var pinned: Bool? = nil
    /// chat = 普通对话；code = 编程终端（分开存）
    var kind: String? = nil
    var checkpoint: RunCheckpoint? = nil
    var messages: [ChatMessage] = []
    var createdAt = Date()
    var updatedAt = Date()

    var isPinned: Bool { pinned ?? false }

    /// 首条用户消息作为标题
    var autoTitle: String {
        if let m = messages.first(where: { $0.role == .user }),
           !m.text.isEmpty {
            return String(m.text.prefix(18))
        }
        return "新对话"
    }

    var preview: String {
        guard let last = messages.last(where: { !$0.text.isEmpty }) else {
            return "空对话"
        }
        return String(last.text.prefix(40))
    }
}
