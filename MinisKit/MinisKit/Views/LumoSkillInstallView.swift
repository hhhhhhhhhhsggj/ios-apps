import SwiftUI
import UniformTypeIdentifiers

// MARK: - 安装技能包（预检 → 勾选 → 明确导入）

@MainActor
struct LumoSkillInstallView: View {
    @StateObject private var model = LumoSkillInstallModel()
    @ObservedObject private var store = SkillStore.shared

    var body: some View {
        Form {
            sourceSection
            if model.busy { busySection }
            if !model.errorText.isEmpty { messageSection(model.errorText, symbol: "exclamationmark.triangle") }
            if let b = model.bundle { preflightSection(b) }
            if let r = model.report { reportSection(r) }
        }
        .formStyle(.grouped)
        .navigationTitle("安装技能包")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.reload() }
    }

    // MARK: 来源

    private var sourceSection: some View {
        Section {
            TextField("https://github.com/owner/repo", text: $model.urlText)
                .font(.system(size: 13, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .disabled(model.busy)

            Button {
                model.preflightURL()
            } label: {
                Label("预检这个链接", systemImage: "checklist")
            }
            .disabled(model.busy)

            Button {
                model.preflightBuiltin()
            } label: {
                Label("Emil 设计技能包（离线）", systemImage: "shippingbox")
            }
            .disabled(model.busy)

            Button {
                FilePick.pick([.zip]) { u in
                    guard let u else { return }
                    model.preflightZip(u)
                }
            } label: {
                Label("选择 ZIP…", systemImage: "doc.zipper")
            }
            .disabled(model.busy)

            Button {
                FilePick.pickFolder { u in
                    guard let u else { return }
                    model.preflightFolder(u)
                }
            } label: {
                Label("选择文件夹…", systemImage: "folder")
            }
            .disabled(model.busy)
        } header: {
            Text("来源")
        } footer: {
            Text("支持公开 GitHub 仓库 / 仓库里的一个目录、仓库 ZIP、本地文件夹、内置的 Emil 设计技能包（17 个技能，离线）。\n只读文本：SKILL.md 与白名单里的参考文档（.md / .txt / .json / .yml 等）；脚本、二进制、符号链接、超大文件和压缩比异常的条目都跳过。\n绝不执行里面的任何内容，也不会自动发命令。先预检，勾选之后点「导入所选」才会写盘。")
        }
    }

    private var busySection: some View {
        Section {
            HStack(spacing: 8) {
                ProgressView()
                Text(model.busyNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func messageSection(_ text: String, symbol: String) -> some View {
        Section {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("提示")
        }
    }

    // MARK: 预检结果

    @ViewBuilder
    private func preflightSection(_ b: LumoSkillBundle) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(b.source)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Text(summaryLine(b))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !b.licenseNote.isEmpty {
                    Text(b.licenseNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(b.candidates) { c in
                LumoSkillCandidateRow(candidate: c,
                                      conflict: model.isConflict(c.dir),
                                      on: model.selected.contains(c.dir)) {
                    model.toggle(c.dir)
                }
            }
            if !b.notes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(b.notes.enumerated()), id: \.offset) { item in
                        Text("· \(item.element)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(spacing: 14) {
                Button("全选可导入") { model.selectAllImportable() }
                    .font(.footnote)
                    .disabled(model.busy || model.importable.isEmpty)
                Button("清空") { model.clearSelection() }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .disabled(model.busy || model.selected.isEmpty)
            }
        } header: {
            Text("预检结果")
        } footer: {
            Text("勾选是默认全部选上「可以导入的」；同名已存在的技能不可勾选，也不会被覆盖。这里只是预检，还没有写任何文件。")
        }

        Section {
            Button {
                model.importSelected()
            } label: {
                Label(importTitle, systemImage: "square.and.arrow.down.on.square")
                    .font(.system(size: 15, weight: .semibold))
            }
            .disabled(!model.canImport)
        } header: {
            Text("手动导入")
        } footer: {
            Text("点上面这个按钮才会真正写入 skills/。写入是崩溃安全的：先写暂存区并记日志，再逐个原子改名提交；同名已存在的技能在任何一步都不会被覆盖。")
        }
    }

    private var importTitle: String {
        let n = model.selectedCandidates.count
        return n == 0 ? "导入所选（没有勾选）" : "导入所选的 \(n) 个技能"
    }

    private func summaryLine(_ b: LumoSkillBundle) -> String {
        let total = b.candidates.count
        let conflict = model.conflicts.count
        let kb = max(1, b.totalBytes / 1024)
        var bits = ["共 \(total) 个技能", "\(kb) KB 文本"]
        if conflict > 0 { bits.append("其中 \(conflict) 个同名已存在（不会覆盖）") }
        if total == 0 { bits.append("没有可导入的候选") }
        return bits.joined(separator: " · ")
    }

    // MARK: 导入结果

    private func reportSection(_ r: LumoSkillInstallReport) -> some View {
        Section {
            Text(r.message)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !r.installed.isEmpty {
                Text("已写入：\(r.installed.joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !r.skippedExisting.isEmpty {
                Text("保留未覆盖：\(r.skippedExisting.joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(r.failures) { f in
                Text("失败 · \(f.dir)：\(f.reason)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("导入结果")
        } footer: {
            Text("导入的技能可以在技能页逐个停用、在会话里单独控制；覆盖 / 删除 / 回滚前的版本都留在版本记录里。")
        }
    }
}

// MARK: - 单个候选技能行

@MainActor
struct LumoSkillCandidateRow: View {
    let candidate: LumoSkillCandidate
    let conflict: Bool
    let on: Bool
    let onToggle: () -> Void

    private var binding: Binding<Bool> {
        Binding(get: { on }, set: { _ in onToggle() })
    }

    private var sizeText: String {
        let bytes = candidate.totalBytes
        if bytes < 1024 { return "\(bytes) 字节" }
        return String(format: "%.1f KB", Double(bytes) / 1024.0)
    }

    var body: some View {
        Toggle(isOn: binding) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(candidate.displayName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(conflict ? .secondary : .primary)
                        .lineLimit(1)
                    if candidate.disableModelInvocation {
                        Text("仅手动")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                if candidate.displayName != candidate.dir {
                    Text("目录：\(candidate.dir)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                if !candidate.summary.isEmpty {
                    Text(candidate.summary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                Text(rowMeta)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                if conflict {
                    Text("skills/ 里已有同名技能：保留原技能，不覆盖，已跳过")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !candidate.skipped.isEmpty {
                    Text(skippedText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
        }
        .disabled(conflict)
    }

    private var rowMeta: String {
        var bits = ["SKILL.md", "\(candidate.fileCount) 个文件", sizeText]
        if !candidate.assets.isEmpty {
            bits.append("参考：" + candidate.assetNames.prefix(4).joined(separator: "、")
                        + (candidate.assetNames.count > 4 ? " 等" : ""))
        }
        if candidate.disableModelInvocation {
            bits.append("disable-model-invocation")
        }
        return bits.joined(separator: " · ")
    }

    private var skippedText: String {
        let names = candidate.skipped.prefix(3).map { "\($0.path)（\($0.reason)）" }.joined(separator: "、")
        let more = candidate.skipped.count > 3 ? " 等 \(candidate.skipped.count) 个" : ""
        return "跳过：\(names)\(more)"
    }
}
