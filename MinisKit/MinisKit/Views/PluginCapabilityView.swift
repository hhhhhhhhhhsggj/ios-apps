import SwiftUI

// MARK: - 能力审计（插件）

/// 只显示静态能核对的事实；看不出的一律写「未知」，不写「安全」。
@MainActor
struct PluginCapabilitySection: View {
    let plugin: Plugin

    private var r: PluginAuditReport { PluginAudit.report(for: plugin) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "能力审计")
            VStack(alignment: .leading, spacing: 10) {
                itemRow(r.exposure)
                itemRow(r.watchdog)
                ForEach(r.tools) { cap in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(LumoTheme.indigo)
                            Text(cap.toolName)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            if !cap.hosts.isEmpty {
                                Text(cap.hosts.joined(separator: " · "))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                        ForEach(PluginAudit.items(for: cap)) { it in itemRow(it) }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                noteBlock("边界（本地插件）", PluginAudit.boundary)
                noteBlock("边界（DSH 插件另算）", PluginAudit.dshBoundary)
                noteBlock("能检测到的", CapabilityReadme.detectable)
                noteBlock("检测不到、写「未知」的", CapabilityReadme.unknown)
            }
            .padding(13)
            .lumoCard(radius: 16, tint: LumoTheme.cyan)
        }
    }

