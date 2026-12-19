import SwiftUI

/// DSH 宿主：一个常驻 Node 进程里同时跑 main.js 与 DSH 插件宿主。
/// 这一页只讲「宿主 / 工具」这一侧的真实结果；每个插件的网页端在「插件页」里单独列，两者分开看。
@MainActor
struct DSHStatusView: View {
    @ObservedObject private var dsh = DSHBridge.shared
    @ObservedObject private var node = NodeHost.shared
    @ObservedObject private var web = DSHWebBridge.shared

    @State private var showLog = false
    @State private var expanded: Set<String> = []
    @State private var webPlugins: [DSHWebPlugin] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                statusCard
                actionCard
                toolsCard
                pluginsCard
                logCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .background(LumoAuraBackground(intensity: 0.85))
        .navigationTitle("DSH 宿主")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await dsh.fetchStatus()
            webPlugins = DSHWebRegistry.installed()
        }
    }

    // MARK: 状态

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LumoIconTile(symbol: "puzzlepiece.extension.fill", size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("宿主状态")
                        .font(.headline)
                    Text(node.running ? "Node 运行中" + (node.nodeVersion.isEmpty ? "" : " · " + node.nodeVersion) : nodeStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                LumoPill(text: dshStatusText, icon: dsh.running ? "checkmark.circle" : "circle.dashed",
                         tint: dsh.running ? LumoTheme.blue : (dsh.state == "failed" ? Color.red : Color.secondary))
            }

            VStack(alignment: .leading, spacing: 6) {
                statusRow("Node 宿主", nodeStatusText, good: node.running)
                statusRow("DSH 插件宿主", dshStatusText, good: dsh.running)
                statusRow("已注册工具", dsh.tools.isEmpty ? "0 个" : "\(dsh.tools.count) 个", good: !dsh.tools.isEmpty)
                statusRow("可打开的网页端插件", "\(webPlugins.count) 个", good: !webPlugins.isEmpty)
            }

            if let e = dsh.lastError ?? node.launchError, !e.isEmpty {
                Text(e)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(dsh.warnings, id: \.self) { w in
                Text("· " + w)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("网页端和工具是两件事：只带网页界面的插件不会有 dsh_ 工具，但它的网页照样能在「插件页」打开。整个 App 只启动一次 Node，两个入口共用同一个进程。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .lumoCard(radius: 18)
        .lumoAppear()
    }

    private func statusRow(_ k: String, _ v: String, good: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(good ? LumoTheme.blue : Color.secondary.opacity(0.45))
                .frame(width: 6, height: 6)
            Text(k)
                .font(.footnote)
            Spacer(minLength: 0)
            Text(v)
                .font(.footnote)
                .foregroundStyle(good ? Color.primary : Color.secondary)
                .lineLimit(1)
        }
    }

    // MARK: 操作

    private var actionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "操作")
            VStack(spacing: 0) {
                actionButton(dsh.busy ? "正在载入…" : "启动 / 重载宿主", "play.circle.fill",
                             disabled: dsh.busy || dsh.state == "starting") {
                    dsh.start()
                }
                Divider().opacity(0.5).padding(.leading, 12)
                actionButton("重新扫描插件并刷新工具", "arrow.clockwise",
                             disabled: dsh.busy || !node.running) {
                    Task { await dsh.refresh() }
                }
                Divider().opacity(0.5).padding(.leading, 12)
                actionButton("刷新状态", "info.circle", disabled: !node.running) {
                    Task {
                        await dsh.fetchStatus()
                        webPlugins = DSHWebRegistry.installed()
                    }
                }
            }
            .lumoCard(radius: 16, tint: LumoTheme.blue, elevated: false)
            Text("刷新会在同一进程里重新 import 插件（带时间戳查询串），不会二次 node_start。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private func actionButton(_ title: String, _ icon: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundStyle(disabled ? Color.secondary : LumoTheme.blue)
                    .frame(width: 24)
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(disabled ? Color.secondary : Color.primary)
                Spacer(minLength: 0)
                if dsh.busy && icon == "play.circle.fill" {
                    ProgressView().scaleEffect(0.7)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(LumoPressStyle())
        .disabled(disabled)
    }

    // MARK: 工具

    private var toolsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "对话里可用的工具 (\(dsh.tools.count))")
            if dsh.tools.isEmpty {
                Text("还没有工具。工具来自插件宿主半侧用 ctx.tools.register 注册的定义；只带网页界面的插件（例如 dsh-cyberegg）不会有工具，这是正常的。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lumoCard(radius: 16, tint: LumoTheme.violet, elevated: false)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(dsh.tools) { t in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("dsh_" + t.name)
                                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            if !t.description.isEmpty {
                                Text(t.description)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                            if !t.plugin.isEmpty {
                                Text("来自 " + t.plugin)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
                .lumoCard(radius: 16, tint: LumoTheme.violet, elevated: false)
            }
        }
    }

    // MARK: 插件

    private var pluginsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "宿主扫描到的插件 (\(dsh.plugins.count))")
            if dsh.plugins.isEmpty {
                Text("宿主还没扫描到插件。Documents/dsh/plugins 里没有包，或者宿主还没启动（启动一次后这里才会有宿主半侧的状态）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lumoCard(radius: 16, tint: LumoTheme.indigo, elevated: false)
            } else {
                VStack(spacing: 10) {
                    ForEach(dsh.plugins) { p in pluginCard(p) }
                }
            }
        }
    }

    private func pluginCard(_ p: DSHPluginStatus) -> some View {
        let isOpen = expanded.contains(p.name)
        let hasWeb = p.hasClient && p.state != "disabled"
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                LumoIconTile(symbol: hasWeb ? "safari.fill" : "puzzlepiece.extension.fill",
                             gradient: hasWeb ? [LumoTheme.blue, LumoTheme.cyan] : [LumoTheme.indigo, LumoTheme.violet],
                             size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(p.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if !p.version.isEmpty {
                            Text(p.version)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    HStack(spacing: 6) {
                        LumoPill(text: p.stateLabel, icon: p.isLoaded ? "checkmark.circle" : "exclamationmark.circle",
                                 tint: stateColor(p))
                        if p.tools.isEmpty {
                            LumoPill(text: hasWeb ? "无工具 · 看网页端" : "无工具", icon: "wrench.and.screwdriver",
                                     tint: Color.secondary)
                        } else {
                            LumoPill(text: "\(p.tools.count) 个工具", icon: "wrench.and.screwdriver", tint: LumoTheme.violet)
                        }
                    }
                }
                Spacer(minLength: 4)
            }

            if hasWeb {
                HStack(spacing: 8) {
                    Button {
                        DSHWebBridge.shared.requestOpen(pluginID: p.name, viewID: nil)
                    } label: {
                        Label("打开网页端", systemImage: "safari")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundStyle(.white)
                            .background(LumoTheme.solidGradient, in: Capsule())
                    }
                    .buttonStyle(LumoPressStyle())
                    Button {
                        if isOpen { expanded.remove(p.name) } else { expanded.insert(p.name) }
                    } label: {
                        Label(isOpen ? "收起" : "原因", systemImage: isOpen ? "chevron.up" : "chevron.down")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                }
            } else {
                Button {
                    if isOpen { expanded.remove(p.name) } else { expanded.insert(p.name) }
                } label: {
                    Label(isOpen ? "收起" : "原因", systemImage: isOpen ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if isOpen || p.isProblem {
                VStack(alignment: .leading, spacing: 5) {
                    if !p.reason.isEmpty {
                        info("宿主原因", p.reason)
                    }
                    if !p.tools.isEmpty {
                        info("注册工具", p.tools.map { "dsh_" + $0 }.joined(separator: "、"))
                    }
                    if !p.needs.isEmpty {
                        info("缺的宿主服务", p.needs.joined(separator: "、"))
                    }
                    if !p.skippedInjects.isEmpty {
                        info("未满足的 ctx.inject", p.skippedInjects.joined(separator: "、"))
                    }
                    ForEach(p.notes, id: \.self) { n in
                        Text("· " + n)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if p.hasClient {
                        info("网页端", p.clientEntry + "（平台 " + p.clientPlatform + "）— 网页端和宿主半侧互不影响，在「插件页」里单独打开。")
                    }
                    if let o = web.outcomes[p.name] {
                        info("上次网页端", o.shortState)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let u = URL(string: p.homepage), !p.homepage.isEmpty {
                Link(destination: u) {
                    Label("打开插件主页", systemImage: "link")
                        .font(.caption)
                }
            }
        }
        .padding(13)
        .lumoCard(radius: 16, tint: hasWeb ? LumoTheme.blue : LumoTheme.indigo)
    }

    private func info(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(v)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 日志

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "诊断")
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    showLog.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 14))
                            .foregroundStyle(LumoTheme.blue)
                            .frame(width: 24)
                        Text("日志（桥接 \(dsh.log.count) 条）")
                            .font(.subheadline)
                        Spacer(minLength: 0)
                        Image(systemName: showLog ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(LumoPressStyle())
                if showLog {
                    Divider().opacity(0.5)
                    Text(nodeLogTail)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .lumoCard(radius: 16, tint: LumoTheme.indigo, elevated: false)
        }
    }

    // MARK: 文案

    private func stateColor(_ p: DSHPluginStatus) -> Color {
        if p.isLoaded { return p.tools.isEmpty ? LumoTheme.violet : LumoTheme.blue }
        switch p.state {
        case "needs": return Color.orange
        case "failed": return Color.red
        default: return Color.secondary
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
