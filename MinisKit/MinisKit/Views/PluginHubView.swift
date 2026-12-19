import SwiftUI

/// 插件总入口：市场 / 页面 / Node 宿主 / 本地插件 全在一页
@MainActor
struct PluginHubView: View {
    @EnvironmentObject private var st: AppState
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
                    NodeView()
                } label: {
                    label("Node 运行时", .teal,
                          "跑插件宿主 / 自定义脚本",
                          NodeRunner.shared.running ? "运行中" : "空闲")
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
                Text("装插件 → 市场里点「安装到 Lumo」→ 回这里启动 Node 宿主 → 工具会出现在对话里（dsh_ 前缀）")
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
                    Toggle(name, isOn: Binding(
                        get: { !disabled.contains(name) },
                        set: { on in
                            if on { disabled.remove(name) } else { disabled.insert(name) }
                            saveDisabled()
                        }
                    ))
                }
            } header: {
                Text("已装 DSH 插件 (\(installed.count))")
            } footer: {
                Text("关闭后重启 Node 宿主即不再加载该插件。")
            }
        }
        .onAppear { refresh() }
        .navigationTitle("插件")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var pluginsDir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dsh/plugins", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private var disabledFile: URL {
        dshRoot.appendingPathComponent("disabled.json")
    }

    private var dshRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dsh", isDirectory: true)
    }

    private func refresh() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: pluginsDir.path)) ?? []
        installed = names.sorted()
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
