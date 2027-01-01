import Foundation

// MARK: - 子任务审计模型
//
// 这里只放纯 Foundation 的数据模型与判定逻辑，不依赖 SwiftUI / UIKit / ToolRunner，
// 因此可以和 Tests/Agents/AgentAuditCheck.swift 一起单独编译。
//
// 设计要点：
// 1. 子任务默认只拿到「最小只读白名单」，不是全部工具；
// 2. 传入的工具必须同时满足：模型可用工具 ∩ 用户当前权限 ∩ 非禁用；
// 3. 递归（spawn/wait/list）与绕权（脚本、终端、插件、浏览器控制、写记忆等）一律禁用；
// 4. 交付文件只记录 work/ 内、且调用后真的落盘（stat 核验通过）的文件，路径去敏；
// 5. 每次工具调用的名称、起止时间、耗时、状态，以及每轮模型 token 都可被主任务与界面读取。

/// 文件指纹：用来核验「工具说成功」是否真的落盘
struct AgentFileStamp: Codable, Equatable {
    var exists: Bool = false
    var isDirectory: Bool = false
    var size: Int = 0
    var mtime: TimeInterval = 0

    static func read(_ url: URL) -> AgentFileStamp {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return AgentFileStamp()
        }
        let type = a[.type] as? FileAttributeType
        let m = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return AgentFileStamp(exists: true,
                              isDirectory: type == .typeDirectory,
                              size: (a[.size] as? NSNumber)?.intValue ?? 0,
                              mtime: m)
    }
}

enum AgentToolStatus: String, Codable {
    case ok = "成功"
    case failed = "失败"
    case denied = "未授权"
    case cancelled = "取消"
}

/// 一次工具调用的审计记录
struct AgentToolAudit: Codable, Identifiable, Equatable {
    var id = UUID()
    var round: Int = 0
    var name: String = ""
    var startedAt: Date = Date()
    var finishedAt: Date = Date()
    /// 落盘核验通过、且属于 work/ 的交付文件（去敏后的相对路径）
    var files: [String] = []
    var status: AgentToolStatus = .failed
    /// 去敏后的简短说明（失败原因 / 未授权原因 / 未落盘提示）
    var note: String = ""

    var duration: TimeInterval { max(0, finishedAt.timeIntervalSince(startedAt)) }
}

/// 子任务某一轮模型调用的 token
struct AgentRoundUsage: Codable, Identifiable, Equatable {
    var id = UUID()
    var round: Int = 0
    var prompt: Int = 0
    var completion: Int = 0
    var cached: Int = 0
    var at: Date = Date()
    var total: Int { prompt + completion }
}

/// 可持久化的安全摘要：不含提示词、不含对话、不含工具原始输出
struct AgentAuditRecord: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var state: String
    var startedAt: Date
    var finishedAt: Date?
    var elapsed: TimeInterval
    var allowedTools: [String]
    var policy: String
    var tools: [AgentToolAudit]
    var rounds: [AgentRoundUsage]
    var deliverables: [String]
    var summary: String
}

// MARK: - 核验

enum AgentPathExpect: String {
    case present   // 文件/目录应当存在
    case absent    // 应当已被删除或移走
    case directory // 应当是一个目录
}

// MARK: - 判定与格式化工具

enum AgentAuditKit {

    // MARK: 工具权限策略

    /// 递归与任务编排：子任务绝不能再派发/操作任务池
    static let recursionBlocked: Set<String> = ["spawn_subagent", "subagent_wait", "subagent_list"]

    /// 交互与对外动作：会弹窗、打扰用户或代用户发声，子任务一律禁用
    static let interactiveBlocked: Set<String> = ["ask_user", "install_app", "share_file",
                                                  "ai_say", "open_url", "notify", "speak"]

    /// 绕权与越界写入：脚本/终端/插件能绕过 fs_* 权限检查，其它写操作会碰 work/ 之外的区域
    /// 或改变全局状态，子任务一律禁用。子任务唯一能写的只有 fs_write / fs_edit（见 writableTools）。
    static let escalationBlocked: Set<String> = ["linux_exec", "guestkit_exec", "ios_project", "remote_mcp_list", "remote_mcp_call", "python_exec", "js_eval", "script_run", "console_exec",
                                                 "download_file", "fs_delete", "fs_move", "fs_copy", "fs_mkdir",
                                                 "clipboard", "http_request",
                                                 "memory_write", "skill_write", "plugin_write",
                                                 "memo_save", "todo_add", "todo_done",
                                                 "calendar_add", "reminder_add"]

