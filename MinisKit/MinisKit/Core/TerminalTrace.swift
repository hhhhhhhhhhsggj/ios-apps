import Foundation

// MARK: - 实时通道键

/// 请求作用域的实时通道键：`owner` 是发起调用的 assistant 消息 ID，`call` 是工具调用 ID。
///
/// `key` 是 TaskLocal：`ToolBatch.run` 在执行每个调用前用 `LiveTraceScope.$key.withValue(...)` 设好，
/// 工具实现（iSH Linux、Python…）读取它，把真实输出片段追加到 `TerminalFeed`。
/// 这里只保留键的规则，不建独立历史库，也绝不重放任何命令。
enum LiveTraceScope {
    @TaskLocal static var key: String? = nil
    static func key(_ owner: UUID, _ call: String) -> String { owner.uuidString + ":" + call }
}

// MARK: - 一条工具记录

/// 当前对话里一条工具调用的只读投影。只为展示，不会为了"预览"去执行命令。
struct TerminalTrace: Identifiable, Equatable {
    enum Phase: String { case running = "执行中", done = "已返回", failed = "失败", interrupted = "已中断" }

    let id: String
    let name: String
    let request: String
    let result: String
    let phase: Phase
    let elapsed: Int?
    let owner: UUID
    let callID: String

    // MARK: 分类

    /// 终端类工具：小窗默认只跟这些
    var terminal: Bool { Self.executables.contains(name) }

    /// 私有工具：结果不进缩略图，历史里默认只显示占位说明
    var secret: Bool { Self.isPrivate(name) }

    /// 终端类工具名。`linux_exec` 是 iSH 里的真实 Alpine Linux；`console_exec` 仍是 App 内置终端。
    static let executables: Set<String> = ["linux_exec", "guestkit_exec", "console_exec", "python_exec", "js_eval", "script_run"]

    /// 明确按私有处理的工具：剪贴板读写、朗读（内容是用户隐私文本）
    static let privateTools: Set<String> = ["clipboard", "speak"]

    /// 名称里带这些片段的工具也按私有处理（以后新增的密钥/凭据类工具自动脱敏）
    static let privateHints: [String] = ["clipboard", "secret", "keychain", "password", "passwd", "credential", "private", "token"]

    static func isPrivate(_ name: String) -> Bool {
        if privateTools.contains(name) { return true }
        let lower = name.lowercased()
        return privateHints.contains { lower.contains($0) }
    }

    /// 引擎标识：linux_exec 是 iSH · Alpine Linux，console_exec 仍是内置终端
    var engine: String {
        switch name {
        case "linux_exec": return "iSH · Alpine Linux"
        case "guestkit_exec": return "GuestKit · ARM64 Linux"
        case "console_exec": return "内置终端"
        case "python_exec": return "Python · Pyodide"
        case "js_eval": return "JavaScriptCore"
        case "script_run": return "脚本"
        default: return title
        }
    }

    var title: String { Self.label(name) }

    /// 工具的中文名（不依赖 ToolGuide，Core 层保持 Foundation-only）
    static func label(_ name: String) -> String {
        switch name {
        case "linux_exec": return "运行 Linux 命令"
        case "guestkit_exec": return "运行 GuestKit 命令"
        case "console_exec": return "执行命令"
        case "python_exec": return "运行 Python"
        case "js_eval": return "执行 JavaScript"
        case "script_run": return "运行共享脚本"
        case "clipboard": return "读写剪贴板"
        case "speak": return "朗读文字"
        default: return name
        }
    }

    /// 与 `LiveTraceScope` + `TerminalFeed` 的实时尾巴对齐的键
    var key: String { LiveTraceScope.key(owner, callID) }

    // MARK: 展示 / 脱敏

