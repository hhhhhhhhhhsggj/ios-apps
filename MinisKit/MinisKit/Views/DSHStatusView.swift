import SwiftUI

/// DSH 宿主：一个常驻 Node 进程里跑 main.js 与 DSH 插件宿主。
/// 这里显示真实的载入状态、注册到的工具、每个插件的失败原因，并提供启动/刷新入口。
@MainActor
struct DSHStatusView: View {
    @ObservedObject private var dsh = DSHBridge.shared
    @ObservedObject private var node = NodeHost.shared
    @State private var showLog = false

    var body: some View {
        List {
            Section {
                HStack {
                    Text("Node 宿主")
                    Spacer()
                    Text(nodeStatusText)
                        .foregroundStyle(node.running ? .green : .secondary)
                }
                if !node.nodeVersion.isEmpty {
                    row("Node 版本", node.nodeVersion)
                }
                HStack {
                    Text("DSH 插件宿主")
                    Spacer()
                    Text(dshStatusText)
                        .foregroundStyle(dsh.running ? .green : .secondary)
                }
                HStack {
                    Text("已注册工具")
                    Spacer()
                    Text(dsh.tools.isEmpty ? "0 个" : "\(dsh.tools.count) 个")
                        .foregroundStyle(.secondary)
                }
                if let e = dsh.lastError ?? node.launchError {
                    Text(e)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
                ForEach(dsh.warnings, id: \.self) { w in
                    Text(w)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("状态")
            } footer: {
                Text("同一个常驻 Node 进程同时跑 Documents/node/main.js 和 DSH 插件宿主；整个 App 只启动一次 Node，两个入口谁先点都一样。")
            }

            Section {
                Button {
                    dsh.start()
                } label: {
                    HStack {
                        Label(dsh.busy ? "正在载入…" : "启动 / 重载 DSH 宿主",
                              systemImage: "play.circle.fill")
                        if dsh.busy { Spacer(); ProgressView().scaleEffect(0.7) }
                    }
                }
                .disabled(dsh.busy || dsh.state == "starting")

                Button {
                    Task { await dsh.refresh() }
                } label: {
                    Label("重新扫描插件并刷新工具", systemImage: "arrow.clockwise")
                }
                .disabled(dsh.busy || !node.running)

                Button {
                    Task { await dsh.fetchStatus() }
                } label: {
                    Label("刷新状态", systemImage: "info.circle")
                }
                .disabled(!node.running)
            } header: {
                Text("操作")
            } footer: {
                Text("刷新会在同一进程里重新 import 插件（带时间戳查询串），不会二次 node_start。插件里相对 import 的其它模块仍走旧的模块缓存。")
            }

            Section {
                if dsh.tools.isEmpty {
                    Text("还没有工具。工具来自插件在宿主半侧用 ctx.tools.register 注册的定义；只带网页界面的插件不会有工具。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(dsh.tools) { t in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("dsh_" + t.name)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                        if !t.description.isEmpty {
                            Text(t.description)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                        if !t.plugin.isEmpty {
                            Text("来自 \(t.plugin)")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("对话里可用的工具")
            }

            Section {
                if dsh.plugins.isEmpty {
                    Text("Documents/dsh/plugins 里还没有插件。去「DSH 插件市场」装一个，或把 npm 包解压进去。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(dsh.plugins) { p in
                    pluginRow(p)
                }
            } header: {
                Text("插件 (\(dsh.plugins.count))")
            }

            Section {
                DisclosureGroup("日志（最近 \(dsh.log.count) 条桥接日志）", isExpanded: $showLog) {
                    Text(nodeLogTail)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                }
            } header: {
                Text("诊断")
            }
        }
        .navigationTitle("DSH 宿主")
        .navigationBarTitleDisplayMode(.inline)
        .task { await dsh.fetchStatus() }
    }

    // MARK: 行

    private func pluginRow(_ p: DSHPluginStatus) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(p.displayName)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                if !p.version.isEmpty {
                    Text(p.version)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(p.stateLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(stateColor(p).opacity(0.16), in: Capsule())
                    .foregroundStyle(stateColor(p))
            }

            if !p.reason.isEmpty {
                Text(p.reason)
                    .font(.system(size: 11))
                    .foregroundStyle(p.isProblem ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !p.tools.isEmpty {
                Text("工具：" + p.tools.map { "dsh_" + $0 }.joined(separator: "、"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if p.hasClient && p.state != "disabled" {
                NavigationLink {
                    PluginPageScreen(installed: p)
                } label: {
                    Label("打开插件网页端", systemImage: "safari")
                }
                Text("在 WKWebView 里真实载入这个插件的浏览器半侧（只提供 slots / sidebarRight / sidebarRightTabs 三个客户端服务）。只运行你信任的插件；缺服务或需要 DSH 会话数据的界面会写明原因。")
                    .font(.caption2).foregroundStyle(.secondary)
            }

            ForEach(p.notes, id: \.self) { n in
                Text("· " + n)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            if let u = URL(string: p.homepage), !p.homepage.isEmpty {
                Link("打开插件主页", destination: u)
                    .font(.system(size: 11))
            }
        }
        .padding(.vertical, 3)
    }

    private func stateColor(_ p: DSHPluginStatus) -> Color {
        switch p.state {
        case "loaded": return .green
        case "needs": return .orange
        case "failed": return .red
        case "disabled": return .gray
        default: return .secondary
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
            Spacer()
            Text(v).foregroundStyle(.secondary)
        }
    }

    private var nodeStatusText: String {
        if node.running { return "运行中" }
        if node.launching { return "启动中…" }
        return "未启动"
    }

    private var dshStatusText: String {
        switch dsh.state {
        case "running": return "运行中"
        case "starting": return "载入中…"
        case "failed": return "失败"
        default: return "未启动"
        }
    }

    private var nodeLogTail: String {
        let text = node.logText()
        if text.count <= 4000 { return text }
        return String(text.suffix(4000))
    }
}
