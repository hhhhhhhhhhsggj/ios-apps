import Foundation

// MARK: - Lumo 技能安装器（崩溃安全、不覆盖同名已有技能）
//
// 写入流程（两步提交，任何时刻被杀都不会留下半个技能）：
//   1. stage：把每个技能的 SKILL.md 与参考文档写进 skills/.staging/<token>/<目录>/…（.atomic 写文件），
//      同时写日志 skills/.lumo-install-journal.json（phase = staged）。
//   2. commit：日志改成 committing；逐个目录 FileManager.moveItem（同卷 rename，原子）到 skills/<目录>；
//      每移一个就把进度写回日志。全部完成后日志标记 committed 并删掉暂存区与日志。
//   3. recover：下次启动（SkillStore.init）读日志——
//        · 没有日志：清掉残留的 .staging / .trash 垃圾；
//        · staged：还没动过任何正式目录 → 直接丢掉暂存区；
//        · committing：已移走的技能是完整的（移动前暂存内容已写完），没移完的继续移 → 结果一致。
//
// 硬规则：
//   · 目标目录已存在 → 不覆盖。跳过并在报告里写明「保留原技能」。
//   · 目录名必须是 LumoSkillName.safeDir 洗过的安全名；最终路径必须仍在 skills/ 里。
//   · 只写文本文件；不执行、不解释、不 shell 任何内容。

struct LumoSkillFailure: Identifiable, Hashable, Sendable {
    let dir: String
    let reason: String
    var id: String { dir + "|" + reason }
}

struct LumoSkillInstallReport: Sendable {
    var installed: [String] = []
    var skippedExisting: [String] = []
    var failures: [LumoSkillFailure] = []
    var notes: [String] = []
    var recoveredNote: String = ""

    var touchedDisk: Bool { !installed.isEmpty || !failures.isEmpty || !recoveredNote.isEmpty }

    /// 给界面看的一句话（不夸大：没写成功就说没写成功）
    var message: String {
        var parts: [String] = []
        if installed.isEmpty {
            parts.append("没有写入任何技能")
        } else {
            parts.append("已导入 \(installed.count) 个技能：\(installed.prefix(6).joined(separator: "、"))\(installed.count > 6 ? " 等" : "")。只存了文本，没有运行里面的任何内容。")
        }
        if !skippedExisting.isEmpty {
            parts.append("跳过 \(skippedExisting.count) 个同名已存在的技能（保留原有内容，没有覆盖）：\(skippedExisting.prefix(6).joined(separator: "、"))\(skippedExisting.count > 6 ? " 等" : "")。")
        }
        for f in failures.prefix(4) {
            parts.append("「\(f.dir)」没写成：\(f.reason)")
        }
        if failures.count > 4 { parts.append("还有 \(failures.count - 4) 个失败项") }
        if !recoveredNote.isEmpty { parts.append(recoveredNote) }
        if !notes.isEmpty { parts.append(notes.joined(separator: "；")) }
        return parts.joined(separator: " ")
    }
}

/// 安装日志（崩溃恢复用）
struct LumoSkillJournal: Codable, Equatable, Sendable {
    enum Phase: String, Codable { case staged, committing, committed }
    var token: String
    var phase: Phase
    var items: [String]      // 计划提交的目录名
    var done: [String]       // 已经移进 skills/ 的目录名
}

final class LumoSkillInstaller {
    let root: URL
    private let fm = FileManager.default

    init(root: URL) {
        self.root = root
    }

    var stagingRoot: URL { root.appendingPathComponent(".staging", isDirectory: true) }
    var trashRoot: URL { root.appendingPathComponent(".trash", isDirectory: true) }
    var journalURL: URL { root.appendingPathComponent(".lumo-install-journal.json") }

    // MARK: 查询