    /// 子任务唯一被允许的写入工具：只写 work/，且必须显式申请（不在默认只读白名单里）
    static let writableTools: Set<String> = ["fs_write", "fs_edit"]

    /// 写工具的目标路径校验：必须落在 work/ 内，避免与主会话并发写冲突、也避免越权改 creative/scripts
    static func writeTarget(for tool: String, arguments: [String: Any]) -> (ok: Bool, path: String, reason: String) {
        guard writableTools.contains(tool) else {
            return (false, "", "子任务不允许该写入工具")
        }
        let raw = (arguments["path"] as? String) ?? ""
        guard let rel = workRelative(raw) else {
            let shown = raw.isEmpty ? "空路径" : desensitize(raw, limit: 60)
            return (false, "", "子任务只允许写 work/ 内的文件（收到 \(shown)）")
        }
        return (true, rel, "")
    }

    /// 插件、网页桥、浏览器控制：都是「权限外能力」，子任务一律禁用
    static let blockedPrefixes: [String] = ["dsh_", "plugin_", "browser_", "pub_"]

    /// 默认最小只读白名单（请求未指定工具时使用）
    static let defaultReadOnly: [String] = [
        "fs_read", "fs_list", "fs_search", "fs_stat", "fs_read_many", "fs_tree",
        "web_search", "web_read", "web_to_markdown", "url_inspect",
        "github_search", "github_file", "github_project",
        "memory_get", "skill_list", "skill_read"
    ]

