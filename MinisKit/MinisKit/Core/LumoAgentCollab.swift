import Foundation

/// 会话「脱敏摘要」与协作面板用到的纯读逻辑。
///
/// 约定（与 LumoWorkPlan 一致：本文件不做任何跨应用操作，也不联网）：
/// 1. 摘要只取用户与助手的可见正文：跳过工具调用/工具结果、本地注入消息与附件原文；
/// 2. 每一行都过一遍已有的 `TerminalTrace.redact`（令牌、密钥字面量脱敏），再做长度裁剪；
/// 3. 只在临时目录写一个新文件，文件名带随机后缀，不覆盖已有文件、不写 work/、不改会话；
/// 4. 只是生成文件，分享必须由用户在系统分享面板里自己选目标（多设备协作只走这一步手动动作）。
enum LumoAgentBrief {
    static let maxRows = 12
    static let maxRowChars = 240
    static let maxChars = 4000

    struct Row: Equatable {
        let speaker: String
        let text: String
    }

    /// 最近 N 条可见正文，按时间正序返回。
    static func rows(_ messages: [ChatMessage]) -> [Row] {
        var out: [Row] = []
        for message in messages.reversed() {
            guard message.role == .user || message.role == .assistant else { continue }
            guard message.localOrigin == nil else { continue }
            let clean = TerminalTrace.redact(message.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let clipped = clean.count > maxRowChars ? String(clean.prefix(maxRowChars)) + "…" : clean
            let speaker = message.role == .user ? "用户" : (message.speaker ?? "Lumo")
            out.append(Row(speaker: TerminalTrace.redact(speaker), text: clipped))
            if out.count >= maxRows { break }
        }
        return out.reversed()
    }

    /// 摘要正文：头部写清边界，正文每条一行，超长整体截断。
    static func text(title: String, messages: [ChatMessage]) -> String {
        let list = rows(messages)
        let safeTitle = TerminalTrace.redact(title).trimmingCharacters(in: .whitespacesAndNewlines)
        var body = "# " + (safeTitle.isEmpty ? "Lumo 会话摘要" : safeTitle) + "\n\n"
        body += "本摘要由 Lumo 在本机生成：只含最近 \(list.count) 条可见对话，已脱敏并按条截断；不含工具结果、附件原文、系统提示与任何密钥。分享前请自己再检查一遍。\n\n"
        for row in list { body += "- **\(row.speaker)**：\(row.text)\n" }
        if body.count > maxChars { body = String(body.prefix(maxChars)) + "\n…（摘要已截断）\n" }
        return body
    }

    /// 写入临时目录并返回分享用的文件 URL；没有可分享内容时抛错，不产生空文件。
    static func write(title: String, messages: [ChatMessage]) throws -> URL {
        guard !rows(messages).isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let name = "Lumo-Brief-" + UUID().uuidString.prefix(8) + ".md"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try text(title: title, messages: messages).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

/// 只读诊断行：全部来自已有的 `ToolAccess` / `ToolRounds` / `LumoDeviceCheck`，这里只负责排版。
enum LumoAgentCollab {
    struct Line: Identifiable, Equatable {
        let id: String
        let title: String
        let value: String
        let detail: String
    }

    static func policyLines(level: Int, rounds: Int) -> [Line] {
        let labels = ToolAccess.labels
        let permission = labels.indices.contains(level) ? labels[level] : "未知（\(level)）"
        return [
            Line(id: "perm", title: "工具执行权限", value: permission,
                 detail: "来自设置里已有的权限档位；这里不切换，也不会自动提升。"),
            Line(id: "rounds", title: "最大工具轮数", value: ToolRounds.label(rounds),
                 detail: "达到上限后不再下发工具；在「会话与模型」或编程页里修改。")
        ]
    }

    /// MCP 设备工具：只列出当前「已授权且可用」的工具名，顺序与 MCPServer 给客户端的一致。
    static func toolLines(_ tools: [String]) -> [Line] {
        tools.map { Line(id: "tool-" + $0, title: ToolGuide.title($0), value: $0, detail: "") }
    }
}