    /// 已经装好的目录名（大小写不敏感占位用；实际存在性每次现查磁盘）
    func existingDirs() -> Set<String> {
        let subs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        var out = Set<String>()
        for u in subs {
            let name = u.lastPathComponent
            if name.hasPrefix(".") { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else { continue }
            out.insert(name)
        }
        return out
    }

    /// 某个目录名是否已被占用（含大小写不敏感匹配，避免在大小写不敏感的卷上撞车）
    func isTaken(_ dir: String) -> Bool {
        let lower = dir.lowercased()
        if existingDirs().contains(where: { $0.lowercased() == lower }) { return true }
        return false
    }

    // MARK: 提交

    /// 把候选技能写进 skills/。已有同名目录的跳过（不覆盖）。
    /// - Parameters:
    ///   - candidates: 用户在预检里勾选的技能
    ///   - source: 来源说明，写进日志与备注（纯文本）
    func install(_ candidates: [LumoSkillCandidate], source: String) -> LumoSkillInstallReport {
        var report = LumoSkillInstallReport()
        guard !candidates.isEmpty else {
            report.notes.append("没有勾选任何技能，什么都没写")
            return report
        }
        guard candidates.count <= LumoSkillLimits.maxSkillsPerBundle else {
            report.notes.append("一次最多导入 \(LumoSkillLimits.maxSkillsPerBundle) 个技能，请分批")
            return report
        }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            report.failures.append(LumoSkillFailure(dir: "(skills)", reason: "建不了 skills 目录：\(error.localizedDescription)"))
            return report
        }

        // 先落暂存区：任何一步失败都不会碰到正式目录。
        let token = String(UUID().uuidString.prefix(8))
        let stageRoot = stagingRoot.appendingPathComponent(token, isDirectory: true)
        var stagedDirs: [String] = []
        var taken = Set(existingDirs().map { $0.lowercased() })

        do {
            try fm.createDirectory(at: stageRoot, withIntermediateDirectories: true)
        } catch {
            report.failures.append(LumoSkillFailure(dir: "(staging)", reason: "建不了暂存区：\(error.localizedDescription)"))
            return report
        }

        for c in candidates {
            let dir = c.dir
            guard LumoSkillName.isSafeDirName(dir), LumoSkillPath.isSafeRelative(dir) else {
                report.failures.append(LumoSkillFailure(dir: dir, reason: "目录名不安全，已拒绝写入"))
                continue
            }
            if taken.contains(dir.lowercased()) || isTaken(dir) {
                report.skippedExisting.append(dir)
                continue
            }
            let targetDir = stageRoot.appendingPathComponent(dir, isDirectory: true)
            do {
                try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                // 主文件固定写成 SKILL.md
                try writeText(c.mainText, to: targetDir.appendingPathComponent(LumoSkillLimits.mainFileName))
                for a in c.assets {
                    guard LumoSkillPath.isSafeRelative(a.path), !LumoSkillText.isMainFile(a.path) else { continue }
                    let url = targetDir.appendingPathComponent(a.path)
                    guard LumoSkillPath.isInside(url, root: targetDir) else {
                        report.notes.append("「\(dir)」的参考文件 \(a.path) 路径不安全，未写入")
                        continue
                    }
                    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try writeText(a.text, to: url)
                }
                taken.insert(dir.lowercased())
                stagedDirs.append(dir)
            } catch {
                try? fm.removeItem(at: targetDir)
                report.failures.append(LumoSkillFailure(dir: dir, reason: "写入暂存区失败：\(error.localizedDescription)"))
            }
        }

        guard !stagedDirs.isEmpty else {
            try? fm.removeItem(at: stageRoot)
            if !report.skippedExisting.isEmpty {
                report.notes.append("勾选的技能都已有同名目录，没有覆盖任何内容")
            }
            return report
        }

        // 日志：一旦写成就只有 staged / committing / committed 三种状态，恢复逻辑据此决定回滚还是补完。
        var journal = LumoSkillJournal(token: token, phase: .staged, items: stagedDirs, done: [])
        do {
            try writeJournal(journal)
        } catch {
            try? fm.removeItem(at: stageRoot)
            report.failures.append(LumoSkillFailure(dir: "(journal)", reason: "写安装日志失败，已放弃本次导入：\(error.localizedDescription)"))
            return report
        }

        // 提交
        journal.phase = .committing
        try? writeJournal(journal)
        for dir in stagedDirs {
            let staged = stageRoot.appendingPathComponent(dir, isDirectory: true)
            let final = root.appendingPathComponent(dir, isDirectory: true)
            guard fm.fileExists(atPath: staged.appendingPathComponent(LumoSkillLimits.mainFileName).path) else {
                report.failures.append(LumoSkillFailure(dir: dir, reason: "暂存内容不完整（缺 SKILL.md），没有提交"))
                try? fm.removeItem(at: staged)
                continue
            }
            // 提交前再查一次：同名已存在就不动它（保护旧技能）。
            if fm.fileExists(atPath: final.path) || isTaken(dir) {
                report.skippedExisting.append(dir)
                try? fm.removeItem(at: staged)
                continue
            }
            guard LumoSkillPath.isInside(final, root: root) else {
                report.failures.append(LumoSkillFailure(dir: dir, reason: "目标路径越出 skills 目录，已拒绝"))
                try? fm.removeItem(at: staged)
                continue
            }
            do {
                try fm.moveItem(at: staged, to: final)   // 同卷 rename，原子
                journal.done.append(dir)
                report.installed.append(dir)
                try? writeJournal(journal)
            } catch {
                report.failures.append(LumoSkillFailure(dir: dir, reason: "提交失败：\(error.localizedDescription)"))
            }
        }

        journal.phase = .committed
        try? writeJournal(journal)
        try? fm.removeItem(at: stageRoot)
        try? fm.removeItem(at: journalURL)
        purgeTrash()
        if report.installed.isEmpty && report.failures.isEmpty {
            report.notes.append("来源：\(source)")
        }
        return report
    }

