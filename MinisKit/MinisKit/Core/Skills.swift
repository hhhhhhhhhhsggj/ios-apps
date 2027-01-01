import Foundation
import Combine

/// 技能：可复用的提示词包。每个技能一个目录，含 SKILL.md（目录里还可以有参考文档）。
///
/// 目录名与显示名是两件事：
/// · `name` 是 skills/ 下的**目录名**（唯一、已洗过、只拿它做文件操作，也是版本记录里的 target）；
/// · `displayName` 是 front matter 里的 `name`（可以重名、可以带空格/中文，只用于显示）。
/// 旧代码把显示名当路径用，同名或改过 name 的技能会被删错/回滚错，这里分开。
struct Skill: Identifiable {
    var id: String { name }
    /// 目录名（唯一，路径安全）
    let name: String
    /// front matter 的 name，没有就用目录名
    let displayName: String
    let desc: String
    /// SKILL.md 正文（已去掉 front matter；正文里的 `---` 一个都不丢）
    let body: String
    /// 目录里除 SKILL.md 之外的参考文档（相对路径，只收安全文本文件）
    let files: [String]
    /// front matter 的 disable-model-invocation：true 表示不让模型自己挑（用户点名仍可用）
    let disableModelInvocation: Bool

    /// 目录名别名，写代码时更不容易看错
    var dir: String { name }
    var title: String { displayName.isEmpty ? name : displayName }
}

@MainActor
final class SkillStore: ObservableObject {
    static let shared = SkillStore()

    @Published var skills: [Skill] = []
    /// 最近一次回滚 / 清理 / 导入的结果说明（界面显示用，不造假成功）
    @Published var lastNote: String?
    /// 全局停用 + 按会话覆盖的启用状态
    @Published private(set) var activation: LumoSkillActivation = LumoSkillActivation()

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

    /// 崩溃安全的写入器（暂存区 + 日志 + 原子改名）
    let installer: LumoSkillInstaller
    /// 启用状态落盘
    let activationFile: LumoSkillActivationFile

