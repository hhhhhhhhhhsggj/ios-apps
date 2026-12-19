import SwiftUI

/// DSH 插件市场：搜索、看说明、装到 Lumo 里，或复制到电脑上 dsh 的安装命令。
@MainActor
struct DSHMarketView: View {
    @ObservedObject private var market = DSHMarket.shared

    @State private var query = ""
    @State private var category = ""
    @State private var selected: DSHPlugin?

    private var categories: [String] {
        let s = Set(market.plugins.map(\.category)).filter { !$0.isEmpty }
        return s.sorted()
    }

    private var filtered: [DSHPlugin] {
        var list = market.plugins
        if !category.isEmpty {
            list = list.filter { $0.category == category }
        }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.name.lowercased().contains(q)
                || $0.title.lowercased().contains(q)
                || $0.desc.lowercased().contains(q)
            }
        }
        return list
    }

    var body: some View {
        List {
            Section {
                noteCard
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if let e = market.error {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(e)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button("重试") { Task { await market.refresh() } }
                            .font(.footnote.weight(.semibold))
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lumoCard(radius: 14, tint: Color.orange, elevated: false)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            Section {
                ForEach(filtered.prefix(400)) { p in
                    Button {
                        selected = p
                    } label: {
                        row(p)
                    }
                    .buttonStyle(LumoPressStyle())
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } header: {
                HStack {
                    Text("\(filtered.count) 个插件" + (category.isEmpty ? "" : " · " + DSHMarket.categoryLabel(category)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if market.loading { ProgressView().scaleEffect(0.7) }
                }
                .textCase(nil)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LumoAuraBackground(intensity: 0.85))
        .searchable(text: $query, prompt: "搜插件名、说明")
        .navigationTitle("插件市场")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        category = ""
                    } label: {
                        Label("全部分类", systemImage: category.isEmpty ? "checkmark" : "square.grid.2x2")
                    }
                    Divider()
                    ForEach(categories, id: \.self) { c in
                        Button {
                            category = c
                        } label: {
                            if category == c {
                                Label(DSHMarket.categoryLabel(c), systemImage: "checkmark")
                            } else {
                                Text(DSHMarket.categoryLabel(c))
                            }
                        }
                    }
                    Divider()
                    Button {
                        Task { await market.refresh() }
                    } label: {
                        Label("刷新索引", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
            }
        }
        .sheet(item: $selected) { p in
            DSHPluginDetail(plugin: p)
        }
        .overlay {
            if market.plugins.isEmpty && market.loading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在拉取插件索引…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(18)
                .lumoCard(radius: 16)
            }
        }
        .task { await market.loadIfNeeded() }
    }

    private var noteCard: some View {
        HStack(alignment: .top, spacing: 10) {
            LumoIconTile(symbol: "shippingbox.fill", gradient: [LumoTheme.violet, LumoTheme.indigo], size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text("装进 Lumo 的 Node 宿主")
                    .font(.subheadline.weight(.semibold))
                Text("能注册工具的插件会以 dsh_ 前缀出现在对话里；只带网页界面的插件（如 dsh-cyberegg）装好后可直接在「插件页」打开。缺宿主服务的会在「DSH 宿主」写明缺什么。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(13)
        .lumoCard(radius: 16, tint: LumoTheme.violet)
    }

    private func row(_ p: DSHPlugin) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                LumoIconTile(symbol: p.onNpm ? "shippingbox.fill" : "link",
                             gradient: [LumoTheme.blue, LumoTheme.violet], size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.title.isEmpty ? p.name : p.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(p.name)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if !p.version.isEmpty {
                    Text(p.version)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            if !p.desc.isEmpty {
                Text(p.desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            HStack(spacing: 6) {
                if !p.category.isEmpty {
                    LumoPill(text: DSHMarket.categoryLabel(p.category), icon: nil, tint: LumoTheme.indigo)
                }
                LumoPill(text: p.onNpm ? "npm" : "GitHub", icon: nil,
                         tint: p.onNpm ? LumoTheme.blue : Color.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 16, tint: p.onNpm ? LumoTheme.blue : LumoTheme.indigo)
    }
}

// MARK: - 详情

@MainActor
struct DSHPluginDetail: View {
    let plugin: DSHPlugin
    @Environment(\.dismiss) private var dismiss
    @State private var installMsg = ""
    @State private var installing = false
    @State private var installedWeb: DSHWebPlugin?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerCard
                    installCard
                    aboutCard
                    linksCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
            .background(LumoAuraBackground(intensity: 0.85))
            .navigationTitle(plugin.title.isEmpty ? plugin.name : plugin.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { refreshInstalled() }
        }
    }

    private var headerCard: some View {
        HStack(alignment: .top, spacing: 10) {
            LumoIconTile(symbol: "shippingbox.fill", gradient: [LumoTheme.blue, LumoTheme.violet], size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(plugin.title.isEmpty ? plugin.name : plugin.title)
                    .font(.headline)
                Text(plugin.name)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                HStack(spacing: 6) {
                    if !plugin.category.isEmpty {
                        LumoPill(text: DSHMarket.categoryLabel(plugin.category), icon: nil, tint: LumoTheme.indigo)
                    }
                    LumoPill(text: plugin.onNpm ? "npm" : "仅 GitHub", icon: nil,
                             tint: plugin.onNpm ? LumoTheme.blue : Color.secondary)
                    if !plugin.version.isEmpty {
                        LumoPill(text: plugin.version, icon: nil, tint: LumoTheme.violet)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .lumoCard(radius: 18)
        .lumoAppear()
    }

    private var installCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "装进 Lumo")
            VStack(alignment: .leading, spacing: 9) {
                Button {
                    Task { @MainActor in
                        installing = true
                        installMsg = "下载中…"
                        installMsg = await PluginInstaller.install(plugin.name)
                        installing = false
                        // 宿主在跑的话立刻重扫一遍，新插件的状态/工具马上能看到
                        await DSHBridge.shared.refreshIfRunning()
                        refreshInstalled()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Label(installing ? "安装中…" : "安装到 Lumo", systemImage: "arrow.down.circle.fill")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .foregroundStyle(.white)
                            .background(LumoTheme.solidGradient, in: Capsule())
                        if installing { ProgressView().scaleEffect(0.7) }
                    }
                }
                .buttonStyle(LumoPressStyle())
                .disabled(installing)

                if !installMsg.isEmpty {
                    Text(installMsg)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let w = installedWeb {
                    Button {
                        dismiss()
                        DSHWebBridge.shared.requestOpen(pluginID: w.id, viewID: nil)
                    } label: {
                        Label(w.entryExists ? "打开网页端" : "已装，但网页入口文件缺失",
                              systemImage: w.entryExists ? "safari" : "exclamationmark.triangle")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .foregroundStyle(w.entryExists ? LumoTheme.blue : Color.orange)
                            .background((w.entryExists ? LumoTheme.blue : Color.orange).opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(LumoPressStyle())
                    .disabled(!w.entryExists)
                }

                Text("装好后工具以 dsh_ 前缀出现在对话里；只带网页界面的插件在「插件页」直接打开。跑不了的插件会在「DSH 宿主」写明原因（缺 webServer、缺 npm 依赖等）。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .lumoCard(radius: 16, tint: LumoTheme.blue, elevated: false)
        }
    }

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "说明")
            VStack(alignment: .leading, spacing: 8) {
                if plugin.desc.isEmpty {
                    Text("市场索引里没有这个插件的说明。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text(plugin.desc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider().opacity(0.5)
                Text(plugin.installCommand)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    UIPasteboard.general.string = plugin.installCommand
                } label: {
                    Label("复制电脑端 dsh 的安装命令", systemImage: "doc.on.doc")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(LumoTheme.blue)
                }
                .buttonStyle(.plain)
                Text("Lumo 没有 dsh 本体：装进 Lumo 走的是自己的 Node 宿主（Documents/dsh/plugins），能跑的范围见「DSH 宿主」页。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .lumoCard(radius: 16, tint: LumoTheme.violet, elevated: false)
        }
    }

    private var linksCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "链接")
            VStack(alignment: .leading, spacing: 10) {
                if !plugin.repo.isEmpty, let u = URL(string: plugin.repo) {
                    Link(destination: u) {
                        Label("打开仓库", systemImage: "link")
                            .font(.footnote)
                    }
                }
                if let h = URL(string: plugin.homepage), !plugin.homepage.isEmpty {
                    Link(destination: h) {
                        Label("插件主页", systemImage: "safari")
                            .font(.footnote)
                    }
                }
                if plugin.repo.isEmpty && plugin.homepage.isEmpty {
                    Text("索引里没有这个插件的链接。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 16, tint: LumoTheme.indigo, elevated: false)
        }
    }

    private func refreshInstalled() {
        installedWeb = DSHWebRegistry.lookup(plugin.name)
    }
}
