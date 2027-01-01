import SwiftUI

// MARK: - 入口模式

enum LumoNetworkMode: String, CaseIterable, Identifiable, Hashable {
    case routing
    case proxy
    case tailscale
    case dns
    case bonjour

    var id: String { rawValue }

    var title: String {
        switch self {
        case .routing: return "网络路由"
        case .proxy: return "代理"
        case .tailscale: return "Tailscale"
        case .dns: return "Shell 容器 DNS"
        case .bonjour: return "本地发现"
        }
    }

    var symbol: String {
        switch self {
        case .routing: return "globe"
        case .proxy: return "arrow.triangle.branch"
        case .tailscale: return "point.3.connected.trianglepath.dotted"
        case .dns: return "list.bullet.rectangle"
        case .bonjour: return "antenna.radiowaves.left.and.right"
        }
    }

    var navigationTitle: String { title }
}

// MARK: - LumoNetworkView

/// 网络设置页入口：按 mode 显示五个页面之一。
/// 每页都是原生 Form（分组样式）：主文字用默认 primary（浅色下黑色），说明文字灰色。
/// 不读取、不修改系统网络设置；接线由调用方负责。
@MainActor
struct LumoNetworkView: View {
    let mode: LumoNetworkMode

    init(mode: LumoNetworkMode) {
        self.mode = mode
    }

    var body: some View {
        Group {
            switch mode {
            case .routing:
                LumoNetworkRoutingView()
            case .proxy:
                LumoNetworkProxyView()
            case .tailscale:
                LumoNetworkTailscaleView()
            case .dns:
                LumoNetworkDNSView()
            case .bonjour:
                LumoNetworkBonjourView()
            }
        }
        .navigationTitle(mode.navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 共用小部件（仅本组 LumoNetwork* 页面使用）

/// 灰色说明文字（分组 footer / 卡片内说明）。
struct LumoNetworkHint: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
    }
}

/// 一行反馈：图标 + 主文字（黑色）+ 可选灰色说明；用于未选、取消、无结果、失败等状态。
struct LumoNetworkFeedback: View {
    let symbol: String
    let text: String
    var tint: Color = .secondary
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

/// 键值行：左侧主文字黑色，右侧值（可灰色）。
struct LumoNetworkValueRow: View {
    let title: String
    let value: String
    var valueColor: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(value)
                .font(.footnote.monospaced())
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
                .lineLimit(3)
        }
    }
}
