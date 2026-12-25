import SwiftUI
import WebKit

/// 挂在根视图上（`.modifier(DSHWebPresenter())`）即可：
/// 用户点插件页面、或 AI 调 dsh_web_open 时，把 DSH 网页端插件全屏打开。
@MainActor
struct DSHWebPresenter: ViewModifier {
    @ObservedObject private var bridge = DSHWebBridge.shared

    init() {}

    private var item: Binding<DSHWebRequest?> {
        Binding(
            get: { bridge.request },
            set: { new in
                if new == nil && bridge.request != nil { bridge.dismiss() }
            }
        )
    }

    func body(content: Content) -> some View {
        content.fullScreenCover(item: item) { req in
            DSHWebScreen(request: req)
        }
    }
}

/// 网页端插件的全屏页面：上面是标题与真实状态，中间是 WKWebView（插件自己的浏览器代码），
/// 下面是注册到的视图与「真实结果 / 失败原因」。
@MainActor
struct DSHWebScreen: View {
    let request: DSHWebRequest
    @ObservedObject private var bridge = DSHWebBridge.shared
    @State private var showDetail = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                DSHWebContainerView()
                if bridge.loading {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("正在载入插件网页端…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .task(id: bridge.request?.id ?? request.id) { await bridge.loadCurrent() }
        // 写方法（POST / PUT）转发前的用户确认：每次调用一条，默认拒绝；不会自动允许。
        .alert(item: $bridge.writePrompt) { prompt in
            Alert(
                title: Text("允许这一条写请求？"),
                message: Text("\(prompt.pluginID) 请求 \(prompt.method) \(prompt.path)\n来源：\(prompt.source)\n只会转发到本机回环 webServer，不带 Cookie / API key。"),
                primaryButton: .destructive(Text("拒绝")) { bridge.answerWrite(false) },
                secondaryButton: .default(Text("允许这一次")) { bridge.answerWrite(true) }
            )
        }
    }

    // MARK: 顶部

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            LumoIconTile(symbol: "safari.fill", gradient: [LumoTheme.blue, LumoTheme.cyan], size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(bridge.current?.title ?? (bridge.request?.pluginID ?? request.pluginID))
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusTint)
                        .frame(width: 6, height: 6)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let p = DSHWebRegistry.lookup(bridge.current?.pluginID ?? (bridge.request?.pluginID ?? request.pluginID)) {
                DSHPluginConfigButton(plugin: p)
            }
            Button {
                Task { await bridge.reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .disabled(bridge.loading)
            .accessibilityLabel("重新载入")

            Button {
                bridge.dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var statusTint: Color {
        if bridge.loading { return .orange }
        guard let cur = bridge.current else { return .secondary }
        if !cur.ok || !cur.error.isEmpty { return .red }
        if !cur.viewError.isEmpty { return .orange }
        return LumoTheme.blue
    }

    private var subtitle: String {
        var parts: [String] = [bridge.request?.pluginID ?? request.pluginID]
        if bridge.loading {
            parts.append("载入中")
        } else if let cur = bridge.current {
            parts.append(cur.ok ? "已载入" : "载入失败")
            if !cur.activeView.isEmpty { parts.append("显示 " + cur.activeView) }
        } else {
            parts.append(bridge.runtimeReady ? "运行时就绪" : "运行时未就绪")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 底部

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let cur = bridge.current {
                HStack(spacing: 6) {
                    Image(systemName: cur.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(cur.ok ? LumoTheme.blue : Color.red)
                    Text(cur.ok ? "插件网页端已真实载入" : "插件网页端载入失败")
                        .font(.footnote.weight(.semibold))
                    Spacer(minLength: 0)
                    if cur.ok {
                        Text("视图 \(cur.views.count)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let d = DSHWebRouteCompat.shared.lastDecision {
                        Text(d.allowed ? "路由已放行" : "路由 \(d.status) \(d.code)")
                            .font(.caption2)
                            .foregroundStyle(d.allowed ? Color.secondary : Color.red)
                    }
                    Button {
                        showDetail.toggle()
                    } label: {
                        Image(systemName: showDetail ? "chevron.down" : "chevron.up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .accessibilityLabel(showDetail ? "收起详情" : "展开详情")
                }

                if !cur.error.isEmpty {
                    Text(cur.error)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !cur.viewError.isEmpty {
                    Text("视图错误：" + cur.viewError)
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !cur.views.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(cur.views) { v in
                                viewChip(v, active: cur.activeView == v.id)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                if showDetail {
                    VStack(alignment: .leading, spacing: 5) {
                        if !cur.needs.isEmpty {
                            detail("缺少的客户端服务", cur.needs.joined(separator: "、"))
                        }
                        if !cur.module.isEmpty {
                            detail("模块形态", cur.module + (cur.exports.isEmpty ? "" : "，导出 " + cur.exports.joined(separator: ", ")))
                        }
                        ForEach(cur.views.filter { !$0.openable }, id: \.self) { v in
                            detail("不可独立渲染：" + v.title, v.reason)
                        }
                        ForEach(cur.notes, id: \.self) { n in
                            Text("· " + n)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        detail("边界", "只提供 slots / sidebarRight / sidebarRightTabs / locale / layout；没有 DSH 的 webServer，只有受限兼容层：每个已启用插件只能访问它自己静态声明的 /plugins/<id>/ 与 /api/<id>/ 路由（默认只读 GET/HEAD、只连本机回环、10 秒超时、响应 ≤2MB、并发 ≤2、不转发 Cookie/API key；POST/PUT 需配置声明且每次确认）。没在静态清单里声明的 /plugins/… /api/… 路由会 404（真实 JSON：ROUTE_NOT_DECLARED），页面会显示读不到。")
                        if !bridge.logs.isEmpty {
                            detail("最后一条日志", bridge.logs.last ?? "")
                        }
                    }
                    .padding(.top, 2)
                }
            } else if !bridge.loading {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text(bridge.stageText.isEmpty ? "还没有载入结果。" : bridge.stageText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial)
    }

    private func detail(_ k: String, _ v: String) -> some View {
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

    private func viewChip(_ v: DSHWebViewInfo, active: Bool) -> some View {
        Button {
            Task { _ = await bridge.openView(v.id) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: v.openable ? "rectangle.on.rectangle" : "nosign")
                    .font(.system(size: 11))
                VStack(alignment: .leading, spacing: 0) {
                    Text(v.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text(v.openable ? v.kindLabel : "不可独立渲染")
                        .font(.system(size: 10))
                        .foregroundStyle(active ? Color.white.opacity(0.8) : Color.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                if active {
                    Capsule().fill(LumoTheme.solidGradient)
                } else {
                    Capsule().fill(Color.primary.opacity(0.07))
                }
            }
            .foregroundStyle(active ? Color.white : (v.openable ? Color.primary : Color.secondary))
        }
        .buttonStyle(LumoPressStyle())
        .disabled(!v.openable)
    }
}
