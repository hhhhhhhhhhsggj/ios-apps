import SwiftUI

/// Lumo 本地插件（Documents/plugins 里的 .json 插件）：这些插件只提供对话工具，没有网页界面。
@MainActor
struct PluginsView: View {
    @ObservedObject private var store = PluginStore.shared
    @State private var showGuide = false
    @State private var detail: Plugin?
    @State private var confirmDelete: Plugin?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summaryCard
                if let n = store.lastNote {
                    noteCard(n)
                }
                listSection
                PluginDraftSection()
                PluginOrphanRevisionsSection()
                PluginIsolationSection()
                if let e = store.lastError {
                    errorCard(e)
                }
                importCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .background(LumoAuraBackground(intensity: 0.85))
        .navigationTitle("本地插件")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showGuide) {
            NavigationStack { PluginGuideView() }
        }
        .sheet(item: $detail) { p in
            NavigationStack { PluginDetailView(plugin: p) }
        }
        .alert("删除这个插件？",
               isPresented: Binding(
                get: { confirmDelete != nil },
                set: { if !$0 { confirmDelete = nil } })) {
            Button("删除", role: .destructive) {
                if let p = confirmDelete { store.delete(p) }
                confirmDelete = nil
            }
            Button("取消", role: .cancel) { confirmDelete = nil }
        } message: {
            Text("会删掉插件文件，它的工具立即从模型可用列表里移除。")
        }
    }

    // MARK: 顶部

    private var summaryCard: some View {
        HStack(spacing: 10) {
            LumoIconTile(symbol: "shippingbox.and.arrow.backward.fill",
                         gradient: [LumoTheme.indigo, LumoTheme.violet], size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("Lumo 本地插件")
                    .font(.headline)
                Text(summaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .lumoCard(radius: 18)
        .lumoAppear()
    }

    private var summaryLine: String {
        var parts = ["已装 \(store.plugins.count) 个", "启用 \(store.plugins.filter(\.enabled).count) 个"]
        if !store.drafts.isEmpty { parts.append("草稿/坏文件 \(store.drafts.count) 个待你决定") }
        if !store.quarantined.isEmpty { parts.append("暂停 \(store.quarantined.count) 个工具") }
        return parts.joined(separator: " · ")
    }

    /// 最近一次回滚 / 清理 / 隔离动作的结果（写实，不假装成功）
    private func noteCard(_ n: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(LumoTheme.blue)
            Text(n)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .lumoCard(radius: 14, tint: LumoTheme.blue, elevated: false)
    }

    // MARK: 列表

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "已安装 (\(store.plugins.count))")
            if store.plugins.isEmpty {
                Text("还没有本地插件。点下面「从文件导入 .json」加一个。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lumoCard(radius: 16, tint: LumoTheme.violet, elevated: false)
            } else {
                VStack(spacing: 10) {
                    ForEach(store.plugins) { p in row(p) }
                }
            }
            Text("开关决定是否把该插件的工具交给模型；关掉后模型看不到这些工具。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private func row(_ p: Plugin) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                LumoIconTile(symbol: "puzzlepiece.extension.fill",
                             gradient: p.enabled ? [LumoTheme.violet, LumoTheme.indigo] : [Color.gray, Color.gray.opacity(0.7)],
                             size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(p.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text("v" + p.version)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    if !p.summary.isEmpty {
                        Text(p.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                Toggle("", isOn: Binding(
                    get: { p.enabled },
                    set: { _ in store.toggle(p) }))
                    .labelsHidden()
            }

            HStack(spacing: 6) {
                LumoPill(text: p.tools.isEmpty ? "没有工具" : "\(p.tools.count) 个工具",
                         icon: "wrench.and.screwdriver",
                         tint: p.tools.isEmpty ? Color.secondary : LumoTheme.blue)
                LumoPill(text: p.enabled ? "已启用" : "已关闭",
                         icon: p.enabled ? "checkmark.circle" : "pause.circle",
                         tint: p.enabled ? LumoTheme.violet : Color.secondary)
                healthPill(p)
                Spacer(minLength: 0)
            }

            if !p.tools.isEmpty {
                Text(p.tools.map(\.name).joined(separator: " · "))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
            if p.enabled && !p.lumoUI.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(p.lumoUI.prefix(3))) { item in
                        LumoPill(text: item.title,
                                 icon: item.kind == .promptPreset ? "text.bubble" : item.kind == .shortcutAction ? "bolt" : "info.circle",
                                 tint: LumoTheme.violet)
                    }
                }
                Text("插件可声明 Lumo 原生快捷项/配置卡片；不能注入任意 SwiftUI、网页视图或请求参数。")
                    .font(.caption2).foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button {
                    detail = p
                } label: {
                    Label("详情", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(LumoTheme.blue)
                }
                .buttonStyle(.plain)
                Button(role: .destructive) {
                    confirmDelete = p
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
        }
        .padding(13)
        .lumoCard(radius: 16, tint: p.enabled ? LumoTheme.violet : LumoTheme.indigo)
    }

    /// 这个插件有工具在本次运行里失败 / 被暂停时标出来（只是标出来，文件没动）
    @ViewBuilder
    private func healthPill(_ p: Plugin) -> some View {
        if let h = store.health(of: p).first(where: { $0.failures > 0 }) {
            LumoPill(text: h.quarantined ? "工具已暂停" : "失败 \(h.failures) 次",
                     icon: h.quarantined ? "pause.circle.fill" : "exclamationmark.triangle",
                     tint: Color.orange)
        }
    }

    // MARK: 导入

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "添加")
            VStack(spacing: 0) {
                Button {
                    pickJSON()
                } label: {
                    entryRow("square.and.arrow.down", "从文件导入 .json", "导入后先看一遍再启用")
                }
                .buttonStyle(LumoPressStyle())
                Divider().opacity(0.5).padding(.leading, 46)
                Button {
                    showGuide = true
                } label: {
                    entryRow("book", "插件编写指南", "工具定义与脚本写法")
                }
                .buttonStyle(LumoPressStyle())
            }
            .lumoCard(radius: 16, tint: LumoTheme.blue, elevated: false)
            Text("只导入你自己写的或可信来源的插件——插件里的脚本可以发起网络请求。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private func errorCard(_ e: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(e)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 14, tint: Color.orange, elevated: false)
    }

    private func entryRow(_ icon: String, _ title: String, _ sub: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(LumoTheme.blue)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Text(sub)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private func pickJSON() {
        FilePick.pick([.json, .text, .data]) { url in
            guard let url = url else { return }
            Task { @MainActor in
                switch store.importFile(url) {
                case .success(let p):
                    store.lastError = nil
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    detail = p
                case .failure(let e):
                    store.lastError = "导入失败：\(e.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - 插件详情

@MainActor
struct PluginDetailView: View {
    let plugin: Plugin
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerCard
                infoCard
                toolsSection
                PluginCapabilitySection(plugin: plugin)
                PluginRevisionSection(plugin: plugin)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .background(LumoAuraBackground(intensity: 0.85))
        .navigationTitle(plugin.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }

    private var headerCard: some View {
        HStack(alignment: .top, spacing: 10) {
            LumoIconTile(symbol: "puzzlepiece.extension.fill",
                         gradient: [LumoTheme.violet, LumoTheme.indigo], size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(plugin.name)
                    .font(.headline)
                if !plugin.summary.isEmpty {
                    Text(plugin.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    LumoPill(text: "v" + plugin.version, icon: nil, tint: LumoTheme.blue)
                    LumoPill(text: plugin.enabled ? "已启用" : "已关闭",
                             icon: plugin.enabled ? "checkmark.circle" : "pause.circle",
                             tint: plugin.enabled ? LumoTheme.violet : Color.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .lumoCard(radius: 18)
        .lumoAppear()
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "信息")
            VStack(alignment: .leading, spacing: 8) {
                row("名称", plugin.name)
                row("版本", plugin.version)
                if !plugin.author.isEmpty { row("作者", plugin.author) }
                row("文件", plugin.fileName.isEmpty ? "—" : plugin.fileName)
                row("说明", plugin.summary.isEmpty ? "—" : plugin.summary)
            }
            .padding(14)
            .lumoCard(radius: 16, tint: LumoTheme.blue, elevated: false)
        }
    }

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "工具 (\(plugin.tools.count))")
            if plugin.tools.isEmpty {
                Text("这个插件没有注册工具。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lumoCard(radius: 16, tint: LumoTheme.violet, elevated: false)
            } else {
                VStack(spacing: 10) {
                    ForEach(plugin.tools) { t in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(t.name)
                                .font(.system(.subheadline, design: .monospaced))
                            if !t.description.isEmpty {
                                Text(t.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !t.params.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(t.params.keys.sorted(), id: \.self) { k in
                                        LumoPill(text: k, icon: nil, tint: LumoTheme.indigo)
                                    }
                                }
                            }
                            DisclosureGroup("查看脚本") {
                                Text(t.script)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(.top, 4)
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lumoCard(radius: 16, tint: LumoTheme.violet)
                    }
                }
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(v)
                .font(.footnote)
                .multilineTextAlignment(.trailing)
        }
    }
}
