import SwiftUI

// MARK: - Tailscale（与系统 Tailscale App 协作）

@MainActor
struct LumoNetworkTailscaleView: View {
    @AppStorage("lumo.network.tailscale.magicName") private var magicName = ""

    @State private var probe: LumoNetworkTailscale.ProbeResult?
    @State private var checking = false
    @State private var resolving = false
    @State private var resolution: LumoNetworkTailscale.Resolution?
    @State private var resolveError: String?

    var body: some View {
        Form {
            Section {
                LumoNetworkHint(LumoNetworkTailscaleNotes.summary)
            } header: {
                Text("与系统 Tailscale App 协作")
            }

            Section("连接步骤") {
                ForEach(Array(LumoNetworkTailscaleNotes.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 18, alignment: .leading)
                        Text(step)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Section {
                Button {
                    check()
                } label: {
                    Text(checking ? "正在检查…" : "检查系统 tailnet 地址")
                        .font(.body.weight(.medium))
                }
                .disabled(checking)

                if checking {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在读取网络接口…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if let probe {
                    LumoNetworkFeedback(symbol: probe.isConnected ? "checkmark.circle.fill" : "exclamationmark.circle.fill",
                                        text: probe.isConnected ? "发现系统提供的 tailnet 私有地址" : "未发现 utun 上的 tailnet 地址",
                                        tint: probe.isConnected ? .green : .orange,
                                        detail: probe.summary)
                    ForEach(probe.notes, id: \.self) { note in
                        LumoNetworkHint(note)
                    }
                } else {
                    LumoNetworkFeedback(symbol: "circle.dashed", text: "尚未检查",
                                        detail: "点上面的按钮读取当前接口；Lumo 只读取，不创建或修改任何 VPN / 路由。")
                }
            } header: {
                Text("系统是否提供了 tailnet 私有地址")
            } footer: {
                LumoNetworkHint("检查只调用 getifaddrs，查看是否有 utun 接口上的 100.64.0.0/10 地址。")
            }

            Section {
                TextField("MagicDNS 名称，如 mybox.tailxxxx.ts.net", text: $magicName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit { resolveName() }

                Button {
                    resolveName()
                } label: {
                    Text(resolving ? "正在解析…" : "解析 MagicDNS 名称")
                        .font(.body.weight(.medium))
                }
                .disabled(resolving)

                if resolving {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在通过系统解析器解析…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if let resolveError {
                    LumoNetworkFeedback(symbol: "exclamationmark.triangle.fill", text: "没有解析结果",
                                        tint: .orange, detail: resolveError)
                } else if let resolution {
                    LumoNetworkFeedback(symbol: resolution.hasTailnetAddress ? "checkmark.circle.fill" : "info.circle.fill",
                                        text: resolution.hasTailnetAddress ? "解析到 tailnet 私有地址" : "解析到地址，但不是 tailnet 私有地址",
                                        tint: resolution.hasTailnetAddress ? .green : .orange,
                                        detail: resolution.summary)
                } else {
                    LumoNetworkFeedback(symbol: "circle.dashed", text: "尚未解析",
                                        detail: "只解析你手动填写的名称；只有系统 Tailscale 正在运行且开启 MagicDNS 时，名称才会解析到 tailnet 地址。")
                }
            } header: {
                Text("解析 MagicDNS 名称")
            } footer: {
                LumoNetworkHint("名称仅做格式校验（字母、数字、连字符、点），不接受协议、端口、路径；解析走系统 getaddrinfo。")
            }

            Section("真实支持限度") {
                ForEach(LumoNetworkTailscaleNotes.limits, id: \.self) { note in
                    LumoNetworkHint(note)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func check() {
        guard !checking else { return }
        checking = true
        probe = nil
        let result = LumoNetworkTailscale.probeInterfaces()
        probe = result
        checking = false
    }

    private func resolveName() {
        guard !resolving else { return }
        let raw = magicName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            resolution = nil
            resolveError = "未填写名称：请先输入 MagicDNS 名称（例如 mybox.tailxxxx.ts.net），本次没有发起解析。"
            return
        }
        resolving = true
        resolution = nil
        resolveError = nil
        Task {
            let outcome = await LumoNetworkTailscale.resolve(raw)
            switch outcome {
            case .success(let value):
                resolution = value
            case .failure(let error):
                resolution = nil
                resolveError = error.errorDescription ?? "解析失败（未知原因）。"
            }
            resolving = false
        }
    }
}
