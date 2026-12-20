import SwiftUI

/// 插件总入口：一屏看清「宿主 / 工具」和「网页端」两件不同的事。
///
/// 口径（不造假成功）：
///   - 网页端能不能打开，只看 Documents/dsh/plugins 里包里有没有浏览器入口，和宿主有没有启动无关；
///   - 宿主 / 工具半侧的状态来自 Node 宿主（dsh-host.mjs）的真实结果，缺服务就写缺什么；
///   - 整个 App 只启动一次 Node，main.js 与 DSH 宿主共用同一个常驻进程。
@MainActor
struct PluginHubView: View {
    @EnvironmentObject private var st: AppState
    @ObservedObject private var dsh = DSHBridge.shared
    @ObservedObject private var node = NodeRunner.shared
    @ObservedObject private var web = DSHWebBridge.shared
    @ObservedObject private var local = PluginStore.shared

    @State private var installed: [String] = []
    @State private var disabled: Set<String> = []
    @State private var webPlugins: [DSHWebPlugin] = []
    @State private var expanded: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summaryCard
                dshSection
                localSection
                installedSection
                boundaryCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .background(LumoAuraBackground(intensity: 0.85))
        .navigationTitle("插件")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh() }
        .task {
            await DSHBridge.shared.fetchStatus()
            refresh()
        }
    }

    // MARK: 顶部概览

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                LumoIconTile(symbol: "puzzlepiece.extension.fill", size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("DSH 插件")
                        .font(.headline)
                    Text(headerSub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                LumoPill(text: "网页端 \(openableCount)/\(webPlugins.count)", icon: "safari", tint: LumoTheme.blue)
                LumoPill(text: "工具 \(dsh.tools.count)", icon: "wrench.and.screwdriver", tint: LumoTheme.violet)
                LumoPill(text: node.running ? "Node 运行中" : "Node 未启动",
                         icon: "cpu", tint: node.running ? LumoTheme.cyan : Color.orange)
            }
            Text("网页端和工具是两件事：带浏览器入口的插件现在就能打开；能用哪些 dsh_ 工具由宿主半侧注册决定。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .lumoCard(radius: 18)
        .lumoAppear()
    }

    private var headerSub: String {
        if dsh.state == "running" {
            return "宿主已载入 \(dsh.plugins.filter(\.isLoaded).count) 个插件"
        }
        return "打开网页端不需要先启动宿主；要工具再启动"
    }

    // MARK: 四个入口

    private var dshSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "DSH")
            VStack(spacing: 0) {
                NavigationLink { PluginPageScreen() } label: {
                    entryRow("safari.fill", [LumoTheme.blue, LumoTheme.cyan], "插件页",
                             webPlugins.isEmpty ? "还没有可打开的网页插件" : "\(openableCount) 个可直接打开")
                }
                .buttonStyle(LumoPressStyle())
                rowDivider
                NavigationLink { DSHStatusView() } label: {
                    entryRow("puzzlepiece.extension.fill", [LumoTheme.blue, LumoTheme.violet], "DSH 宿主",
                             hostLine)
                }
                .buttonStyle(LumoPressStyle())
                rowDivider
                NavigationLink { DSHMarketView() } label: {
                    entryRow("shippingbox.fill", [LumoTheme.violet, LumoTheme.indigo], "插件市场",
                             "搜索并安装 npm 上的 DSH 插件")
                }
                .buttonStyle(LumoPressStyle())
                rowDivider
                NavigationLink { NodeView() } label: {
                    entryRow("cpu.fill", [LumoTheme.cyan, LumoTheme.blue], "Node 运行时",
                             node.running ? "运行中" : "空闲")
                }
                .buttonStyle(LumoPressStyle())
            }
            .lumoCard(radius: 16, tint: LumoTheme.blue, elevated: false)
        }
    }

    private var hostLine: String {
        if !node.running { return "未启动 · 工具不可用" }
        switch dsh.state {
        case "running": return "运行中 · \(dsh.tools.count) 个工具"
        case "starting": return "载入中…"
        case "failed": return "失败，看原因"
        default: return "未载入插件"
        }
    }

    private var localSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "Lumo 本地插件")
            VStack(alignment: .leading, spacing: 0) {
                NavigationLink { PluginsView() } label: {
                    entryRow("shippingbox.and.arrow.backward.fill", [LumoTheme.indigo, LumoTheme.violet],
                             "本地插件", localLine)
                }
                .buttonStyle(LumoPressStyle())
                if !local.failures.isEmpty {
                    rowDivider
                    VStack(alignment: .leading, spacing: 4) {
                        Label("\(local.failures.count) 个加载失败（只是读不出来，文件还在）", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.orange)
                        ForEach(local.failures, id: \.self) { f in
                            Text(f)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                if !local.drafts.isEmpty || !local.quarantined.isEmpty || !local.shadowed.isEmpty {
                    rowDivider
                    VStack(alignment: .leading, spacing: 4) {
                        if !local.drafts.isEmpty {
                            Text("草稿/坏文件 \(local.drafts.count) 个：只列出来，删不删由你在「本地插件」里点（不会自动删）")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if !local.quarantined.isEmpty {
                            Text("工具暂停 \(local.quarantined.count) 个：本次运行连续失败 \(PluginStore.failureThreshold) 次，插件文件没动")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        if !local.shadowed.isEmpty {
                            Text("\(local.shadowed.count) 个插件工具不会交给模型：重名被挤掉或被暂停，原因在「本地插件 → 失败隔离」")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
            .lumoCard(radius: 16, tint: LumoTheme.indigo, elevated: false)
        }
    }

    private var localLine: String {
        var parts = ["\(local.plugins.count) 个", "启用 \(local.plugins.filter(\.enabled).count) 个"]
        if !local.drafts.isEmpty { parts.append("草稿 \(local.drafts.count)") }
        if !local.failures.isEmpty { parts.append("失败 \(local.failures.count)") }
        return parts.joined(separator: " · ")
    }

    /// 权限边界说明：本地插件很窄、DSH 插件不在同一条边界里，读写/联网/工具能力以插件详情里的审计为准
    private var boundaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "权限边界（写实）")
            VStack(alignment: .leading, spacing: 8) {
                Text(PluginAudit.boundary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider().opacity(0.4)
                Text(PluginAudit.dshBoundary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider().opacity(0.4)
                Text(CapabilityReadme.detectable)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(CapabilityReadme.unknown)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("每个本地插件的读写 / 联网 / 工具能力明细在「本地插件 → 详情 → 能力审计」；技能是纯文本，明细在「技能 → 详情 → 审计说明」。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 16, tint: LumoTheme.cyan, elevated: false)
        }
    }

    // MARK: 已装 DSH 插件

    private var installedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "已装 DSH 插件 (\(installed.count))")
            if installed.isEmpty {
                Text("还没装 DSH 插件。去「插件市场」装一个，装好就能在这里打开它的网页端。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lumoCard(radius: 16, tint: LumoTheme.violet, elevated: false)
            } else {
                VStack(spacing: 10) {
                    ForEach(installed, id: \.self) { name in
                        pluginCard(name)
                    }
                }
            }
            Text("开关写在 Documents/dsh/disabled.json；宿主在跑时切换后会自动重载。网页端只要没被关就能打开。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private func pluginCard(_ dirName: String) -> some View {
        let host = dsh.plugins.first { $0.name == dirName || $0.packageName == dirName }
        let webPlugin = webPlugins.first { $0.id == dirName || $0.packageName == dirName || $0.id == host?.packageName }
        let isOpen = expanded.contains(dirName)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                LumoIconTile(symbol: webPlugin != nil ? "safari.fill" : "puzzlepiece.extension.fill", size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(webPlugin?.displayName ?? host?.displayName ?? dirName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let v = webPlugin?.version ?? host?.version, !v.isEmpty {
                            Text(v)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Text("网页端 · " + webStateText(webPlugin))
                        .font(.caption2)
                        .foregroundStyle(webPlugin == nil ? Color.secondary : LumoTheme.blue)
                    Text("宿主 · " + hostStateText(host))
                        .font(.caption2)
                        .foregroundStyle(host == nil ? Color.secondary : (host?.isProblem == true ? Color.orange : Color.secondary))
                }
                Spacer(minLength: 4)
                Toggle("", isOn: Binding(
                    get: { !disabled.contains(dirName) },
                    set: { on in
                        if on { disabled.remove(dirName) } else { disabled.insert(dirName) }
                        saveDisabled()
                        refresh()
                        Task { await DSHBridge.shared.refreshIfRunning() }
                    }))
                    .labelsHidden()
            }

            HStack(spacing: 8) {
                if let w = webPlugin {
                    Button {
                        DSHWebBridge.shared.requestOpen(pluginID: w.id, viewID: nil)
                    } label: {
                        Label("打开网页", systemImage: "safari")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundStyle(.white)
                            .background(LumoTheme.solidGradient, in: Capsule())
                    }
                    .buttonStyle(LumoPressStyle())
                    .disabled(!w.entryExists)
                    .opacity(w.entryExists ? 1 : 0.45)
                }
                Button {
                    if isOpen { expanded.remove(dirName) } else { expanded.insert(dirName) }
                } label: {
                    Label(isOpen ? "收起原因" : "为什么 / 详情", systemImage: isOpen ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                // 只有静态核对过配置表的插件（如 dsh-emotion 0.4.x）才有配置入口
                if let w = webPlugin {
                    DSHPluginConfigButton(plugin: w, compact: false)
                }
                Spacer(minLength: 0)
            }

            if isOpen {
                VStack(alignment: .leading, spacing: 5) {
                    if let w = webPlugin {
                        reasonLine("网页入口", "\(w.clientEntry)（\(w.entryExists ? "存在" : "文件缺失")）")
                        if !w.hostReason.isEmpty {
                            reasonLine("宿主说明", w.hostReason)
                        }
                        reasonLine("边界", "只跑包里的浏览器入口，不下载远程脚本；没有 DSH 的 webServer，插件自己的 /plugins/… /api/… 路由会 404。")
                    } else {
                        reasonLine("网页端", "这个包没有浏览器入口（package.json 的 exports['./client'] 或 dsh.client），所以没有可打开的界面。")
                    }
                    if let h = host {
                        if !h.reason.isEmpty { reasonLine("宿主原因", h.reason) }
                        if !h.tools.isEmpty {
                            reasonLine("注册工具", h.tools.map { "dsh_" + $0 }.joined(separator: "、"))
                        }
                        ForEach(h.notes, id: \.self) { n in
                            Text("· " + n)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else if node.running {
                        reasonLine("宿主", "宿主还没扫描到这个插件，点「DSH 宿主」里刷新一次。")
                    } else {
                        reasonLine("宿主", "Node 宿主未启动，所以这里只有文件信息；不影响网页端打开。")
                    }
                    if let o = web.outcomes[dirName] ?? webPlugin.flatMap({ web.outcomes[$0.id] }) {
                        reasonLine("上次网页端", o.shortState)
                        if !o.ok && !o.error.isEmpty {
                            reasonLine("上次失败原因", o.error)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(13)
        .lumoCard(radius: 16, tint: webPlugin == nil ? LumoTheme.indigo : LumoTheme.blue)
    }

    private func webStateText(_ w: DSHWebPlugin?) -> String {
        guard let w else { return "无网页界面" }
        if !w.entryExists { return "入口文件缺失" }
        return "可直接打开"
    }

    private func hostStateText(_ h: DSHPluginStatus?) -> String {
        guard let h else { return node.running ? "未扫描" : "未启动" }
        if h.isLoaded && h.tools.isEmpty {
            return "已载入，未注册工具" + (h.hasClient ? "（功能在网页端）" : "")
        }
        return h.stateLabel
    }

    private func reasonLine(_ k: String, _ v: String) -> some View {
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

    // MARK: 行

    private var rowDivider: some View {
        Divider().opacity(0.5).padding(.leading, 54)
    }

    private func entryRow(_ icon: String, _ colors: [Color], _ title: String, _ sub: String) -> some View {
        HStack(spacing: 12) {
            LumoIconTile(symbol: icon, gradient: colors, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Text(sub)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    // MARK: 数据

    private var pluginsDir: URL { NodeHost.shared.pluginsDir }

    private var disabledFile: URL {
        NodeHost.shared.dshRoot.appendingPathComponent("disabled.json")
    }

    private var openableCount: Int {
        webPlugins.filter { $0.entryExists }.count
    }

    private func refresh() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: pluginsDir.path)) ?? []
        installed = names.filter { !$0.hasPrefix(".") }.sorted()
        webPlugins = DSHWebRegistry.installed()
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
}
