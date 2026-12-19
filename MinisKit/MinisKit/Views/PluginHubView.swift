import SwiftUI

/// 插件总入口：市场 / Node 宿主 / DSH 宿主状态 / 本地插件
@MainActor
struct PluginHubView: View {
    @EnvironmentObject private var st: AppState
    @ObservedObject private var dsh = DSHBridge.shared
    @ObservedObject private var node = NodeRunner.shared

    @State private var installed: [String] = []
    @State private var disabled: Set<String> = []

    var body: some View {
        List {
            Section {
                NavigationLink {
                    DSHMarketView()
                } label: {
                    label("shippingbox.fill", .orange, "DSH 插件市场",
                          "8,000+ 个插件，可搜索安装")
                }

                NavigationLink {
                    DSHStatusView()
                } label: {
                    label("puzzlepiece.extension.fill", .blue, "DSH 宿主",
                          dshSummary)
                }

                NavigationLink {
                    NodeView()
                } label: {
                    label("Node 运行时", .teal,
                          "main.js / Node 宿主",
                          node.running ? "运行中" : "空闲")
                }

                NavigationLink {
                    PluginPageScreen()
                } label: {
                    label("插件页面", .purple,
                          "WebView 渲染插件界面")
                }
            } header: {
                Text("DSH 插件")
            } footer: {
                Text("同一个常驻 Node 进程同时跑 main.js 和 DSH 插件宿主。点「DSH 宿主」启动或刷新，就会看到每个插件真实载入了什么、跑不了的原因是什么；能用的工具以 dsh_ 前缀出现在对话里。")
            }

            Section {
                NavigationLink {
                    PluginsView()
                } label: {
                    label("puzzlepiece.extension.fill", .indigo,
                          "本地插件", "\(PluginStore.shared.plugins.count) 个")
                }
                if !PluginStore.shared.failures.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("有 \(PluginStore.shared.failures.count) 个插件加载失败", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.red)
                        ForEach(PluginStore.shared.failures, id: \.self) { f in
                            Text(f).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Lumo 插件")
            }

            Section {
                if installed.isEmpty {
                    Text("还没装 DSH 插件。去「DSH 插件市场」里找，点安装。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(installed, id: \.self) { name in
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(name, isOn: Binding(
                            get: { !disabled.contains(name) },
                            set: { on in
                                if on { disabled.remove(name) } else { disabled.insert(name) }
                                saveDisabled()
                                Task { await DSHBridge.shared.refreshIfRunning() }
                            }
                        ))
                        if let st = status(for: name) {
                            Text(statusLine(st))
                                .font(.system(size: 11))
                                .foregroundStyle(st.isProblem ? .orange : .secondary)
                            if !st.tools.isEmpty {
                                Text("工具：" + st.tools.map { "dsh_" + $0 }.joined(separator: "、"))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("已装 DSH 插件 (\(installed.count))")
            } footer: {
                Text("开关写在 Documents/dsh/disabled.json；宿主在跑的话切换后会自动重新载入插件。")
            }
        }
        .onAppear { refresh() }
        .task { await DSHBridge.shared.fetchStatus() }
        .navigationTitle("插件")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var dshSummary: String {
        if !node.running { return "未启动" }
        switch dsh.state {
        case "running": return "运行中 · \(dsh.tools.count) 个工具"
        case "starting": return "载入中…"
        case "failed": return "失败，看原因"
        default: return "未载入插件"
        }
    }

    private func status(for dirName: String) -> DSHPluginStatus? {
        dsh.plugins.first { $0.name == dirName || $0.packageName == dirName }
    }

    private func statusLine(_ st: DSHPluginStatus) -> String {
        if st.reason.isEmpty { return st.stateLabel }
        return "\(st.stateLabel)：\(st.reason)"
    }

    private var pluginsDir: URL {
        NodeHost.shared.pluginsDir
    }

    private var disabledFile: URL {
        NodeHost.shared.dshRoot.appendingPathComponent("disabled.json")
    }

    private func refresh() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: pluginsDir.path)) ?? []
        installed = names.filter { !$0.hasPrefix(".") }.sorted()
        if let d = try? Data(contentsOf: disabledFile),
           let arr = try? JSONSerialization.jsonObject(with: d) as? [String] {
            disabled = Set(arr)
        }
    }

    private func saveDisabled() {
        if let d = try? JSONSerialization.data(withJSONObject: Array(disabled)) {
            try? d.write(to: disabledFile, options: .atomic)
        }
    }

    private func label(_ icon: String, _ color: Color,
                       _ title: String, _ sub: String? = nil) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(color, in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let sub {
                    Text(sub).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