    /// 去掉 ANSI（颜色、光标、OSC 标题/超链接）与不可见控制字符，统一换行。
    static func clean(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var s = text
        s = s.replacingOccurrences(of: "\r\n", with: "\n")
        s = s.replacingOccurrences(of: "\r", with: "\n")
        s = replace(s, #"\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)"#, "")     // OSC：标题、超链接
        s = replace(s, #"\x1B\[[0-9;?]*[ -/]*[@-~]"#, "")          // CSI：颜色、光标移动
        s = replace(s, #"\x1B."#, "")                               // 其它两字节 ESC 序列
        s = replace(s, #"[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]"#, "")   // 除 \n \t 外的控制字符
        return s
    }

    /// 默认脱敏规则。顺序：私钥块 → 已知前缀密钥 → Bearer → key=value → URL 口令 → 中文口令写法。
    private static let masks: [(String, String)] = [
        (#"(?s)(-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----).*?(-----END [A-Z0-9 ]*PRIVATE KEY-----)"#,
         "$1\n…已隐藏…\n$2"),
        (#"(?i)\bsk-(?:proj-|ant-)?[A-Za-z0-9_-]{12,}"#, "[已隐藏密钥]"),
        (#"(?i)\b(?:rk|pk)_(?:live|test)_[A-Za-z0-9]{10,}"#, "[已隐藏密钥]"),
        (#"\b(?:ghp|gho|ghu|ghs|ghr|glpat)_[A-Za-z0-9_-]{16,}"#, "[已隐藏密钥]"),
        (#"\bxox[baprs]-[A-Za-z0-9-]{10,}"#, "[已隐藏密钥]"),
        (#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#, "[已隐藏密钥]"),
        (#"(?i)\b(bearer|basic|token)\s+[A-Za-z0-9._~+/=-]{12,}"#, "$1 [已隐藏]"),
        (#"(?i)\b([a-z0-9_.-]*(?:api[_-]?key|access[_-]?key|secret[_-]?key|secret|token|password|passwd|pwd|authorization|cookie|credential)[a-z0-9_.-]*)(["']?\s*[:=]\s*["']?)([^\s"'`,;|&)]{4,})"#,
         "$1$2[已隐藏]"),
        (#"([a-zA-Z][a-zA-Z0-9+.-]*://[^\s/:@]+):([^\s/@]+)@"#, "$1:[已隐藏]@"),
        (#"(密码|口令|密钥|令牌)(\s*(?:是|为|[:：=])\s*)(\S{4,})"#, "$1$2[已隐藏]")
    ]

    /// 历史、缩略图、详情里默认使用的脱敏文本
    static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var s = text
        for (pattern, template) in masks { s = replace(s, pattern, template) }
        return s
    }

    private static func replace(_ text: String, _ pattern: String, _ template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    /// 首行非空内容（压缩空白，可截断）。只看开头一小段，避免对着超长输出反复做正则。
    static func firstLine(_ text: String, limit: Int = 120) -> String {
        let head = clean(String(text.prefix(4000)))
        for raw in head.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = collapse(String(raw))
            if line.isEmpty { continue }
            return line.count > limit ? String(line.prefix(limit)) + "…" : line
        }
        return ""
    }

    /// 单行摘要
    static func snippet(_ text: String, limit: Int = 160) -> String {
        firstLine(text, limit: limit)
    }

    /// 末尾若干行（每行按宽度截断），用于缩略图与小窗屏幕。输入应为已清洗/脱敏文本。
    static func tailLines(_ text: String, count: Int = 3, width: Int = 48) -> [String] {
        guard count > 0, width > 1, !text.isEmpty else { return [] }
        let lines = clean(text).split(separator: "\n", omittingEmptySubsequences: false)
        var out = [String]()
        for raw in lines {
            var line = raw.trimmingCharacters(in: .whitespaces)
            line = line.replacingOccurrences(of: "\t", with: "  ")
            if line.isEmpty { continue }
            if line.count > width { line = String(line.prefix(width - 1)) + "…" }
            out.append(line)
        }
        return Array(out.suffix(count))
    }

    private static func collapse(_ s: String) -> String {
        var out = ""
        var space = false
        for ch in s {
            if ch == " " || ch == "\t" {
                space = true
                continue
            }
            if space, !out.isEmpty { out.append(" ") }
            space = false
            out.append(ch)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    // MARK: 安全文本

    /// 原文（仅用于用户手动点"显示原文"）
    var cleanRequest: String { Self.clean(request) }
    var cleanResult: String { Self.clean(result) }

    /// 私有工具的结果占位说明：不进缩略图、不进历史摘要
    var secretNote: String { "（\(title) 的结果属私有内容，默认不进入小窗、缩略图与历史摘要）" }

    /// 可安全展示的请求（已脱敏）
    var safeRequest: String { Self.redact(cleanRequest) }

    /// 可安全展示的结果（私有工具只给占位说明）
    var safeResult: String { secret ? secretNote : Self.redact(cleanResult) }

    // MARK: 取自会话记录

    /// 从参数里取展示用的命令行/代码。只读参数，不执行。
    static func display(_ c: ToolCall) -> String {
        let obj = (try? JSONSerialization.jsonObject(with: Data(c.arguments.utf8))) as? [String: Any] ?? [:]
        func field(_ name: String) -> String { obj[name] as? String ?? "" }
        switch c.name {
        case "guestkit_exec":
            let dir = field("cwd").isEmpty ? "/root" : field("cwd")
            return "[\(dir)] $ " + field("command")
        case "linux_exec", "console_exec":
            let command = field("command")
            return command.isEmpty ? "$ " : "$ " + command
        case "python_exec":
            return field("path").isEmpty ? ">>> " + field("code") : "$ python " + field("path")
        case "js_eval":
            return "> " + field("code")
        case "script_run":
            return field("name").isEmpty ? "列出可用脚本" : "运行 · " + field("name")
        case "clipboard":
            // 剪贴板内容永不进小窗/缩略图：只写动作
            return field("action") == "write" ? "写入剪贴板（内容已折叠）" : "读取剪贴板（内容已折叠）"
        default:
            let detail = ["path", "repo", "name", "plugin", "query", "url"].map(field).first { !$0.isEmpty }
            return c.name + (detail.map { "  " + $0 } ?? "")
        }
    }

    /// 把会话消息投影成行：只读 `messages` + 运行检查点，不触发任何执行。
    static func rows(_ messages: [ChatMessage], point: RunCheckpoint?) -> [Self] {
        var rows = [Self]()
        for (index, msg) in messages.enumerated() where msg.role == .assistant && !msg.toolCalls.isEmpty {
            var results = [String: ChatMessage]()
            var next = index + 1
            while next < messages.count, messages[next].role == .tool {
                if let k = messages[next].toolCallID { results[k] = messages[next] }
                next += 1
            }
            for (slot, call) in msg.toolCalls.enumerated() {
                let receipt = results[call.id]
                let live = point?.messageID == msg.id && point?.isPaused == false && point?.pendingIDs.contains(call.id) == true
                guard receipt != nil || live else { continue }
                let text = receipt?.text ?? ""
                let phase: Phase
                if receipt == nil { phase = .running }
                else if text.hasPrefix("error: 未收到完成回执") || text.hasPrefix("error: 本次尚未执行") || text.hasPrefix("error: 已取消") { phase = .interrupted }
                else if text.lowercased().hasPrefix("error:") || text.contains("Traceback:") || text.contains("[失败分类]") { phase = .failed }
                else { phase = .done }
                rows.append(Self(id: msg.id.uuidString + ":" + String(slot),
                                 name: call.name,
                                 request: display(call),
                                 result: text,
                                 phase: phase,
                                 elapsed: receipt?.elapsedMS,
                                 owner: msg.id,
                                 callID: call.id))
            }
        }
        return rows
    }
}
