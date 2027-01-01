import SwiftUI
import Foundation

// MARK: - 技能包安装页的模型
//
// 流程只有两步，且都由用户点：
//   1. 预检（选来源 → 只读清单与文本 → 出候选、冲突、跳过项），这一阶段一个字节都不写进 skills/；
//   2. 用户勾选后点「导入所选」→ LumoSkillInstaller 先写暂存区、记日志、再原子改名提交。
// 同名已存在的技能永远不覆盖（预检里就标成不可勾选，提交前还会再查一次磁盘）。

@MainActor
final class LumoSkillInstallModel: ObservableObject {

    @Published var urlText = ""
    @Published var busy = false
    @Published var busyNote = ""
    @Published var bundle: LumoSkillBundle?
    @Published var errorText = ""
    @Published var selected: Set<String> = []
    @Published var report: LumoSkillInstallReport?

    private var store: SkillStore { SkillStore.shared }

    // MARK: 派生状态

    /// 磁盘上已经有同名的目录（不区分大小写）→ 不可勾选、不会覆盖
    func isConflict(_ dir: String) -> Bool {
        store.installedDirs.contains(where: { $0.lowercased() == dir.lowercased() })
    }

    var conflicts: Set<String> {
        guard let b = bundle else { return [] }
        return Set(b.candidates.filter { isConflict($0.dir) }.map { $0.dir })
    }

    var importable: [LumoSkillCandidate] {
        guard let b = bundle else { return [] }
        return b.candidates.filter { !isConflict($0.dir) }
    }

    var selectedCandidates: [LumoSkillCandidate] {
        importable.filter { selected.contains($0.dir) }
    }

    var canImport: Bool { !busy && !selectedCandidates.isEmpty }

    // MARK: 预检入口

    func preflightURL() {
        let raw = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ref = LumoGitHubURL.parse(raw) else {
            bundle = nil
            selected = []
            report = nil
            errorText = "只支持公开的 github.com 仓库或目录链接，例如 https://github.com/emilkowalski/skills 或 https://github.com/emilkowalski/skills/tree/main/skills"
            return
        }
        start("正在读取 GitHub 目录清单（只读文本，不会运行任何东西）…")
        Task { [weak self] in
            do {
                let info = try await LumoSkillFetcher.githubBundle(ref)
                guard let self = self else { return }
                self.finish(info)
            } catch {
                self?.fail(error)
            }
        }
    }

    /// 内置 Emil 设计技能包：完全离线，读 App 包里的 EmilSkills.zip
    func preflightBuiltin() {
        start("正在读内置的 Emil 设计技能包（离线）…")
        preflight {
            let info = try LumoSkillFetcher.builtinBundle()
            return info
        }
    }

    private func preflight(_ work: @escaping @Sendable () throws -> LumoSkillBundle) {
        Task { [weak self] in
            do {
                let result=try await Task.detached(priority:.userInitiated) { try work() }.value
                self?.finish(result)
            } catch { self?.fail(error) }
        }
    }

    func preflightZip(_ url: URL) {
        start("正在预检 ZIP（只看清单，只解压技能里的文本文件）…")
        preflight { try LumoSkillFetcher.zipBundle(url: url) }
    }

    func preflightFolder(_ url: URL) {
        start("正在预检文件夹（只读文本文件）…")
        preflight { try LumoSkillFetcher.folderBundle(url: url) }
    }

    // MARK: 勾选 / 导入

    func toggle(_ dir: String) {
        guard !isConflict(dir) else { return }
        if selected.contains(dir) { selected.remove(dir) } else { selected.insert(dir) }
    }

    func selectAllImportable() { selected = Set(importable.map { $0.dir }) }
    func clearSelection() { selected = [] }

    /// 明确的手动导入：用户按下按钮才会写盘
    func importSelected() {
        guard let b = bundle, canImport else { return }
        let picked = selectedCandidates
        let rep = store.install(picked, source: b.source)
        report = rep
        selected.subtract(rep.installed)
        // 冲突状态变了：把已经装上的从勾选里去掉
        selected = selected.filter { !isConflict($0) }
        if rep.installed.isEmpty && rep.skippedExisting.isEmpty && rep.failures.isEmpty {
            errorText = rep.notes.isEmpty ? "没有写入任何技能" : rep.notes.joined(separator: "；")
        } else {
            errorText = ""
        }
    }

    func clearReport() { report = nil }

    // MARK: 内部

    private func start(_ note: String) {
        busy = true
        busyNote = note
        errorText = ""
        report = nil
        bundle = nil
        selected = []
    }

    private func finish(_ info: LumoSkillBundle) {
        busy = false
        busyNote = ""
        bundle = info
        // 默认勾上「可以导入的」（同名已存在的不可勾选），用户仍可以逐个取消
        selected = Set(info.candidates.filter { !isConflict($0.dir) }.map { $0.dir })
        if info.candidates.isEmpty {
            errorText = info.notes.isEmpty ? "这个来源里没有找到含 SKILL.md 的技能" : info.notes.joined(separator: "；")
        }
    }

    private func fail(_ error: Error) {
        busy = false
        busyNote = ""
        bundle = nil
        selected = []
        errorText = error.localizedDescription
    }
}
