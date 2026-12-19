import SwiftUI
import WebKit

/// 兼容旧名字：真正的 WKWebView 承载在 DSHWebBridge / DSHWebContainerView（Core/DSHWeb.swift）。
/// 以前的「输入 npm 包名 → 从 CDN 拉 client.js」已经去掉：不再从网络取第三方脚本执行。
struct PluginPageView: View {
    var body: some View {
        DSHWebContainerView()
    }
}

/// 插件页：直接扫描 Documents/dsh/plugins 里已装、带浏览器入口的插件。
/// 不依赖宿主有没有启动、也不依赖 status.json 这个旧快照：装好就能点开。
@MainActor
struct PluginPageScreen: View {
    @ObservedObject private var bridge = DSHWebBridge.shared
    @ObservedObject private var dsh = DSHBridge.shared
    @ObservedObject private var node = NodeHost.shared

    @State private var plugins: [DSHWebPlugin] = []
    @State private var scanned = false
    @State private var expanded: Set<String> = []

    /// 从「DSH 宿主」页某个插件点进来时带上它
    var installed: DSHPluginStatus? = nil

    init(installed: DSHPluginStatus? = nil) {
        self.installed = installed
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let installed { targetCard(installed) }
                listSection
                boundaryCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .background(LumoAuraBackground(intensity: 0.85))
        .navigationTitle("插件页")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { scan() }
        .task {
            await DSHBridge.shared.fetchStatus()
            scan()
        }
    }

    // MARK: 列表

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "可打开的网页端插件 (\(plugins.count))")
            if plugins.isEmpty {
                Text(scanned
                     ? "Documents/dsh/plugins 里没有带浏览器入口的插件。去「插件市场」装一个，或把 npm 包解压进去。"
                     : "正在读取已安装的插件…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lumoCard(radius: 16, tint: LumoTheme.violet, elevated: false)
            } else {
                VStack(spacing: 10) {
                    ForEach(plugins) { p in card(p) }
                }
            }
        }
    }

    private func card(_ p: DSHWebPlugin) -> some View {
        let isOpen = expanded.contains(p.id)
        let last = bridge.outcomes[p.id]
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                LumoIconTile(symbol: "safari.fill", gradient: [LumoTheme.blue, LumoTheme.cyan], size: 32)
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
                    if !p.summary.isEmpty {
                        Text(p.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
            }

            HStack(spacing: 6) {
                LumoPill(text: p.entryExists ? "入口就绪" : "入口缺失",
                         icon: p.entryExists ? "checkmark.circle" : "exclamationmark.triangle",
                         tint: p.entryExists ? LumoTheme.blue : Color.orange)
                LumoPill(text: p.hostLabel, icon: "puzzlepiece.extension",
                         tint: p.hostState == "loaded" ? LumoTheme.violet : Color.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    DSHWebBridge.shared.requestOpen(pluginID: p.id, viewID: nil)
                } label: {
                    Label("打开", systemImage: "safari")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .foregroundStyle(.white)
                        .background(LumoTheme.solidGradient, in: Capsule())
                }
                .buttonStyle(LumoPressStyle())
                .disabled(!p.entryExists)
                .opacity(p.entryExists ? 1 : 0.45)

                Button {
                    if isOpen { expanded.remove(p.id) } else { expanded.insert(p.id) }
                } label: {
                    Label(isOpen ? "收起" : "详情 / 原因", systemImage: isOpen ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }

            if isOpen {
                VStack(alignment: .leading, spacing: 5) {
                    info("网页入口", p.clientEntry + "（" + (p.entryExists ? "存在" : "文件缺失") + "，平台 " + p.clientPlatform + "）")
                    info("宿主半侧（只影响 dsh_ 工具）", p.hostLabel + (p.hostReason.isEmpty ? "" : " — " + p.hostReason))
                    info("安装目录", p.dirPath)
                    if let last {
                        info("上次网页端", last.shortState)
                        if !last.ok && !last.error.isEmpty { info("失败原因", last.error) }
                        if !last.needs.isEmpty { info("缺少的客户端服务", last.needs.joined(separator: "、")) }
                    } else {
                        info("上次网页端", "还没在本机打开过；打开一次后这里会显示真实结果。")
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(13)
        .lumoCard(radius: 16, tint: LumoTheme.blue)
    }

    // MARK: 从宿主页点进来

    private func targetCard(_ p: DSHPluginStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "这个插件")
            VStack(alignment: .leading, spacing: 8) {
                Text(p.displayName)
                    .font(.subheadline.weight(.semibold))
                if let web = plugins.first(where: { $0.id == p.name || $0.packageName == p.packageName }) {
                    Button {
                        DSHWebBridge.shared.requestOpen(pluginID: web.id, viewID: nil)
                    } label: {
                        Label("在网页端打开", systemImage: "safari")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .foregroundStyle(.white)
                            .background(LumoTheme.solidGradient, in: Capsule())
                    }
                    .buttonStyle(LumoPressStyle())
                    .disabled(!web.entryExists)
                } else {
                    Text(whyNotOpenable(p))
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 16, tint: LumoTheme.violet)
        }
    }

    private func whyNotOpenable(_ p: DSHPluginStatus) -> String {
        if p.state == "disabled" { return "\(p.packageName) 被手动关闭了（disabled.json），开一下开关才能打开。" }
        if !p.hasClient { return "\(p.packageName) 没有浏览器入口（package.json 的 exports['./client'] 或 dsh.client），只有宿主半侧。" }
        if p.clientPlatform != "web" && !p.clientPlatform.isEmpty {
            return "\(p.packageName) 的客户端入口是给 \(p.clientPlatform) 的，不是网页端。"
        }
        return "\(p.packageName) 的网页入口 \(p.clientEntry) 不存在或不在插件目录里，打不开。"
    }

    // MARK: 边界

    private var boundaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "边界")
            VStack(alignment: .leading, spacing: 6) {
                info("提供", "slots / sidebarRight / sidebarRightTabs / locale / layout 五个客户端服务；插件的偏好与历史存在本机，重启后还在。")
                info("不提供", "DSH 的 webServer：插件自己的 /plugins/… /api/… 宿主路由一律 404，页面里需要这些数据的行会显示「未安装 / 读不到」，不会假装有数。")
                info("安全", "只读 Documents/dsh/plugins 里已装插件的浏览器入口，校验路径、后缀和大小；不联网下载脚本，也不接受对话里传来的脚本。")
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 16, tint: LumoTheme.indigo, elevated: false)
        }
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

    private func scan() {
        plugins = DSHWebRegistry.installed()
        scanned = true
    }
}