    /// 禁止清单（递归 + 交互 + 绕权 + 前缀族）
    static func isBlocked(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return true }
        if recursionBlocked.contains(n) { return true }
        if interactiveBlocked.contains(n) { return true }
        if escalationBlocked.contains(n) { return true }
        return blockedPrefixes.contains { n.hasPrefix($0) }
    }

    static func blockedReason(_ name: String) -> String {
        if recursionBlocked.contains(name) { return "禁止递归派发" }
        if interactiveBlocked.contains(name) { return "子任务不能与用户交互" }
        if escalationBlocked.contains(name) { return "禁止绕过用户权限" }
        if blockedPrefixes.contains(where: { name.hasPrefix($0) }) { return "禁止权限外能力" }
        return "策略禁止"
    }

    /// 把 "a, b，c" 解析成工具名列表（去空、去重、保序）
    static func requestedTools(_ raw: String) -> [String] {
        let normalized = raw
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "；", with: ",")
            .replacingOccurrences(of: ";", with: ",")
            .replacingOccurrences(of: "\n", with: ",")
        var out: [String] = []
        for part in normalized.split(separator: ",") {
            let n = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty, !out.contains(n) else { continue }
            out.append(n)
        }
        return out
    }

    /// 工具求交：请求（空 = 最小只读白名单） ∩ 候选（模型可用工具） ∩ 用户权限，再去掉禁用项。
    /// 请求了工具但没有一个可用/被允许时，结果就是「没有工具」——绝不自动补白名单或扩大权限。
    static func plan(requested: [String],
                     candidates: [String],
                     permitted: Set<String>) -> (tools: [String], policy: String) {
        let cand = Set(candidates).intersection(permitted)

        // 未显式申请：最小只读白名单 ∩ 用户权限
        if requested.isEmpty {
            let readOnly = defaultReadOnly.filter { cand.contains($0) && !isBlocked($0) }
            return (readOnly, "最小只读白名单（未申请写权限，不能写文件）")
        }

        var out: [String] = []
        var rejected: [String] = []
        for n in requested {
            if isBlocked(n) {
                rejected.append("\(n)[\(blockedReason(n))]")
                continue
            }
            if !cand.contains(n) {
                rejected.append("\(n)[用户权限不足或工具不存在]")
                continue
            }
            if out.contains(n) { continue }
            out.append(n)
        }
        if out.isEmpty {
            let list = rejected.prefix(4).joined(separator: "、")
            return ([], "没有可用工具（\(list)）；不自动扩大权限")
        }
        let drop = rejected.isEmpty ? "" : "，已剔除 \(rejected.prefix(4).joined(separator: "、"))；不扩大权限"
        let write = out.contains(where: { writableTools.contains($0) }) ? "，写入仅限 work/" : ""
        return (out, "请求工具 ∩ 用户权限\(write)\(drop)")
    }

    // MARK: 路径去敏

    /// 路径归一：只接受 work/ 区域，返回 "work/..." 的去敏相对路径；其余一律 nil。
    /// 区域判定与 ToolPath 完全一致：creative/scripts/work 是显式前缀，其它都算 work。
    static func workRelative(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else { return nil }
        var parts = trimmed.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.contains("..") else { return nil }
        var area = "work"
        if let first = parts.first, ["creative", "scripts", "work"].contains(first) {
            area = first
            parts.removeFirst()
        }
        guard area == "work", !parts.isEmpty else { return nil }
        let clean = parts.map { component -> String in
            // 去敏：去掉控制字符（换行、制表、DEL），保留正常可打印字符
            return String(component.filter { ch in
                ch.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 }
            })
        }.filter { !$0.isEmpty }
        guard !clean.isEmpty else { return nil }
        return "work/" + clean.joined(separator: "/")
    }

    /// 文本去敏：绝对路径 / 文件 URL 换成 [路径]，压缩空白并限长
    static func desensitize(_ text: String, limit: Int = 140) -> String {
        let flat = text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        var tokens: [String] = []
        for tok in flat.split(separator: " ", omittingEmptySubsequences: true) {
            let t = String(tok)
            let looksAbsolute = t.contains("file://") || t.hasPrefix("/") || t.hasPrefix("~")
                || t.contains("/Users/") || t.contains("/private/") || t.contains("/var/")
                || t.contains("/Documents/") || t.contains("/Library/") || t.contains("/Containers/")
            tokens.append(looksAbsolute ? "[路径]" : t)
        }
        var out = tokens.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if out.count > limit { out = String(out.prefix(limit)) + "…" }
        return out
    }

    // MARK: 交付核验

    /// 核验候选路径：只有真的落盘（或真的删除/移走）的才算交付。
    /// 返回 (通过核验的 work/ 路径, 异常说明)。
    static func verify(_ candidates: [(path: String, expect: AgentPathExpect,
                                      before: AgentFileStamp, after: AgentFileStamp)])
        -> (files: [String], notes: [String]) {
        var files: [String] = []
        var notes: [String] = []
        for c in candidates {
            let ok: Bool
            switch c.expect {
            case .present:   ok = c.after.exists && !c.after.isDirectory
            case .directory: ok = c.after.exists && c.after.isDirectory
            case .absent:    ok = !c.after.exists
            }
            if ok {
                if c.expect != .absent && !files.contains(c.path) { files.append(c.path) }
            } else {
                switch c.expect {
                case .present:   notes.append("未落盘：\(c.path)")
                case .directory: notes.append("目录未创建：\(c.path)")
                case .absent:    notes.append("未删除：\(c.path)")
                }
            }
        }
        return (files, notes)
    }

    // MARK: 格式化

    static func bytes(_ n: Int) -> String {
        if n < 1024 { return "\(n)B" }
        if n < 1024 * 1024 { return String(format: "%.1fKB", Double(n) / 1024) }
        return String(format: "%.1fMB", Double(n) / 1024 / 1024)
    }

    static func seconds(_ t: TimeInterval) -> String {
        let s = max(0, t)
        return s < 10 ? String(format: "%.2fs", s) : String(format: "%.1fs", s)
    }

    static func tokens(_ n: Int) -> String {
        if n < 1000 { return "\(n)" }
        return String(format: "%.1fk", Double(n) / 1000)
    }

    static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: d)
    }

    /// 交付文件去重（保持出现顺序）
    static func uniqueDeliverables(_ tools: [AgentToolAudit]) -> [String] {
        var out: [String] = []
        for t in tools {
            for f in t.files where !out.contains(f) { out.append(f) }
        }
        return out
    }

    /// 列表行用的紧凑摘要
    static func compactLine(tools: [AgentToolAudit], rounds: [AgentRoundUsage]) -> String {
        let okCount = tools.filter { $0.status == .ok }.count
        let files = uniqueDeliverables(tools).count
        let tin = rounds.reduce(0) { $0 + $1.prompt }
        let tout = rounds.reduce(0) { $0 + $1.completion }
        var parts = ["工具 \(tools.count)（成功 \(okCount)）", "交付 \(files)"]
        if !rounds.isEmpty { parts.append("\(rounds.count) 轮 · \(tokens(tin + tout)) tok") }
        return parts.joined(separator: " · ")
    }

    /// 给派发者（主任务）读的审计摘要：可保存、可外传、无绝对路径与原始输出
    static func summary(title: String,
                        state: String,
                        elapsed: TimeInterval,
                        policy: String,
                        allowed: [String],
                        tools: [AgentToolAudit],
                        rounds: [AgentRoundUsage],
                        maxTools: Int = 12,
                        limit: Int = 1400) -> String {
        var lines: [String] = []
        lines.append("[审计] 子任务「\(desensitize(title, limit: 60))」· \(state) · \(seconds(elapsed))")
        lines.append("策略：\(desensitize(policy, limit: 120))")
        lines.append("授权工具（\(allowed.count)）：" + (allowed.isEmpty ? "无" : allowed.joined(separator: ", ")))

        let okCount = tools.filter { $0.status == .ok }.count
        let failCount = tools.filter { $0.status == .failed }.count
        let deniedCount = tools.filter { $0.status == .denied }.count
        let cancelCount = tools.filter { $0.status == .cancelled }.count
        lines.append("工具调用 \(tools.count) 次（成功 \(okCount) · 失败 \(failCount) · 未授权 \(deniedCount) · 取消 \(cancelCount)）")
        for (i, t) in tools.prefix(maxTools).enumerated() {
            var line = "  \(i + 1). \(t.name) \(seconds(t.duration)) \(t.status.rawValue)"
            line += " \(clock(t.startedAt))→\(clock(t.finishedAt))"
            if !t.files.isEmpty { line += " → " + t.files.joined(separator: ", ") }
            if !t.note.isEmpty { line += "（\(t.note)）" }
            lines.append(line)
        }
        if tools.count > maxTools { lines.append("  …其余 \(tools.count - maxTools) 次略") }

        if rounds.isEmpty {
            lines.append("模型 0 轮")
        } else {
            let tin = rounds.reduce(0) { $0 + $1.prompt }
            let tout = rounds.reduce(0) { $0 + $1.completion }
            let cache = rounds.reduce(0) { $0 + $1.cached }
            lines.append("模型 \(rounds.count) 轮 · 输入 \(tin) tok · 输出 \(tout) tok · 缓存命中 \(cache) tok")
            let detail = rounds.map { "R\($0.round) \($0.prompt)+\($0.completion)" }.joined(separator: " / ")
            lines.append("  每轮：" + detail)
        }

        let deliverables = uniqueDeliverables(tools)
        lines.append("交付文件（已核验，\(deliverables.count)）：" +
                     (deliverables.isEmpty ? "无" : deliverables.joined(separator: ", ")))

        var text = lines.joined(separator: "\n")
        if text.count > limit { text = String(text.prefix(limit)) + "\n…（摘要已截断）" }
        return text
    }

    // MARK: 委派模板

    /// 派发说明模板。占位符：{{title}} {{prompt}} {{tools}} {{write_rule}}
    static let delegationTemplate = """
    你被主对话委派完成一个独立子任务「{{title}}」。

    【任务】
    {{prompt}}

    【可用工具】
    {{tools}}。未列出的工具一律不可用；你不能派发新的子任务，也不能申请更多权限。
    {{write_rule}}

    【完成标准】
    1. 只做上面这件事，不闲聊，不扩大范围。
    2. 需要产出文件时写到 work/ 下的相对路径（如 work/report.md），并在最后一句话里写出文件名。
    3. 最后用一句话总结：做了什么 + 交付了什么（文件写全路径，例如 work/report.md）。
    """

    /// 把标题、任务说明、工具列表套进委派模板，生成子 agent 看到的提示词
    static func fillDelegation(title: String, prompt: String, tools: [String]) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let canWrite = tools.contains(where: { writableTools.contains($0) })
        let writeRule = canWrite
            ? "本次允许写入，但只能用 \(tools.filter { writableTools.contains($0) }.joined(separator: " / ")) 写 work/ 内的文件；其它目录和删除/移动一律不行。"
            : "本次没有写权限：只读，不能创建或修改文件。"
        return delegationTemplate
            .replacingOccurrences(of: "{{title}}", with: t.isEmpty ? "子任务" : t)
            .replacingOccurrences(of: "{{prompt}}", with: p)
            .replacingOccurrences(of: "{{tools}}", with: tools.isEmpty ? "（本次没有任何工具，只能凭已有知识作答）" : tools.joined(separator: ", "))
            .replacingOccurrences(of: "{{write_rule}}", with: writeRule)
    }

    /// 子 agent 的系统提示词
    static func systemPrompt(title: String, tools: [String], policy: String) -> String {
        let canWrite = tools.contains(where: { writableTools.contains($0) })
        let rule = canWrite ? "只能写 work/ 内的文件，写完确认真的落盘。" : "只读，不能创建或修改文件。"
        return """
        你是子 agent「\(desensitize(title, limit: 40))」，只负责被委派的那件事，不要闲聊。
        可用工具：\(tools.isEmpty ? "无" : tools.joined(separator: ", "))。\(rule)
        权限策略：\(policy)。你不能派发子任务，也不能申请更多工具。
        完成后用一句话总结做了什么和结果；交付文件写 work/ 相对路径。
        """
    }
}
