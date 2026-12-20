import Foundation

/// 技能：可复用的提示词包。每个技能一个目录，含 SKILL.md
struct Skill: Identifiable {
    var id: String { name }
    let name: String
    let desc: String
    let body: String
}

@MainActor
final class SkillStore: ObservableObject {
    static let shared = SkillStore()

    @Published var skills: [Skill] = []
    /// 最近一次回滚 / 清理的结果说明（界面显示用，不造假成功）
    @Published var lastNote: String?

    let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("skills", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// 技能版本记录：覆盖 / 删除 / 回滚前各留一版，旧版本不自动删
    let revisions: RevisionStore = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("skill-revisions", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return RevisionStore(root: d)
    }()

    static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    init() {
        seedIfEmpty()
        seedExtra()
        reload()
    }

    func reload() {
        var out: [Skill] = []
        guard let subs = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            skills = []; return
        }
        for s in subs {
            let md = s.appendingPathComponent("SKILL.md")
            guard FileManager.default.fileExists(atPath: md.path),
                  let raw = try? String(contentsOf: md, encoding: .utf8) else { continue }
            let (meta, body) = Self.splitFrontMatter(raw)
            out.append(Skill(name: meta["name"] ?? s.lastPathComponent,
                             desc: meta["description"] ?? "",
                             body: body))
        }
        skills = out.sorted { $0.name < $1.name }
    }

    func skill(named n: String) -> Skill? {
        skills.first { $0.name.caseInsensitiveCompare(n) == .orderedSame }
    }

    // MARK: 写入 / 导入 / 删除

    /// 写入或覆盖一个技能（AI 的 skill_write 也走这里）
    @discardableResult
    func save(name: String, desc: String, body: String) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        guard !clean.isEmpty else { return "error: 技能名不能为空" }

        let d = dir.appendingPathComponent(clean, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)

        let oneLine = desc.replacingOccurrences(of: "\n", with: " ")
        let md = "---\nname: \(clean)\ndescription: \(oneLine)\n---\n\n\(body)"

