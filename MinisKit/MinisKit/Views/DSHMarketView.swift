import SwiftUI

/// DeepSeek Harness 插件市场：搜索、查看、复制安装命令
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
            if !market.plugins.isEmpty {
                Section {
                    Text("DSH 插件是 Node 模块，宿主半侧在 Lumo 的 NodeMobile 里跑（同一个常驻 Node 进程）。只有用 ctx.tools.register 注册工具的插件才能在对话里用；需要 webServer、commands 或子进程的插件会在「DSH 宿主」页写明原因。也可以在电脑上的 dsh 里装。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let e = market.error {
                Section {
                    Text(e).font(.footnote).foregroundStyle(.orange)
                    Button("重试") { Task { await market.refresh() } }
                }
            }

            Section {
                ForEach(filtered.prefix(400)) { p in
                    Button {
                        selected = p
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(p.name)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if p.onNpm {
                                    Text("npm")
                                        .font(.system(size: 9))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.15),
                                                    in: Capsule())
                                }
                                Spacer(minLength: 0)
                            }
                            if !p.desc.isEmpty {
                                Text(p.desc)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                HStack {
                    Text("\(filtered.count) 个插件")
                    Spacer()
                    if market.loading { ProgressView().scaleEffect(0.7) }
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $query, prompt: "搜插件名、说明")
        .navigationTitle("DSH 市场")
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
            }
        }
        .task { await market.loadIfNeeded() }
    }
}

// MARK: - 详情

struct DSHPluginDetail: View {
    let plugin: DSHPlugin
    @Environment(\.dismiss) private var dismiss
    @State private var installMsg = ""
    @State private var installing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        Task { @MainActor in
                            installing = true
                            installMsg = "下载中…"
                            installMsg = await PluginInstaller.install(plugin.name)
                            installing = false
                            // 宿主在跑的话立刻重扫一遍，新插件的状态/工具马上能看到
                            await DSHBridge.shared.refreshIfRunning()
                        }
                    } label: {
                        HStack {
                            Label(installing ? "安装中…" : "安装到 Lumo",
                                  systemImage: "arrow.down.circle.fill")
                            if installing { ProgressView().scaleEffect(0.7) }
                        }
                    }
                    .disabled(installing)

                    if !installMsg.isEmpty {
                        Text(installMsg)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("装进 Lumo")
                } footer: {
                    Text("装好去「设置 → 插件 → DSH 宿主」点启动/刷新。工具会以 dsh_ 前缀出现在对话里；跑不了的插件会在那一页写明原因（缺 webServer、缺 npm 依赖、只带网页界面等）。")
                }

                Section {
                    Text(plugin.name)
                        .font(.system(.body, design: .monospaced))
                    if !plugin.desc.isEmpty {
                        Text(plugin.desc).font(.footnote)
                    }
                } header: {
                    Text("说明")
                }

                Section("信息") {
                    row("分类", DSHMarket.categoryLabel(plugin.category))
                    row("版本", plugin.version.isEmpty ? "—" : plugin.version)
                    row("npm", plugin.onNpm ? "有" : "仅 GitHub")
                }

                Section {
                    Text(plugin.installCommand)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = plugin.installCommand
                    } label: {
                        Label("复制安装命令", systemImage: "doc.on.doc")
                    }
                } header: {
                    Text("在你电脑的 dsh 里装")
                } footer: {
                    Text("真实命令是按 profile 装：dsh plugin --profile web add <包名>。Lumo 没有 dsh 本体，装进 Lumo 走的是「Lumo 的 Node 宿主」（Documents/dsh/plugins），能跑的范围见「DSH 宿主」页。")
                }

                Section {
                    if let u = URL(string: plugin.repo.isEmpty ? plugin.homepage : plugin.repo),
                       !plugin.repo.isEmpty || !plugin.homepage.isEmpty {
                        Link(destination: u) {
                            Label("打开仓库", systemImage: "link")
                        }
                    }
                    if let h = URL(string: plugin.homepage), !plugin.homepage.isEmpty {
                        Link(destination: h) {
                            Label("插件主页", systemImage: "safari")
                        }
                    }
                }
            }
            .navigationTitle(plugin.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
            Spacer()
            Text(v).foregroundStyle(.secondary)
        }
    }
}