    private func itemRow(_ it: AuditItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: it.level.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint(it.level))
                Text(it.title)
                    .font(.caption2.weight(.semibold))
                Text(it.level.label)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tint(it.level))
            }
            Text(it.detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func noteBlock(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tint(_ level: AuditLevel) -> Color {
        switch level {
        case .detected: return Color.orange
        case .none: return Color.green
        case .unknown: return Color.secondary
        }
    }
}

// MARK: - 失败隔离（插件）

/// 加载失败 / 被同名挤掉 / 连续失败被暂停：都只影响那一个插件或工具，不拖累别的。
@MainActor
struct PluginIsolationSection: View {
    @ObservedObject private var store = PluginStore.shared

    private var failing: [ToolHealth] { store.health.filter { $0.failures > 0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "失败隔离")
            VStack(alignment: .leading, spacing: 9) {
                if store.failures.isEmpty && store.shadowed.isEmpty && failing.isEmpty {
                    Text("没有加载失败、没有被挤掉的工具、也没有工具被暂停。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !store.failures.isEmpty {
                    labelLine("加载失败 \(store.failures.count) 个（只是读不出来，文件还在，其它插件照常）", tint: .orange)
                    ForEach(store.failures, id: \.self) { f in
                        Text(f)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if !store.shadowed.isEmpty {
                    labelLine("不会交给模型的工具 \(store.shadowed.count) 个", tint: .orange)
                    ForEach(store.shadowed) { c in
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(c.owner) → \(c.tool)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text(c.reason)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if !failing.isEmpty {
                    labelLine("运行失败记录（本次运行）", tint: .orange)
                    ForEach(failing) { h in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("\(h.owner) → \(h.tool)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                LumoPill(text: h.quarantined ? "已暂停" : "失败 \(h.failures) 次",
                                         icon: h.quarantined ? "pause.circle.fill" : "exclamationmark.triangle",
                                         tint: h.quarantined ? Color.orange : Color.secondary)
                                Spacer(minLength: 0)
                                if h.quarantined {
                                    Button("恢复") { store.resume(key: h.key) }
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(LumoTheme.blue)
                                        .buttonStyle(.plain)
                                }
                            }
                            if !h.lastMessage.isEmpty {
                                Text(h.lastMessage)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(3)
                            }
                        }
                    }
                    if !store.quarantined.isEmpty {
                        Button("全部恢复") { store.resumeAll() }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LumoTheme.blue)
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 16, tint: LumoTheme.indigo, elevated: false)
            Text("连续失败 \(PluginStore.failureThreshold) 次才暂停，而且只在本次运行内：插件文件一个字节都没动，重启 App 或点「恢复」就重新交给模型。别的插件的工具全程不受影响。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func labelLine(_ t: String, tint: Color) -> some View {
        Text(t)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - 空草稿 / 坏文件（只列出来，用户点才删）

@MainActor
struct PluginDraftSection: View {
    @ObservedObject private var store = PluginStore.shared
    @State private var selected: Set<String> = []
    @State private var pending: [String] = []
    @State private var pendingSummary = ""
    @State private var msg = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "草稿与坏文件 (\(store.drafts.count))")
            if store.drafts.isEmpty {
                Text("没有草稿或坏文件：plugins 里每个 .json 都能解析出有名字、带脚本的工具。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lumoCard(radius: 16, tint: LumoTheme.violet, elevated: false)
            } else {
                VStack(spacing: 10) {
                    ForEach(store.drafts) { d in row(d) }
                }
                HStack(spacing: 12) {
                    Button {
                        ask(Array(selected).sorted())
                    } label: {
                        Label("清理选中的 \(selected.count) 个", systemImage: "trash")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(selected.isEmpty ? Color.secondary : Color.red)
                    }
                    .buttonStyle(.plain)
                    .disabled(selected.isEmpty)

                    Spacer(minLength: 0)

                    Button {
                        ask(store.drafts.map { $0.fileName })
                    } label: {
                        Label("清理全部 \(store.drafts.count) 个", systemImage: "trash.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
            }
            if !msg.isEmpty {
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !store.drafts.isEmpty {
                Text("一个都不会自动删。点清理后先把原文件存进版本记录再删；删错了在下面「已清理 / 已删除插件的版本」里点「恢复文件」就能拿回来。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert("清理这些草稿 / 坏文件？", isPresented: Binding(
            get: { !pending.isEmpty },
            set: { if !$0 { pending = [] } })) {
            Button("清理", role: .destructive) {
                let list = pending
                pending = []
                let r = store.cleanupDrafts(list)
                msg = r
                selected.subtract(list)
            }
            Button("取消", role: .cancel) { pending = [] }
        } message: {
            Text(pendingSummary)
        }
    }

    private func row(_ d: DraftCandidate) -> some View {
        let on = selected.contains(d.fileName)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Button {
                    if on { selected.remove(d.fileName) } else { selected.insert(d.fileName) }
                } label: {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(on ? LumoTheme.violet : Color.secondary)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    Text(d.fileName)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        LumoPill(text: d.kind.title,
                                 icon: d.kind.isDead ? "exclamationmark.triangle" : "pencil",
                                 tint: d.kind.isDead ? Color.orange : Color.secondary)
                        Text("\(d.sizeBytes) 字节")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 0)
                Button("删这个") { ask([d.fileName]) }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.red)
                    .buttonStyle(.plain)
            }
            Text(d.reason)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 14, tint: d.kind.isDead ? Color.orange : LumoTheme.violet, elevated: false)
    }

    private func ask(_ names: [String]) {
        guard !names.isEmpty else { return }
        pending = names
        pendingSummary = "会删掉 \(names.count) 个文件：" + names.joined(separator: "、")
            + "。原内容会先存进版本记录，需要时可以回滚。"
    }
}

// MARK: - 插件版本记录（回滚）

@MainActor
struct PluginRevisionSection: View {
    @ObservedObject private var store = PluginStore.shared
    let plugin: Plugin
    @State private var pending: RevisionEntry?
    @State private var pendingMode = 0   // 0 = 回滚，1 = 删记录
    @State private var msg = ""

    private var entries: [RevisionEntry] { store.history(for: plugin.fileName) }

    private var alertTitle: LocalizedStringKey {
        pendingMode == 0 ? "回滚到这个版本？" : "删掉这条版本记录？"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "版本记录 (\(entries.count))")
            if entries.isEmpty {
                Text("还没有历史版本。覆盖保存、改开关、删文件、回滚之前都会先在这里留一版。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lumoCard(radius: 16, tint: LumoTheme.indigo, elevated: false)
            } else {
                VStack(spacing: 10) {
                    ForEach(entries) { e in row(e) }
                }
            }
            if !msg.isEmpty {
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !entries.isEmpty {
                Text("旧版本不会自动清掉；不想要了就点「删掉这条记录」。回滚前会先把现在这版也记一版，所以回滚本身也能撤回。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert(alertTitle, isPresented: Binding(
            get: { pending != nil },
            set: { if !$0 { pending = nil } })) {
            if let e = pending {
                if pendingMode == 0 {
                    Button("回滚", role: .destructive) {
                        pending = nil
                        msg = store.rollback(to: e)
                    }
                } else {
                    Button("删掉记录", role: .destructive) {
                        pending = nil
                        msg = store.discardRevision(e)
                    }
                }
                Button("取消", role: .cancel) { pending = nil }
            }
        } message: {
            if let e = pending {
                Text(pendingMode == 0
                     ? "会把 \(e.target) 写回 \(e.label)（\(PluginStore.stampFormatter.string(from: e.savedAt)) 那一版），现在的版本会先留一份。"
                     : "只删这条历史记录，不会动当前插件文件。")
            }
        }
    }

    private func row(_ e: RevisionEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LumoPill(text: e.label, icon: "clock.arrow.circlepath", tint: LumoTheme.indigo)
                Text(PluginStore.stampFormatter.string(from: e.savedAt))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            Text("\(e.reason) · \(e.fileCount) 个文件 / \(e.byteCount) 字节")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            if !e.note.isEmpty {
                Text(e.note)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button("回滚到这一版") {
                    pendingMode = 0
                    pending = e
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(LumoTheme.blue)
                .buttonStyle(.plain)

                Button("删掉这条记录") {
                    pendingMode = 1
                    pending = e
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 14, tint: LumoTheme.indigo, elevated: false)
    }
}

// MARK: - 技能版本记录（回滚）

@MainActor
struct SkillRevisionSection: View {
    @ObservedObject private var store = SkillStore.shared
    let skillName: String
    @State private var pending: RevisionEntry?
    @State private var pendingMode = 0
    @State private var msg = ""

    private var entries: [RevisionEntry] { store.history(for: skillName) }

    private var alertTitle: LocalizedStringKey {
        pendingMode == 0 ? "回滚到这个版本？" : "删掉这条版本记录？"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "版本记录 (\(entries.count))")
            if entries.isEmpty {
                Text("还没有历史版本。覆盖保存、删除、回滚这个技能之前都会先在这里留一版。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 8) {
                    ForEach(entries) { e in row(e) }
                }
            }
            if !msg.isEmpty {
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !entries.isEmpty {
                Text("回滚只写回快照里有的文件；现在多出来的文件不自动删。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert(alertTitle, isPresented: Binding(
            get: { pending != nil },
            set: { if !$0 { pending = nil } })) {
            if let e = pending {
                if pendingMode == 0 {
                    Button("回滚", role: .destructive) {
                        pending = nil
                        msg = store.rollback(to: e)
                    }
                } else {
                    Button("删掉记录", role: .destructive) {
                        pending = nil
                        msg = store.discardRevision(e)
                    }
                }
                Button("取消", role: .cancel) { pending = nil }
            }
        } message: {
            if let e = pending {
                Text(pendingMode == 0
                     ? "会把技能「\(e.target)」写回 \(e.label)（\(SkillStore.stampFormatter.string(from: e.savedAt)) 那一版），现在的版本会先留一份。"
                     : "只删这条历史记录，不会动当前技能目录。")
            }
        }
    }

    private func row(_ e: RevisionEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                LumoPill(text: e.label, icon: "clock.arrow.circlepath", tint: LumoTheme.indigo)
                Text(SkillStore.stampFormatter.string(from: e.savedAt))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            Text("\(e.reason) · \(e.fileCount) 个文件 / \(e.byteCount) 字节")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            if !e.note.isEmpty {
                Text(e.note)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button("回滚到这一版") {
                    pendingMode = 0
                    pending = e
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(LumoTheme.blue)
                .buttonStyle(.plain)

                Button("删掉这条记录") {
                    pendingMode = 1
                    pending = e
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 14, tint: LumoTheme.indigo, elevated: false)
    }
}

// MARK: - 技能能力审计（纯文本，不执行）

@MainActor
struct SkillCapabilitySection: View {
    let skill: Skill

    private var items: [AuditItem] { SkillAudit.items(body: skill.body, desc: skill.desc) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "审计说明")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { it in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Image(systemName: it.level.symbol)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(it.level == .detected ? Color.orange
                                                 : (it.level == .none ? Color.green : Color.secondary))
                            Text(it.title)
                                .font(.caption2.weight(.semibold))
                            Text(it.level.label)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        Text(it.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(SkillAudit.boundary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 16, tint: LumoTheme.cyan, elevated: false)
        }
    }
}

// MARK: - 已删除技能留下的版本（技能已不在列表里，但还能回滚）

@MainActor
struct SkillOrphanRevisionsSection: View {
    @ObservedObject private var store = SkillStore.shared
    @State private var pending: RevisionEntry?
    @State private var pendingMode = 0
    @State private var msg = ""

    private var orphans: [RevisionEntry] {
        let names = Set(store.skills.map { $0.name })
        var seen = Set<String>()
        var out: [RevisionEntry] = []
        for e in store.allRevisions() where !names.contains(e.target) {
            // 同一个技能只列最新一版，避免一长串
            if seen.insert(e.target).inserted { out.append(e) }
        }
        return out
    }

    private var alertTitle: LocalizedStringKey {
        pendingMode == 0 ? "把这个技能恢复回来？" : "删掉这条版本记录？"
    }

    var body: some View {
        if !orphans.isEmpty {
            Section {
                ForEach(orphans) { e in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(e.target)
                                .font(.system(size: 13, weight: .medium))
                            Text(SkillStore.stampFormatter.string(from: e.savedAt))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                            Spacer(minLength: 0)
                        }
                        Text("\(e.label) · \(e.reason) · \(e.fileCount) 个文件")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 14) {
                            Button("回滚恢复") {
                                pendingMode = 0
                                pending = e
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LumoTheme.blue)
                            .buttonStyle(.plain)

                            Button("删掉这条记录") {
                                pendingMode = 1
                                pending = e
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("已删除技能的版本 (\(orphans.count))")
            } footer: {
                Text("这些技能已经不在 skills/ 里了，但删除前 / 覆盖前的正文还在版本记录里。点「回滚恢复」会按原来的名字写回")
            }
            .alert(alertTitle, isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } })) {
                if let e = pending {
                    if pendingMode == 0 {
                        Button("恢复", role: .destructive) {
                            pending = nil
                            msg = store.rollback(to: e)
                        }
                    } else {
                        Button("删掉记录", role: .destructive) {
                            pending = nil
                            msg = store.discardRevision(e)
                        }
                    }
                    Button("取消", role: .cancel) { pending = nil }
                }
            } message: {
                if let e = pending {
                    Text(pendingMode == 0
                         ? "会把技能「\(e.target)」按 \(e.label)（\(SkillStore.stampFormatter.string(from: e.savedAt)) 的快照）恢复到 skills/ 下。"
                         : "只删这条历史记录，不会动任何技能文件。")
                }
            }
            if !msg.isEmpty {
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 已清理 / 已删除插件留下的版本（文件不在了，但还能回滚）

/// 清掉空草稿或删掉插件后，文件不在列表里了——它们的版本记录仍然能找回，入口就在这里。
@MainActor
struct PluginOrphanRevisionsSection: View {
    @ObservedObject private var store = PluginStore.shared
    @State private var pending: RevisionEntry?
    @State private var pendingMode = 0
    @State private var msg = ""

    private var orphans: [RevisionEntry] {
        let fm = FileManager.default
        var seen = Set<String>()
        var out: [RevisionEntry] = []
        for e in store.allRevisions() {
            if fm.fileExists(atPath: store.dir.appendingPathComponent(e.target).path) { continue }
            // 同一个文件只列最新一版，避免一长串
            if seen.insert(e.target).inserted { out.append(e) }
        }
        return out
    }

    private var alertTitle: LocalizedStringKey {
        pendingMode == 0 ? "把这个插件文件恢复回来？" : "删掉这条版本记录？"
    }

    var body: some View {
        if !orphans.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                LumoSectionTitle(title: "已清理 / 已删除插件的版本 (\(orphans.count))")
                VStack(spacing: 10) {
                    ForEach(orphans) { e in row(e) }
                }
                if !msg.isEmpty {
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("这些 .json 已经不在 plugins 里了（清理空草稿或删除时删的），但当时的文件内容还在版本记录里。点「恢复文件」会把它按原文件名写回去，之后它照常出现在上面的列表里。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .alert(alertTitle, isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } })) {
                if let e = pending {
                    if pendingMode == 0 {
                        Button("恢复", role: .destructive) {
                            pending = nil
                            msg = store.rollback(to: e)
                        }
                    } else {
                        Button("删掉记录", role: .destructive) {
                            pending = nil
                            msg = store.discardRevision(e)
                        }
                    }
                    Button("取消", role: .cancel) { pending = nil }
                }
            } message: {
                if let e = pending {
                    Text(pendingMode == 0
                         ? "会把 \(e.target) 按 \(e.label)（\(PluginStore.stampFormatter.string(from: e.savedAt)) 的快照）写回 plugins/。"
                         : "只删这条历史记录，不会动任何插件文件。")
                }
            }
        }
    }

    private func row(_ e: RevisionEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(e.target)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                Text(PluginStore.stampFormatter.string(from: e.savedAt))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            Text("\(e.label) · \(e.reason) · \(e.fileCount) 个文件 / \(e.byteCount) 字节")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            if !e.note.isEmpty {
                Text(e.note)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button("恢复文件") {
                    pendingMode = 0
                    pending = e
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(LumoTheme.blue)
                .buttonStyle(.plain)

                Button("删掉这条记录") {
                    pendingMode = 1
                    pending = e
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 14, tint: LumoTheme.indigo, elevated: false)
    }
}
