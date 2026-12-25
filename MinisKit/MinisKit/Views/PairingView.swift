import SwiftUI
import UniformTypeIdentifiers

// 设置 → 配对文件 · 调试权限
// 真实展示：配对文件导入结果、本机设备信息、进程枚举、lockdownd 端口探测、能力清单。

@MainActor
struct PairingView: View {
    @ObservedObject private var store = PairingStore.shared
    @State private var extraHost = ""
    @State private var probing = false
    @State private var confirmRemove: PairingRecord?
    @State private var confirmClear = false
    @State private var jit: JITProbeResult?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                header
                pairingCard
                jitCard
                localCard
                processCard
                capabilityCard
                aiCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 34)
        }
        .background { LumoAuraBackground().ignoresSafeArea() }
        .navigationTitle("调试权限")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.refreshDeviceInfo()
            store.refreshProcesses()
            if jit == nil { jit = JITLab.probe() }
        }
        .confirmationDialog("移除这份配对记录？", isPresented: Binding(
            get: { confirmRemove != nil },
            set: { if !$0 { confirmRemove = nil } }
        ), titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                if let r = confirmRemove { store.remove(r) }
                confirmRemove = nil
            }
            Button("取消", role: .cancel) { confirmRemove = nil }
        } message: {
            Text("只删除 Lumo 沙盒里保存的配对文件和元数据。")
        }
        .confirmationDialog("清空全部配对记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空全部", role: .destructive) { store.removeAll() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除 Lumo 内的配对文件副本，不影响电脑上生成的原文件。")
        }
    }

    // MARK: 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                LumoIconTile(symbol: "key.horizontal.fill",
                             gradient: [LumoTheme.indigo, LumoTheme.violet], size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("配对文件 · 调试权限")
                        .font(.headline)
                    Text(store.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                LumoPill(text: "本机实测", icon: "checkmark.shield.fill", tint: LumoTheme.blue)
            }
            Text("导入配对文件后，Lumo 会校验密钥字段、记录公钥指纹，并在这里和对话里（pairing_debug 工具）显示可用与受限的能力。受 iOS 沙盒限制的部分逐项写明原因与替代方案。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 22, tint: LumoTheme.violet)
    }

    // MARK: 配对文件

    private var pairingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            LumoSectionTitle(title: "配对文件")
            VStack(alignment: .leading, spacing: 10) {
                if store.records.isEmpty {
                    Text("还没有配对文件。在电脑上用 jitterbugpair（iOS 17+，生成 32 字节 ed25519 配对文件）或 `idevicepair pair` 生成后，通过这里导入。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(store.records) { r in
                        recordRow(r)
                        if r.id != store.records.last?.id { LumoRowDivider(leading: 0) }
                    }
                }

                LumoGradientButton(title: store.records.isEmpty ? "导入配对文件（.plist）" : "再导入一份配对文件",
                                   icon: "doc.badge.plus") {
                    pickPairing()
                }

                HStack(spacing: 8) {
                    TextField("可选：额外探测的主机，如 192.168.1.5", text: $extraHost)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Button {
                        runProbe()
                    } label: {
                        if probing { ProgressView() } else { Text("探测").font(.footnote.weight(.semibold)) }
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(probing)
                }

                if !store.lastProbe.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("lockdownd 端口探测（真实 TCP 连接）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(store.lastProbe) { line in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(line.result == .reachable ? Color.green : Color.secondary.opacity(0.5))
                                    .frame(width: 6, height: 6)
                                Text("\(line.host):62078")
                                    .font(.caption.monospaced())
                                Spacer()
                                Text(PairingRuntime.describe(line.result))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if !store.records.isEmpty {
                    Button(role: .destructive) {
                        confirmClear = true
                    } label: {
                        Label("清空全部配对记录", systemImage: "trash")
                            .font(.footnote)
                    }
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: true)

            logCard
        }
    }

    private func recordRow(_ r: PairingRecord) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(r.deviceName ?? r.identifier)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                LumoPill(text: r.format, tint: LumoTheme.violet)
                Spacer(minLength: 0)
                Button {
                    confirmRemove = r
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除配对记录")
            }
            keyValue("identifier", r.identifier)
            keyValue("公钥指纹", r.publicKeyFingerprint)
            keyValue("密钥字段", fieldsSummary(r))
            if let n = r.lastCheckNote {
                Text(n).font(.caption2).foregroundStyle(.secondary)
            }
            Text("导入于 \(r.importedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func fieldsSummary(_ r: PairingRecord) -> String {
        var items: [String] = []
        if r.publicKeyBytes > 0 { items.append("public \(r.publicKeyBytes) B") }
        if r.hasHostCertificate { items.append("Host 证书") }
        if r.hasHostPrivateKey { items.append("Host 私钥") }
        if r.hasDeviceCertificate { items.append("设备证书") }
        if r.hasRootCertificate { items.append("Root 证书") }
        if r.hasEscrowBag { items.append("EscrowBag") }
        if r.hasSystemBUID { items.append("SystemBUID") }
        return items.isEmpty ? "无" : items.joined(separator: " · ")
    }

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LumoSectionTitle(title: "运行记录")
            VStack(alignment: .leading, spacing: 6) {
                if store.logs.isEmpty {
                    Text("暂无记录").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.logs.prefix(8).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: true)
        }
    }

    // MARK: JIT 与增强权限

    private var jitCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "JIT 与增强权限（真实检测）")
            VStack(alignment: .leading, spacing: 9) {
                if let j = jit {
                    HStack(spacing: 7) {
                        Image(systemName: j.execMemoryAllowed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(j.execMemoryAllowed ? .green : .orange)
                        Text(j.execMemoryAllowed ? "JIT 可执行内存：允许" : "JIT 可执行内存：被拒绝（errno \(j.execMmapErrno)）")
                            .font(.subheadline.weight(.medium))
                    }
                    keyValue("系统", "iOS \(j.osVersion)")
                    keyValue("调试器", j.isDebugged ? "已附加（P_TRACED）" : "未附加")
                    keyValue("权限", "get-task-allow \(yn(j.hasGetTaskAllow)) · dynamic-codesigning \(yn(j.hasDynamicCodesigning))")
                    keyValue("增强", "platform-application \(yn(j.hasPlatformApplication)) · no-sandbox \(yn(j.hasNoSandbox))")
                    keyValue("环境", "TrollStore \(j.detectedTrollStore ? "检测到" : "未检测") · 越狱 \(j.detectedJailbreak ? "检测到" : "未检测")")

                    if !j.entitlements.isEmpty {
                        DisclosureGroup("描述文件 Entitlements（\(j.entitlements.count)）") {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(j.entitlements.enumerated()), id: \.offset) { _, e in
                                    Text("\(e.key) = \(e.value)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.top, 4)
                        }
                        .font(.caption)
                    }

                    LumoRowDivider(leading: 0)

                    Text("可走的 JIT 路线").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Array(j.routes.enumerated()), id: \.offset) { _, r in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: r.available ? "checkmark.circle.fill" : "circle.dashed")
                                .font(.caption)
                                .foregroundStyle(r.available ? Color.green : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name).font(.caption.weight(.medium))
                                Text(r.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                } else {
                    Text("正在检测…").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    jit = JITLab.probe()
                } label: {
                    Label("重新检测", systemImage: "arrow.clockwise").font(.footnote)
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: true)
        }
    }

    private func yn(_ b: Bool) -> String { b ? "有" : "无" }

    // MARK: 本机信息

    private var localCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "本机设备信息（真实 API）")
            if let info = store.deviceInfo {
                VStack(spacing: 0) {
                    keyRow("设备", "\(info.model) · \(info.machine)")
                    LumoRowDivider(leading: 15)
                    keyRow("系统", "\(info.systemName) \(info.systemVersion)")
                    LumoRowDivider(leading: 15)
                    keyRow("CPU / 内存", "\(info.processorCount) 核 · \(info.physicalMemoryMB) MB")
                    LumoRowDivider(leading: 15)
                    keyRow("屏幕", info.screen)
                    LumoRowDivider(leading: 15)
                    keyRow("Lumo", "\(info.bundleVersion) (\(info.bundleBuild)) · pid \(info.processIdentifier)")
                    LumoRowDivider(leading: 15)
                    keyRow("已运行", "\(info.uptimeHours) 小时")
                }
                .lumoCard(radius: 20, elevated: true)
            } else {
                Text("正在读取…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: 进程列表

    private var processCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "进程列表（sysctl KERN_PROC_ALL）")
            VStack(alignment: .leading, spacing: 8) {
                Text(store.processNote.isEmpty ? "正在读取…" : store.processNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !store.processes.isEmpty {
                    ForEach(store.processes.prefix(40)) { p in
                        HStack(spacing: 8) {
                            Text("\(p.pid)").font(.caption.monospacedDigit()).frame(width: 52, alignment: .leading)
                            Text(p.name).font(.caption.monospaced()).lineLimit(1)
                            Spacer(minLength: 0)
                            Text("ppid \(p.ppid)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    if store.processes.count > 40 {
                        Text("… 其余 \(store.processes.count - 40) 项未显示").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Button {
                    store.refreshProcesses()
                } label: {
                    Label("重新读取", systemImage: "arrow.clockwise").font(.footnote)
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: true)
        }
    }

    // MARK: 能力清单

    private var capabilityCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "能力清单（可用 / 受限 / 做不到）")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(store.capabilities.enumerated()), id: \.element.id) { idx, cap in
                    capabilityRow(cap)
                    if idx != store.capabilities.count - 1 { LumoRowDivider(leading: 15) }
                }
            }
            .lumoCard(radius: 20, elevated: true)
        }
    }

    private func capabilityRow(_ cap: PairingCapability) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: cap.status.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(statusColor(cap.status))
                Text(cap.title)
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 4)
                Text(cap.status.label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor(cap.status))
            }
            Text(cap.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !cap.alternative.isEmpty {
                Text("替代：\(cap.alternative)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
    }

    private func statusColor(_ s: PairingCapabilityStatus) -> Color {
        switch s {
        case .available: return .green
        case .limited: return .orange
        case .blocked: return LumoTheme.violet
        case .impossible: return .red
        }
    }

    // MARK: AI 工具

    private var aiCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "对话里的 AI 也能用")
            VStack(alignment: .leading, spacing: 8) {
                Text("Lumo 的 AI 可以直接调用 pairing_debug 工具，在对话里查看配对状态、能力清单、设备信息、进程列表，或真实探测 lockdownd 端口；也可以在完全权限下调用 fs_* / linux_exec / script_run 等工具修改工作区与 Alpine 里的文件。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("试试对 AI 说：用 pairing_debug 查看配对状态和能力清单；然后 probe 一下本机 62078。")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: true)
        }
    }

    // MARK: 辅助

    private func keyRow(_ k: String, _ v: String) -> some View {
        HStack(spacing: 10) {
            Text(k).font(.subheadline)
            Spacer(minLength: 8)
            Text(v)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
    }

    private func keyValue(_ k: String, _ v: String) -> some View {
        HStack(spacing: 8) {
            Text(k)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            Text(v)
                .font(.caption2.monospaced())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private func pickPairing() {
        FilePick.pick([.item]) { url in
            guard let url else { return }
            Task { @MainActor in
                do {
                    try store.importPairing(from: url)
                } catch {
                    store.log("导入失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func runProbe() {
        guard !probing else { return }
        probing = true
        let host = extraHost.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            await store.probe(extraHost: host.isEmpty ? nil : host)
            probing = false
        }
    }
}
