import SwiftUI
import WebKit

/// 兼容旧名字：真正的 WKWebView 承载在 DSHWebBridge / DSHWebContainerView（Core/DSHWeb.swift）。
/// 以前的「输入 npm 包名 → 从 CDN 拉 client.js」已经去掉：不再从网络取第三方脚本执行。
struct PluginPageView: View {
    var body: some View {
        DSHWebContainerView()
    }
}

/// 插件页面入口：只列 Documents/dsh/plugins 里已安装且启用的 DSH 网页端插件，
/// 点一下交给 DSHWebBridge 在 WKWebView 里真实载入（会弹出全屏页面）。
@MainActor
struct PluginPageScreen: View {
    @ObservedObject private var bridge = DSHWebBridge.shared
    @State private var plugins: [DSHWebPlugin] = []
    @State private var scanned = false

    /// 从「DSH 宿主」页某个插件点进来时带上它
    var installed: DSHPluginStatus? = nil

    init(installed: DSHPluginStatus? = nil) {
        self.installed = installed
    }

    var body: some View {
        List {
            if let installed { targetSection(installed) }

            Section {
                if plugins.isEmpty {
                    Text(scanned
                         ? "没有可打开的 DSH 网页端插件。只有「已安装 + 未被关闭 + 带 web 客户端入口」的插件会出现在这里。"
                         : "正在读取已安装的插件…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(plugins) { p in
                    Button {
                        DSHWebBridge.shared.requestOpen(pluginID: p.id, viewID: nil)
                    } label: {
                        row(p)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("已安装且启用的网页端插件 (\(plugins.count))")
            } footer: {
                Text("打开后在 WKWebView 里运行插件自己的浏览器代码。Lumo 的网页端只提供 slots / sidebarRight / sidebarRightTabs 三个客户端服务，别的服务会如实报错；只靠 DSH 会话数据（如计划审批 pendingInteraction）显示的内容不会伪造出来。")
            }

            Section {
                Text("插件代码只从 Documents/dsh/plugins 读取，读取前校验路径、后缀和大小；不从网络下载，也不接受任何来自对话的脚本。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } header: {
                Text("安全边界")
            }
        }
        .navigationTitle("插件页面")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { scan() }
        .task { await DSHBridge.shared.fetchStatus(); scan() }
    }

    // MARK: 指定插件

    @ViewBuilder
    private func targetSection(_ p: DSHPluginStatus) -> some View {
        Section {
            if let web = plugins.first(where: { $0.id == p.name || $0.packageName == p.packageName }) {
                Button {
                    DSHWebBridge.shared.requestOpen(pluginID: web.id, viewID: nil)
                } label: {
                    Label("在网页端打开 \(web.displayName)", systemImage: "safari")
                }
            } else {
                Text(whyNotOpenable(p))
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("这个插件")
        }
    }

    private func whyNotOpenable(_ p: DSHPluginStatus) -> String {
        if p.state == "disabled" { return "\(p.packageName) 在插件页被关闭了（disabled.json），不能打开。" }
        if !p.hasClient { return "\(p.packageName) 没有浏览器半侧入口（package.json 的 dsh.client / exports['./client']），只有宿主半侧。" }
        if p.clientPlatform != "web" && !p.clientPlatform.isEmpty {
            return "\(p.packageName) 的客户端入口是给 \(p.clientPlatform) 用的，不是网页端。"
        }
        return "\(p.packageName) 的网页入口 \(p.clientEntry) 不存在或不在插件目录里，不能打开。"
    }

    // MARK: 行

    private func row(_ p: DSHWebPlugin) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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
                Image(systemName: p.entryExists ? "chevron.right" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(p.entryExists ? Color.secondary : Color.orange)
            }
            Text("入口 \(p.clientEntry) · 宿主半侧 \(p.hostLabel)" + (p.entryExists ? "" : " · 入口文件缺失"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if let o = bridge.outcomes[p.id] {
                Text("上次网页端：" + o.shortState)
                    .font(.system(size: 11))
                    .foregroundStyle(o.ok ? Color.secondary : Color.orange)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func scan() {
        plugins = DSHWebRegistry.installed()
        scanned = true
    }
}