        // 覆盖前先留一版（内容一模一样就不重复记）
        let target = d.appendingPathComponent("SKILL.md")
        if let old = try? String(contentsOf: target, encoding: .utf8), old != md {
            snapshot(clean, label: "覆盖前的版本", reason: "覆盖保存前")
        }
        do {
            try md.write(to: target, atomically: true, encoding: .utf8)
            reload()
            return "已保存技能「\(clean)」，正文 \(body.count) 字"
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    // MARK: 版本记录（回滚）

    /// 把技能目录里的普通文件收一份快照；目录不存在或空就返回 nil。
    @discardableResult
    private func snapshot(_ name: String, label: String, reason: String) -> RevisionEntry? {
        let d = dir.appendingPathComponent(name, isDirectory: true)
        guard FileManager.default.fileExists(atPath: d.path) else { return nil }
        let picked = RevisionFiles.collect(from: d,
                                           maxBytesPerFile: revisions.maxBytesPerFile,
                                           maxFiles: revisions.maxFilesPerSnapshot)
        guard !picked.files.isEmpty else { return nil }
        return try? revisions.snapshot(kind: .skill, target: name, files: picked.files,
                                       label: label, reason: reason, note: picked.note)
    }

    func history(for name: String) -> [RevisionEntry] {
        revisions.history(kind: .skill, target: name)
    }

    func allRevisions() -> [RevisionEntry] {
        revisions.allEntries(kind: .skill)
    }

    /// 回滚到某一版。回滚前先留一版，所以可以再回滚回来；现在多出来的文件不自动删。
    @discardableResult
    func rollback(to entry: RevisionEntry) -> String {
        guard entry.kind == .skill else { return "这条记录不是技能版本，不能回滚到这里" }
        do {
            let payload = try revisions.payload(for: entry)
            guard payload.files.keys.contains("SKILL.md") else {
                return "回滚失败：快照里没有 SKILL.md，为免清空技能已保持现状"
            }
            let fm = FileManager.default
            let d = dir.appendingPathComponent(entry.target, isDirectory: true)
            if fm.fileExists(atPath: d.path) {
                snapshot(entry.target, label: "回滚前的版本", reason: "回滚前（方便再回滚回来）")
            }
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
            let before = RevisionFiles.collect(from: d,
                                               maxBytesPerFile: revisions.maxBytesPerFile,
                                               maxFiles: revisions.maxFilesPerSnapshot).files
            var written = 0
            for (rel, data) in payload.files {
                guard RevisionFiles.isSafeRelative(rel) else { continue }
                let url = d.appendingPathComponent(rel)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                written += 1
            }
            let extra = before.keys.filter { payload.files[$0] == nil }.sorted()
            reload()
            var msg = "已把技能「\(entry.target)」回滚到\(entry.label)（\(Self.stampFormatter.string(from: entry.savedAt)) 的快照，写回 \(written) 个文件）。"
            if !extra.isEmpty {
                msg += "现在多出来的 \(extra.count) 个文件（\(extra.prefix(3).joined(separator: "、"))）没有删，留在原地。"
            }
            msg += "回滚前的版本也留在版本记录里。"
            lastNote = msg
            return msg
        } catch {
            return "回滚失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func discardRevision(_ entry: RevisionEntry) -> String {
        let ok = revisions.discard(entry)
        let msg = ok ? "已删掉这条版本记录（\(entry.target) · \(entry.label)）" : "这条版本记录已经不在了"
        lastNote = msg
        return msg
    }

    /// 从 .md 文件导入
    func importFile(_ url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
            return "读不到这个文件"
        }
        let (meta, body) = Self.splitFrontMatter(raw)
        let name = meta["name"] ?? url.deletingPathExtension().lastPathComponent
        let desc = meta["description"] ?? ""
        let res = save(name: name, desc: desc, body: body)
        return res.hasPrefix("error") ? res : "已导入技能「\(name)」"
    }

    func delete(_ name: String) {
        let d = dir.appendingPathComponent(name, isDirectory: true)
        let kept = snapshot(name, label: "删除前的版本", reason: "删除前（可从版本记录回滚）")
        let existed = FileManager.default.fileExists(atPath: d.path)
        try? FileManager.default.removeItem(at: d)
        reload()
        if !existed {
            lastNote = "技能「\(name)」本来就不在磁盘上，已从列表移除"
        } else if kept != nil {
            lastNote = "已删除技能「\(name)」。删除前的正文存在版本记录里，需要时可以回滚恢复。"
        } else {
            lastNote = "已删除技能「\(name)」，但版本记录没写成（目录为空或读不到），没法从这里回滚。"
        }
    }

    static func splitFrontMatter(_ raw: String) -> ([String: String], String) {
        var meta: [String: String] = [:]
        guard raw.hasPrefix("---") else { return (meta, raw) }
        let parts = raw.components(separatedBy: "\n---")
        guard parts.count >= 2 else { return (meta, raw) }
        let head = parts[0].replacingOccurrences(of: "---", with: "")
        for line in head.components(separatedBy: "\n") {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2 {
                meta[kv[0].trimmingCharacters(in: .whitespaces)] =
                    kv[1].trimmingCharacters(in: .whitespaces)
            }
        }
        var body = parts[1]
        if body.hasPrefix("-") { body = String(body.dropFirst()) }
        return (meta, body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 写一个内置技能到 skills/ 目录（已存在则跳过）
    private func writeSkill(_ name: String, desc: String, body: String) {
        let d = dir.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let f = d.appendingPathComponent("SKILL.md")
        guard !FileManager.default.fileExists(atPath: f.path) else { return }
        let text = """
        ---
        name: \(name)
        description: \(desc)
        ---

        \(body)
        """
        try? text.write(to: f, atomically: true, encoding: .utf8)
    }

    /// 新增的内置技能（老用户也会补上）
    private func seedExtra() {
        writeSkill("改界面", desc: "修改 Lumo 的对话界面（创造模式 HTML/CSS）", body: """
        用户想改 Lumo 对话界面外观（颜色、字体、布局、气泡样式）时用这个技能。

        页面源码在 creative/index.html（沙盒里，AI 可直接读写）：
        1. fs_read creative/index.html 看当前内容
        2. 按需求改（CSS 变量：--user-bg、--ai-bg、--bg、--radius、--font 等）
        3. fs_write creative/index.html 写回完整新内容
        4. 告诉用户：回「设置 → 开发者选项 → 创造模式」看效果
        5. 改坏了可用 backup/ 里最新的备份恢复（fs_list creative/backup/）

        注意：不要删除 window.webkit.messageHandlers.creative 的 postMessage 调用，
        那是和 App 通信的桥（发送消息、ready 通知）。
        """)
    }

    private func seedIfEmpty() {
        let fm = FileManager.default
        let subs = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        guard subs.isEmpty else { return }

        let demo = """
        ---
        name: web-page
        description: 生成一个完整的响应式网页并存到 work/
        ---

        # 生成网页

        1. 用 fs_write 写入 `work/<名字>.html`
        2. 所有样式内联在 `<style>` 里，不引外部资源
        3. 移动端优先，viewport 设为 `width=device-width, initial-scale=1`
        4. 写完后用 open_url 打开该文件预览
        """
        let d = dir.appendingPathComponent("web-page", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        try? demo.write(to: d.appendingPathComponent("SKILL.md"),
                        atomically: true, encoding: .utf8)
    }
}

extension ToolRunner {
    static let skillSpecs: [ToolSpec] = [
        ToolSpec(name: "skill_list",
                 description: "列出已安装的技能。技能是预置的提示词包，用于特定类型任务。",
                 parameters: [:], required: []),

        ToolSpec(name: "skill_read",
                 description: "读取某个技能的完整指令，然后按它执行任务。",
                 parameters: ["name": ["type": "string", "description": "技能名"]],
                 required: ["name"]),

        ToolSpec(name: "skill_write",
                 description: "创建或更新一个技能，保存到本机。当你发现某类任务会反复出现、或用户说「记住这个做法」时用它固化下来。写完后下次用 skill_read 就能取回。",
                 parameters: ["name": ["type": "string", "description": "技能名，英文短横线，如 web-page"],
                              "description": ["type": "string", "description": "一句话说明"],
                              "body": ["type": "string", "description": "技能正文（Markdown 指令）"]],
                 required: ["name", "body"])
    ]
}
