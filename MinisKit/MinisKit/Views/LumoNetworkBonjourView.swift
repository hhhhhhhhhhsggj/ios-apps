import SwiftUI

// MARK: - 本地发现（Bonjour 浏览，非扫描）

@MainActor
struct LumoNetworkBonjourView: View {
    @ObservedObject private var discovery = LumoDiscovery.shared
    @State private var localFeedback: String?

    var body: some View {
        Form {
            Section {
                Toggle("本地发现", isOn: $discovery.enabled)
                LumoNetworkFeedback(symbol: discovery.browsing ? "antenna.radiowaves.left.and.right" : "wifi.slash",
                                    text: discovery.browsing ? "正在浏览 \(LumoDiscovery.serviceType) 服务" : (discovery.enabled ? "本地发现已打开" : "本地发现已关闭"),
                                    tint: discovery.browsing ? .green : .secondary,
                                    detail: discovery.enabled
                                        ? "打开时只浏览 Info.plist 已声明的 \(LumoDiscovery.serviceType) 服务；关闭会立刻取消浏览并断开连接。"
                                        : "关闭状态下不浏览、不连接；打开开关后才会开始浏览已声明的 \(LumoDiscovery.serviceType) 服务。")
            } header: {
                Text("开关")
            } footer: {
                LumoNetworkHint("设置页的开关与这里绑定的是同一个 LumoDiscovery.shared.enabled。")
            }

            if let localFeedback {
                Section("操作反馈") {
                    LumoNetworkFeedback(symbol: "info.circle.fill", text: localFeedback)
                }
            }

            Section {
                if !discovery.enabled {
                    LumoNetworkFeedback(symbol: "pause.circle", text: "未开启浏览",
                                        detail: "没有在浏览，也没有连接任何服务。打开上面的开关后开始。")
                } else if let error = discovery.lastError, !discovery.browsing {
                    LumoNetworkFeedback(symbol: "exclamationmark.triangle.fill", text: "无法浏览 Bonjour 服务",
                                        tint: .orange, detail: error)
                    Button("重新浏览") {
                        localFeedback = "已重新开始浏览 \(LumoDiscovery.serviceType) 服务。"
                        discovery.restartBrowsing()
                    }
                } else if discovery.services.isEmpty {
                    LumoNetworkFeedback(symbol: discovery.browsing ? "hourglass" : "circle.dashed",
                                        text: discovery.browsing ? "暂未发现 \(LumoDiscovery.serviceType) 服务" : "浏览未在运行",
                                        detail: discovery.browsing
                                            ? "只浏览已声明的 \(LumoDiscovery.serviceType)，不扫描网段。请确认提供服务的设备与 Lumo 在同一局域网并确实广播了 \(LumoDiscovery.serviceType)。"
                                            : "点「重新浏览」再试。")
                    if discovery.enabled {
                        Button("重新浏览") {
                            localFeedback = "已重新开始浏览 \(LumoDiscovery.serviceType) 服务。"
                            discovery.restartBrowsing()
                        }
                    }
                } else {
                    ForEach(discovery.services) { service in
                        serviceRow(service)
                    }
                    if case .idle = discovery.connection {
                        LumoNetworkFeedback(symbol: "hand.tap", text: "尚未选择服务",
                                            detail: "发现 \(discovery.services.count) 个服务；点某一项右侧的「连接」才会建立连接，不会自动连接。")
                    }
                }
            } header: {
                Text("已声明的 \(LumoDiscovery.serviceType) 服务")
            } footer: {
                LumoNetworkHint(discovery.statusText)
            }

            Section("连接") {
                connectionSection
            }

            Section("说明") {
                ForEach(Self.notes, id: \.self) { note in
                    LumoNetworkHint(note)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: 服务行

    private func serviceRow(_ service: LumoDiscoveredService) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(service.displayName)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(service.detail)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if case .connected(let current) = discovery.connection, current.id == service.id {
                Button("断开", role: .destructive) {
                    discovery.disconnect()
                    localFeedback = "已断开与 \(service.displayName) 的连接；浏览仍在继续。"
                }
                .buttonStyle(.borderless)
                .font(.subheadline)
            } else if case .connecting(let pending) = discovery.connection, pending.id == service.id {
                HStack(spacing: 6) {
                    ProgressView()
                    Text("连接中…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button("连接") {
                    localFeedback = nil
                    discovery.connect(to: service)
                }
                .buttonStyle(.borderless)
                .font(.subheadline)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: 连接反馈

    @ViewBuilder
    private var connectionSection: some View {
        switch discovery.connection {
        case .idle:
            LumoNetworkFeedback(symbol: "bolt.slash", text: "未连接任何服务",
                                detail: discovery.connectionText)
        case .connecting(let service):
            HStack(spacing: 8) {
                ProgressView()
                Text("正在连接 \(service.displayName)…")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
        case .connected(let service):
            LumoNetworkFeedback(symbol: "checkmark.circle.fill", text: "已连接 \(service.displayName)",
                                tint: .green, detail: discovery.connectionText)
            Button("断开连接", role: .destructive) {
                discovery.disconnect()
                localFeedback = "已断开与 \(service.displayName) 的连接；浏览仍在继续。"
            }
        case .failed(let message):
            LumoNetworkFeedback(symbol: "exclamationmark.triangle.fill", text: "无法连接到所选服务",
                                tint: .orange, detail: message)
            LumoNetworkFeedback(symbol: "info.circle", text: "可以重新点选其它服务，或点该服务的「连接」重试。")
        }
    }

    private static let notes: [String] = [
        "只浏览 Info.plist 的 NSBonjourServices 已声明的 _http._tcp；不枚举其它服务类型，也不做网段扫描。",
        "浏览结果来自系统 Bonjour（NWBrowser）。要连接哪个服务完全由你点选，同一时间只保留一条 TCP 连接。",
        "连接只表示 TCP 可达：Lumo 不会自动向该服务发送 HTTP 请求，也不保存服务地址或凭据。",
        "关闭开关会立刻取消浏览并断开连接；系统未授权本地网络或未声明服务类型时会显示错误码与处理提示。"
    ]
}
