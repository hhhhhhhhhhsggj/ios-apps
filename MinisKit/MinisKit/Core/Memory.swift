import Foundation

/// 记忆系统：GLOBAL.md + 每日日志，格式对齐 Minis
///
/// 用户主动权：
/// - 可以显式「记住一条」（`remember`），写入今日日志；
/// - 可以对任意一条记忆「隐藏 / 重新显示」（`hide` / `unhide` / `toggleHidden`）；
/// - 隐藏只是标记：`.hidden.json` 记录被隐藏条目的稳定指纹，**原 .md 文件一个字符都不改**（保留旧记录）；
/// - 隐藏状态持久化在记忆目录里，重启后依然生效；
/// - `search`（memory_get 的唯一入口）在所有范围下都跳过已隐藏条目，模型永远看不到它们。
@MainActor
final class MemoryStore: ObservableObject {
    static let shared = MemoryStore()

    /// 一条可单独管理的记忆条目
    struct Entry: Identifiable, Hashable {
        /// 稳定指纹：scope + 内容哈希 + 同内容出现序号（与文件行号无关，重排/新增不会串位）
        let id: String
        /// "GLOBAL" 或日志日期（yyyy-MM-dd）
        let scope: String
        /// 小标题（例如 "## 14:03"），可为空
        let heading: String
        /// 正文（不含小标题）
        let text: String
        /// 是否已隐藏
        var isHidden: Bool = false

        var isGlobal: Bool { scope == "GLOBAL" }
        /// 用于展示的完整文本（含小标题）
        var display: String { heading.isEmpty ? text : heading + "\n" + text }
        /// 列表里的一行摘要
        var summary: String {
            let flat = text.split(separator: "\n").joined(separator: " ")
            return flat.count > 120 ? String(flat.prefix(120)) + "…" : flat
        }
    }

    @Published var global = ""
    @Published var dailies: [(name: String, text: String)] = []
    /// 所有条目（含已隐藏的，按 isHidden 标记），供记忆列表逐条管理
    @Published private(set) var entries: [Entry] = []
    /// 已隐藏条目的指纹集合
    @Published private(set) var hidden: Set<String> = []

    private let fm = FileManager.default
    let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("memory", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    var globalURL: URL { dir.appendingPathComponent("GLOBAL.md") }
    /// 隐藏状态的持久化文件（不在 .md 扫描范围内）
    var hiddenURL: URL { dir.appendingPathComponent(".hidden.json") }

    init() {
        reload()
    }

    func reload() {
        // 隐藏状态以磁盘为准：删库/恢复备份/外部改动后不会残留
        hidden = Self.loadHidden(hiddenURL)
        global = (try? String(contentsOf: globalURL, encoding: .utf8)) ?? ""
        var list: [(String, String)] = []
        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension == "md" && f.lastPathComponent != "GLOBAL.md" {
                let t = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
                list.append((f.deletingPathExtension().lastPathComponent, t))
            }
        }
        dailies = list.sorted { $0.0 > $1.0 }
        rebuildEntries()
    }

    // MARK: 条目拆分

    private func rebuildEntries() {
        var out: [Entry] = []
        out += Self.parseEntries(global, scope: "GLOBAL", hidden: hidden)
        for d in dailies {
            out += Self.parseEntries(d.text, scope: d.name, hidden: hidden)
        }
        entries = out
    }