    private func writeText(_ text: String, to url: URL) throws {
        guard let data = text.data(using: .utf8), data.count <= LumoSkillLimits.maxFileBytes else {
            throw NSError(domain: "lumo.skill.install", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "文本超过单文件上限"])
        }
        try data.write(to: url, options: .atomic)
    }

    private func writeJournal(_ j: LumoSkillJournal) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(j).write(to: journalURL, options: .atomic)
    }

    private func readJournal() -> LumoSkillJournal? {
        guard let d = try? Data(contentsOf: journalURL) else { return nil }
        return try? JSONDecoder().decode(LumoSkillJournal.self, from: d)
    }

    // MARK: 崩溃恢复

    /// App 启动 / 技能页刷新时调用。返回给用户看的说明（没有需要恢复的就返回 nil）。
    @discardableResult
    func recoverIfNeeded() -> String? {
        var note: String?
        if fm.fileExists(atPath: journalURL.path) {
            if let j = readJournal() {
                let stageRoot = stagingRoot.appendingPathComponent(j.token, isDirectory: true)
                switch j.phase {
                case .staged:
                    // 还没提交：正式目录一个都没动
                    try? fm.removeItem(at: stageRoot)
                    note = "上次导入中断在暂存阶段，已清掉暂存区（没有改动任何已有技能）。"
                case .committing:
                    var finished = 0
                    var kept = 0
                    for dir in j.items where !j.done.contains(dir) {
                        guard LumoSkillPath.isUsableDirName(dir) else { continue }
                        let staged = stageRoot.appendingPathComponent(dir, isDirectory: true)
                        let final = root.appendingPathComponent(dir, isDirectory: true)
                        guard fm.fileExists(atPath: staged.path) else { continue }
                        guard fm.fileExists(atPath: staged.appendingPathComponent(LumoSkillLimits.mainFileName).path) else {
                            try? fm.removeItem(at: staged)
                            continue
                        }
                        if fm.fileExists(atPath: final.path) || !LumoSkillPath.isInside(final, root: root) {
                            // 目标已经有了：保留原技能，丢掉暂存副本
                            try? fm.removeItem(at: staged)
                            kept += 1
                            continue
                        }
                        if (try? fm.moveItem(at: staged, to: final)) != nil { finished += 1 }
                    }
                    try? fm.removeItem(at: stageRoot)
                    var bits: [String] = ["上次导入中途被打断，已恢复：完成 \(j.done.count) 个"]
                    if finished > 0 { bits.append("补完 \(finished) 个") }
                    if kept > 0 { bits.append("保留同名已有 \(kept) 个（未覆盖）") }
                    note = bits.joined(separator: "，") + "。"
                case .committed:
                    try? fm.removeItem(at: stageRoot)
                }
            } else {
                // 日志本身损坏：正式目录都是原子改名出来的，不存在半个技能，只需清理暂存区
                note = "安装日志损坏，已清掉暂存区；正式技能目录没有被改动。"
            }
            try? fm.removeItem(at: journalURL)
        }
        // 没有日志：残留的暂存 / 回收站都是垃圾，清掉。
        purgeStaging()
        purgeTrash()
        return note
    }

    /// 清掉暂存区里所有残留（没有日志时它们不可能再被提交）
    func purgeStaging() {
        let subs = (try? fm.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: nil)) ?? []
        for u in subs { try? fm.removeItem(at: u) }
    }

    func purgeTrash() {
        let subs = (try? fm.contentsOfDirectory(at: trashRoot, includingPropertiesForKeys: nil)) ?? []
        for u in subs { try? fm.removeItem(at: u) }
    }

    // MARK: 删除（先移进回收站再删；快照由调用方先做）

    /// 删除一个技能目录：先改名到 .trash（原子），再删。返回是否删掉了东西。
    @discardableResult
    func remove(dir: String) -> Bool {
        guard LumoSkillPath.isUsableDirName(dir) else { return false }
        let target = root.appendingPathComponent(dir, isDirectory: true)
        guard fm.fileExists(atPath: target.path), LumoSkillPath.isInside(target, root: root) else { return false }
        let token = String(UUID().uuidString.prefix(8))
        let trashDir = trashRoot.appendingPathComponent(token, isDirectory: true)
        let parked = trashDir.appendingPathComponent(dir, isDirectory: true)
        do {
            try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
            try fm.moveItem(at: target, to: parked)
        } catch {
            // 改名失败就退回普通删除（不静默失败）
            try? fm.removeItem(at: target)
            purgeTrash()
            return !fm.fileExists(atPath: target.path)
        }
        try? fm.removeItem(at: trashDir)
        return true
    }
}
