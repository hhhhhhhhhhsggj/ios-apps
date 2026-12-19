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

/// 网页端插件的全屏页面：上面是真实的载入状态，中间是 WKWebView，下面是注册到的视图（页面调起入口）。
@MainActor
struct DSHWebScreen: View {
    let request: DSHWebRequest
    @ObservedObject private var bridge = DSHWebBridge.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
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
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .background(Color(.systemBackground))
        .task(id: bridge.request?.id ?? request.id) { await bridge.loadCurrent() }
    }

    // MARK: 顶部

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(bridge.current?.title ?? (bridge.request?.pluginID ?? request.pluginID))
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                Task { await bridge.reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .medium))
            }
            .disabled(bridge.loading)
            .accessibilityLabel("重新载入")

            Button {
                bridge.dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var subtitle: String {
        var parts: [String] = [bridge.request?.pluginID ?? request.pluginID]
        parts.append(bridge.runtimeReady ? "网页运行时就绪" : "网页运行时未就绪")
        if let cur = bridge.current {
            parts.append(cur.ok ? "已载入" : "失败")
            if !cur.activeView.isEmpty { parts.append("显示 \(cur.activeView)") }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 底部

    private var footer: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                if let cur = bridge.current {
                    HStack(spacing: 6) {
                        Image(systemName: cur.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(cur.ok ? .green : .red)
                        Text(cur.ok ? "插件网页端真实载入成功" : "插件网页端载入失败")
                            .font(.footnote.weight(.semibold))
                        Spacer(minLength: 0)
                        Text("注册视图 \(cur.views.count) 个")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if !cur.error.isEmpty {
                        Text(cur.error)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !cur.needs.isEmpty {
                        Text("缺少的客户端服务：" + cur.needs.joined(separator: "、"))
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

                    ForEach(cur.notes, id: \.self) { n in
                        Text("· " + n)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if !bridge.loading {
                    Text(bridge.stageText.isEmpty ? "还没有载入结果。" : bridge.stageText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if !bridge.stageText.isEmpty, (bridge.current?.error ?? "").isEmpty {
                    Text("网页端反馈：" + bridge.stageText)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(maxHeight: 190)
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
                    Text(v.openable ? v.kindLabel + " · " + v.id : "不可独立渲染")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background((active ? Color.accentColor : Color(.secondarySystemBackground)),
                        in: RoundedRectangle(cornerRadius: 9))
            .foregroundStyle(active ? Color.white : (v.openable ? Color.primary : Color.secondary))
        }
        .disabled(!v.openable)
    }
}