    static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        installer = LumoSkillInstaller(root: docs.appendingPathComponent("skills", isDirectory: true))
        activationFile = LumoSkillActivationFile(url: docs.appendingPathComponent("skill-activation.json"))
        seedIfEmpty()
        seedExtra()
        // 上一次导入被打断 → 在这里补齐或清掉（改完磁盘再读列表）
        if let recovered = installer.recoverIfNeeded() {
            lastNote = recovered
        }
        activation = activationFile.load()
        reload()
    }

    // MARK: 读取列表

    func reload() {
        let fm = FileManager.default
        var out: [Skill] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let subs = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else {
            skills = []
            return
        }
        for s in subs {
            let folder = s.lastPathComponent
            // 隐藏目录（.staging / .trash / .DS_Store…）与符号链接都不算技能
            guard !folder.hasPrefix(".") else { continue }
            let values = try? s.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true { continue }
            guard values?.isDirectory == true, LumoSkillPath.isUsableDirName(folder) else { continue }
            guard let mainURL = mainFileURL(inSkillDir: folder) else { continue }
            guard let data = readLimited(mainURL), let raw = LumoSkillText.decode(data) else { continue }
            let fmParsed = LumoSkillFrontMatterParser.parse(raw)
            let declared = fmParsed.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let assets = assetPaths(inSkillDir: folder)
            out.append(Skill(name: folder,
                             displayName: declared.isEmpty ? folder : declared,
                             desc: fmParsed.description?.replacingOccurrences(of: "\n", with: " ") ?? "",
                             body: fmParsed.body,
                             files: assets,
                             disableModelInvocation: fmParsed.disableModelInvocation))
        }
        skills = out.sorted {
            let r = $0.title.localizedCaseInsensitiveCompare($1.title)
            return r == .orderedSame ? $0.name < $1.name : r == .orderedAscending
        }
    }

    /// 技能目录里的主文件（SKILL.md，大小写不敏感；只认普通文件，不跟符号链接）
    private func mainFileURL(inSkillDir folder: String) -> URL? {
        let base = dir.appendingPathComponent(folder, isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return nil }
        for u in entries where LumoSkillText.isMainFile(u.lastPathComponent) {
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if v?.isSymbolicLink == true { continue }
            if v?.isRegularFile == true { return u }
        }
        return nil
    }

    /// 技能目录里的其它文本文件（相对路径，安全、非隐藏、非符号链接、不超过单文件上限）
    private func assetPaths(inSkillDir folder: String) -> [String] {
        let fm = FileManager.default
        let base = dir.appendingPathComponent(folder, isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let en = fm.enumerator(at: base, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var out: [String] = []
        for case let u as URL in en {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isSymbolicLink == true { en.skipDescendants(); continue }
            guard v?.isRegularFile == true else { continue }
            let rel = RevisionFiles.relativePath(of: u, under: base)
            guard LumoSkillPath.isSafeRelative(rel) else { continue }
            if LumoSkillText.isMainFile(rel), !rel.contains("/") { continue }
            if !LumoSkillText.isAllowedExtension(rel) { continue }
            if let size = v?.fileSize, size > LumoSkillLimits.maxFileBytes { continue }
            out.append(rel)
        }
        return out.sorted()
    }

    private func readLimited(_ url: URL) -> Data? {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
        if v?.isSymbolicLink == true { return nil }
        if let size = v?.fileSize, size > LumoSkillLimits.maxFileBytes { return nil }
        guard let d = try? Data(contentsOf: url), d.count <= LumoSkillLimits.maxFileBytes else { return nil }
        return d
    }

    /// 按目录名或显示名找技能（目录名优先）
    func skill(named n: String) -> Skill? {
        let key = n.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = skills.first(where: { $0.name == key }) { return exact }
        if let byDir = skills.first(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }) { return byDir }
        if let byTitle = skills.first(where: { $0.displayName.caseInsensitiveCompare(key) == .orderedSame }) { return byTitle }
        return nil
    }

    /// 名字 → 目录名（找不到返回 nil）
    func resolveDir(_ n: String) -> String? { skill(named: n)?.name }

    var installedDirs: Set<String> { Set(skills.map { $0.name }) }

    // MARK: 按会话可用性

    /// 该会话里可用的技能（全局启用 + 本会话没停用；含只能被用户点名的技能）
    func available(in id: UUID) -> [Skill] {
        skills.filter { activation.isEnabled($0.name, in: id) }
    }

    /// 模型可以自己挑的技能：再排除 front matter 里 disable-model-invocation: true 的
    func modelInvocable(in id: UUID) -> [Skill] {
        available(in: id).filter { !$0.disableModelInvocation }
    }

    /// 塞进提示里的短路由提示：只有目录名 + 一句短说明，绝不发正文；
    /// 停用的技能、disable-model-invocation 的技能都不出现。
    func routingHint(in id: UUID) -> String {
        LumoSkillRouting.hint(skills: modelInvocable(in: id))
    }

    /// 供界面判断某一行开关的状态
    func isEnabled(_ skillName: String, in session: UUID?) -> Bool {
        let d = resolveDir(skillName) ?? skillName
        return activation.isEnabled(d, in: session)
    }

    func hasOverride(_ skillName: String, in session: UUID) -> Bool {
        let d = resolveDir(skillName) ?? skillName
        return activation.override(d, in: session) != nil
    }

    /// 全局启用 / 停用（不动磁盘上的技能目录）
    func setEnabled(_ skillName: String, _ enabled: Bool) {
        let d = resolveDir(skillName) ?? skillName
        guard skills.contains(where: { $0.name == d }) else { return }
        activation = activation.settingGlobal(d, enabled: enabled)
        activationFile.save(activation)
    }

    /// 只在这一个会话里启用 / 停用（覆盖全局）
    func setEnabled(_ skillName: String, in session: UUID, _ enabled: Bool) {
        let d = resolveDir(skillName) ?? skillName
        guard skills.contains(where: { $0.name == d }) else { return }
        activation = activation.settingSession(d, enabled: enabled, in: session)
        activationFile.save(activation)
    }

    /// 清掉某个技能在本会话的覆盖，回到「跟随全局」
    func followGlobal(_ skillName: String, in session: UUID) {
        let d = resolveDir(skillName) ?? skillName
        activation = activation.settingSession(d, enabled: nil, in: session)
        activationFile.save(activation)
    }

    /// 清掉整个会话的覆盖
    func resetSession(_ session: UUID) {
        activation = activation.clearingSession(session)
        activationFile.save(activation)
    }

    // MARK: 读技能内容（只读文本）

    /// 读某个技能在这个会话里的文本。
    /// · file 为 nil / "" / "SKILL.md" → 返回 SKILL.md 正文（去掉 front matter，正文完整不截断）；
    /// · file 是参考文档（相对路径）→ 返回那个文件原文；
    /// · 技能在本会话被停用 → 拒绝（"error: …"），这样按会话控制才有实际作用；
    /// · 任何失败都返回以 "error: " 开头的一句说明，绝不返回空内容冒充正文。
    func readBundle(name: String, file: String?, in id: UUID) -> String {
        guard let s = skill(named: name) else {
            return "error: 没找到技能「\(name)」"
        }
        guard activation.isEnabled(s.name, in: id) else {
            return "error: 技能「\(s.name)」在本会话已停用；用户在技能页启用后才能读"
        }
        return bundleText(skill: s, file: file)
    }

    /// 不按会话过滤的读法（详情页 / 没有会话上下文时用）
    func readBundle(name: String, file: String?) -> String {
        guard let s = skill(named: name) else {
            return "error: 没找到技能「\(name)」"
        }
        return bundleText(skill: s, file: file)
    }

    func bundleText(skill: Skill, file: String?) -> String {
        guard let rel = LumoSkillText.normalizeRequestedFile(file) else {
            return "error: 文件名不安全（只能读技能目录里的文本文件，例如 RECIPES.md）"
        }
        let isMain = rel == LumoSkillLimits.mainFileName
        guard let url = textURL(skillDir: skill.name, rel: rel) else {
            let known = skill.files.prefix(6).joined(separator: "、")
            return "error: 技能「\(skill.name)」里没有可读的文本文件「\(rel)」"
                + (known.isEmpty ? "" : "（可读：\(known)）")
        }
        guard let data = readLimited(url) else {
            return "error: 「\(rel)」读不到或超过单文件上限 \(LumoSkillLimits.maxFileBytes) 字节"
        }
        if let why = LumoSkillText.rejectionReason(path: rel, data: data, allowMain: isMain) {
            return "error: 「\(rel)」不能当文本读：\(why)"
        }
        guard let text = LumoSkillText.decode(data) else {
            return "error: 「\(rel)」不是 UTF-8 文本"
        }
        if isMain {
            // 正文用修好的解析器取（只认第二个 ---，后面的 --- 不再吞内容）
            let parsed = LumoSkillFrontMatterParser.parse(text)
            return clampForModel(parsed.body, original: parsed.body.count)
        }
        return clampForModel(text, original: text.count)
    }

    private func clampForModel(_ text: String, original: Int) -> String {
        guard text.count > LumoSkillLimits.maxReadChars else { return text }
        return String(text.prefix(LumoSkillLimits.maxReadChars))
            + "\n\n…（已截断：原文 \(original) 字，单次最多返回 \(LumoSkillLimits.maxReadChars) 字）"
    }

    /// 技能目录里的某个相对路径 → 可以安全读取的 URL（不存在 / 符号链接 / 越界 / 太大都返回 nil）
    private func textURL(skillDir: String, rel: String) -> URL? {
        guard LumoSkillPath.isUsableDirName(skillDir), LumoSkillPath.isSafeRelative(rel) else { return nil }
        let base = dir.appendingPathComponent(skillDir, isDirectory: true)
        let baseValues = try? base.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if baseValues?.isSymbolicLink == true { return nil }
        guard baseValues?.isDirectory == true else { return nil }
        let url = base.appendingPathComponent(rel)
        // 路径跳转防护：解析后必须仍在技能目录里
        guard LumoSkillPath.isInside(url, root: base) else { return nil }
        let v = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        if v?.isSymbolicLink == true { return nil }
        guard v?.isRegularFile == true else { return nil }
        if let size = v?.fileSize, size > LumoSkillLimits.maxFileBytes { return nil }
        return url
    }

    // MARK: 写入 / 导入 / 删除

    /// 写入或覆盖一个技能（AI 的 skill_write 也走这里）。名字会被洗成安全的目录名。
    @discardableResult
    func save(name: String, desc: String, body: String) -> String {
        guard let clean = LumoSkillName.safeDir(name) else { return "error: 技能名不能为空，或洗不出安全的目录名" }

        let d = dir.appendingPathComponent(clean, isDirectory: true)
        // 覆盖别人（同名符号链接 / 普通文件）之前先看清楚：不是自己写过的目录就不动
        let existing = try? d.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if existing?.isSymbolicLink == true { return "error: skills/\(clean) 是符号链接，不往里面写" }
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)

        let oneLine = desc.replacingOccurrences(of: "\n", with: " ")
        let md = "---\nname: \(clean)\ndescription: \(oneLine)\n---\n\n\(body)"

        // 覆盖前先留一版（内容一模一样就不重复记）
        let target = d.appendingPathComponent(LumoSkillLimits.mainFileName)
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

    /// 把预检里勾选的技能真正写进 skills/。不覆盖同名已有技能；崩溃安全（见 LumoSkillInstaller）。
    @discardableResult
    func install(_ candidates: [LumoSkillCandidate], source: String) -> LumoSkillInstallReport {
        let report = installer.install(candidates, source: source)
        reload()
        lastNote = report.message
        return report
    }

    /// 从预检结果里按勾选导入
    @discardableResult
    func install(bundle: LumoSkillBundle, selecting dirs: Set<String>) -> LumoSkillInstallReport {
        let picked = bundle.candidates.filter { dirs.contains($0.dir) }
        return install(picked, source: bundle.source)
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

    /// 某个技能的历史版本。传目录名或显示名都行。
    func history(for name: String) -> [RevisionEntry] {
        revisions.history(kind: .skill, target: resolveDir(name) ?? name)
    }

    func allRevisions() -> [RevisionEntry] {
        revisions.allEntries(kind: .skill)
    }

    /// 回滚到某一版。回滚前先留一版，所以可以再回滚回来；现在多出来的文件不自动删。
    @discardableResult
    func rollback(to entry: RevisionEntry) -> String {
        guard entry.kind == .skill else { return "这条记录不是技能版本，不能回滚到这里" }
        guard LumoSkillPath.isUsableDirName(entry.target) else {
            return "回滚失败：记录里的技能目录名不安全"
        }
        do {
            let payload = try revisions.payload(for: entry)
            guard payload.files.keys.contains(where: { !$0.contains("/") && LumoSkillText.isMainFile($0) }) else {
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
                guard RevisionFiles.isSafeRelative(rel), LumoSkillPath.isSafeRelative(rel) else { continue }
                let url = d.appendingPathComponent(rel)
                guard LumoSkillPath.isInside(url, root: d) else { continue }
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

    /// 从 .md 文件导入（单个文件，内容按纯文本读，不执行）
    func importFile(_ url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
        if values?.isSymbolicLink == true { return "这是符号链接，不导入" }
        if let size = values?.fileSize, size > LumoSkillLimits.maxFileBytes {
            return "这个文件超过 \(LumoSkillLimits.maxFileBytes / 1024) KB，不导入"
        }
        guard let data = try? Data(contentsOf: url), let raw = LumoSkillText.decode(data) else {
            return "读不到这个文件（或不是 UTF-8 文本）"
        }
        let parsed = LumoSkillFrontMatterParser.parse(raw)
        let name = parsed.name ?? url.deletingPathExtension().lastPathComponent
        let res = save(name: name, desc: parsed.description ?? "", body: parsed.body)
        return res.hasPrefix("error") ? res : "已导入技能「\(name)」"
    }

    func delete(_ name: String) {
        let folder = resolveDir(name) ?? name
        guard LumoSkillPath.isUsableDirName(folder) else {
            lastNote = "技能目录名不安全，什么都没删"
            return
        }
        let d = dir.appendingPathComponent(folder, isDirectory: true)
        let kept = snapshot(folder, label: "删除前的版本", reason: "删除前（可从版本记录回滚）")
        let existed = FileManager.default.fileExists(atPath: d.path)
        let removed = installer.remove(dir: folder)
        // 删掉之后把这个名字从启用状态里清掉，免得同名新技能继承旧的停用状态
        reload()
        activation = activation.pruning(known: installedDirs)
        activationFile.save(activation)
        if !existed {
            lastNote = "技能「\(folder)」本来就不在磁盘上，已从列表移除"
        } else if kept != nil {
            lastNote = removed
                ? "已删除技能「\(folder)」。删除前的正文存在版本记录里，需要时可以回滚恢复。"
                : "技能「\(folder)」没能从磁盘删掉（可能被占用），版本记录里留了一份正文。"
        } else {
            lastNote = "已删除技能「\(folder)」，但版本记录没写成（目录为空或读不到），没法从这里回滚。"
        }
    }

    static func splitFrontMatter(_ raw: String) -> ([String: String], String) {
        let parsed = LumoSkillFrontMatterParser.parse(raw)
        return (parsed.fields, parsed.body)
    }

    /// 写一个内置技能到 skills/ 目录（已存在则跳过）
    private func writeSkill(_ name: String, desc: String, body: String) {
        guard let clean = LumoSkillName.safeDir(name) else { return }
        let d = dir.appendingPathComponent(clean, isDirectory: true)
        let values = try? d.resourceValues(forKeys: [.isSymbolicLinkKey])
        if values?.isSymbolicLink == true { return }
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let f = d.appendingPathComponent(LumoSkillLimits.mainFileName)
        guard !FileManager.default.fileExists(atPath: f.path) else { return }
        let text = """
        ---
        name: \(clean)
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
        let subs = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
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
        try? demo.write(to: d.appendingPathComponent(LumoSkillLimits.mainFileName),
                        atomically: true, encoding: .utf8)
    }
}

extension ToolRunner {
    static let skillSpecs: [ToolSpec] = [
        ToolSpec(name: "skill_list",
                 description: "列出已安装的技能。技能是预置的提示词包，用于特定类型任务。",
                 parameters: [:], required: []),

        ToolSpec(name: "skill_read",
                 description: "读取某个技能的完整指令（或它目录里的一份参考文档），然后按它执行任务。",
                 parameters: ["name": ["type": "string", "description": "技能名"],
                              "file": ["type": "string", "description": "可选：要读的参考文档文件名（如 RECIPES.md）；不传就是 SKILL.md 正文"]],
                 required: ["name"]),

        ToolSpec(name: "skill_write",
                 description: "创建或更新一个技能，保存到本机。当你发现某类任务会反复出现、或用户说「记住这个做法」时用它固化下来。写完后下次用 skill_read 就能取回。",
                 parameters: ["name": ["type": "string", "description": "技能名，英文短横线，如 web-page"],
                              "description": ["type": "string", "description": "一句话说明"],
                              "body": ["type": "string", "description": "技能正文（Markdown 指令）"]],
                 required: ["name", "body"])
    ]
}