    /// 拆分规则：以 `## ` 小标题为一组（memory_write / remember 写入的形态）；
    /// 没有小标题的区域按空行分段，保证用户手写的 GLOBAL.md 也能逐条管理。
    private static func parseEntries(_ raw: String, scope: String, hidden: Set<String>) -> [Entry] {
        var result: [Entry] = []
        var counts: [String: Int] = [:]

        func emit(heading: String, body: [String]) {
            let text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let key = scope + "\u{1}" + heading + "\u{1}" + text
            let hash = fnv1a(key)
            let seq = (counts[hash] ?? 0) + 1
            counts[hash] = seq
            let id = "\(scope)#\(hash)#\(seq)"
            result.append(Entry(id: id, scope: scope, heading: heading, text: text, isHidden: hidden.contains(id)))
        }

        var heading = ""
        var buffer: [String] = []

        func flush() {
            if heading.isEmpty {
                // 无小标题：按空行分段
                var group: [String] = []
                for line in buffer {
                    if line.trimmingCharacters(in: .whitespaces).isEmpty {
                        emit(heading: "", body: group)
                        group = []
                    } else {
                        group.append(line)
                    }
                }
                emit(heading: "", body: group)
            } else {
                emit(heading: heading, body: buffer)
            }
        }

        for line in raw.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("## ") {
                flush()
                buffer = []
                heading = t
            } else {
                buffer.append(line)
            }
        }
        flush()
        return result
    }

    /// FNV-1a 64 位：跨启动稳定（Swift 的 hashValue 每次启动都会变，不能用）
    private static func fnv1a(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return String(h, radix: 16)
    }

    // MARK: 写入

    func appendDaily(_ text: String) {
        let name = Self.dayName(Date())
        let u = dir.appendingPathComponent("\(name).md")
        let old = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
        let stamp = Self.timeStamp(Date())
        let block = "## \(stamp)\n\(text)\n\n"
        try? (block + old).write(to: u, atomically: true, encoding: .utf8)
        reload()
    }

    func writeGlobal(_ text: String) {
        try? text.write(to: globalURL, atomically: true, encoding: .utf8)
        reload()
    }

    func appendGlobal(_ text: String) {
        let old = (try? String(contentsOf: globalURL, encoding: .utf8)) ?? ""
        let block = "\n## \(Self.dayName(Date()))\n\(text)\n"
        try? (old + block).write(to: globalURL, atomically: true, encoding: .utf8)
        reload()
    }

    /// 显式记住一条：写入今日日志，并读回确认。
    /// 供消息菜单等入口调用：`MemoryStore.shared.remember("…")`。
    @discardableResult
    func remember(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        let today = Self.dayName(Date())
        let url = dir.appendingPathComponent("\(today).md")
        let before = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        appendDaily(t)
        let after = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        // 读回校验：文件确实变长了，且内容能被拆成条目检索到
        return after.count > before.count && after.contains(t)
            && entries.contains { $0.scope == today && $0.text.contains(t) }
    }

    // MARK: 隐藏 / 重新显示

    func hide(_ entry: Entry) { setHidden(entry.id, true) }
    func unhide(_ entry: Entry) { setHidden(entry.id, false) }

    func toggleHidden(_ entry: Entry) {
        setHidden(entry.id, !entry.isHidden)
    }

    /// 取消某一天 / 全局范围的全部隐藏（不影响 .md 原文）
    func unhideAll(scope: String? = nil) {
        guard let scope else {
            guard !hidden.isEmpty else { return }
            hidden = []
            saveHidden()
            rebuildEntries()
            return
        }
        let ids = Set(entries.filter { $0.scope == scope && $0.isHidden }.map { $0.id })
        guard !ids.isEmpty else { return }
        hidden.subtract(ids)
        saveHidden()
        rebuildEntries()
    }

    private func setHidden(_ id: String, _ value: Bool) {
        let changed = value ? hidden.insert(id).inserted : (hidden.remove(id) != nil)
        guard changed else { return }
        saveHidden()
        rebuildEntries()
    }

    var hiddenCount: Int { entries.filter { $0.isHidden }.count }

    private func saveHidden() {
        let json = try? JSONSerialization.data(withJSONObject: Array(hidden).sorted(), options: [.prettyPrinted])
        try? json?.write(to: hiddenURL, options: .atomic)
    }

    private static func loadHidden(_ url: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return Set(list)
    }

    // MARK: 检索

    /// memory_get 的唯一检索入口。已隐藏的记忆在任何 scope 下都不会出现。
    func search(_ keywords: [String], scope: String) -> String {
        guard ["global", "daily", "all"].contains(scope) else { return "error: scope 仅支持 all、daily、global" }

        var pool: [Entry] = []
        if scope != "daily" { pool += entries.filter { $0.isGlobal } }
        if scope != "global" { pool += entries.filter { !$0.isGlobal } }
        // 隐藏的条目不参与任何检索
        pool = pool.filter { !$0.isHidden }

        guard pool.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return "所选范围尚无可用记忆。聊天历史不会自动写入；用户可在任务 → 记忆中保存，或明确要求 memory_write。"
        }

        var hits: [String] = []
        for entry in pool {
            var lines = entry.text.components(separatedBy: "\n")
            if !entry.heading.isEmpty { lines.insert(entry.heading, at: 0) }
            for line in lines {
                if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                let lower = line.lowercased()
                if !keywords.isEmpty &&
                   !keywords.allSatisfy({ lower.contains($0.lowercased()) }) { continue }
                hits.append("[\(entry.scope)] \(line)")
                if hits.count >= 200 { return hits.joined(separator: "\n") + "\n（仅返回前 200 条）" }
            }
        }
        return hits.isEmpty ? "（无匹配记忆）" : hits.joined(separator: "\n")
    }

    static func dayName(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func timeStamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}

// MARK: - 记忆工具

extension ToolRunner {
    static let memorySpecs: [ToolSpec] = [
        ToolSpec(name: "memory_write",
                 description: "把一条记忆写入今日日志（YYYY-MM-DD.md）。用于记录用户偏好、项目约定、重要事实。",
                 parameters: [
                    "content": ["type": "string", "description": "记忆内容，简洁的 Markdown"],
                    "global": ["type": "boolean", "description": "是否写入 GLOBAL.md（长期偏好），默认 false"]
                 ],
                 required: ["content"]),

        ToolSpec(name: "memory_get",
                 description: "按关键词检索记忆。用户已在记忆列表中隐藏的条目不会被检索到。",
                 parameters: [
                    "keywords": ["type": "string", "description": "空格分隔的关键词"],
                    "scope": ["type": "string", "description": "daily / global / all，默认 all"]
                 ],
                 required: [])
    ]
}
