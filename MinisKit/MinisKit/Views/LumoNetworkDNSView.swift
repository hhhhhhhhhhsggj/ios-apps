import SwiftUI

// MARK: - Shell 容器 DNS

@MainActor
struct LumoNetworkDNSView: View {
    @ObservedObject private var service = LumoNetworkDNSService.shared
    @ObservedObject private var alpine = AlpineSession.shared
    @ObservedObject private var guest = GuestKitSession.shared

    @AppStorage("lumo.network.dns.draft") private var draft = ""
    @State private var target: LumoNetworkDNSTarget = .ish
    @State private var pendingServers: [String]?
    @State private var confirmingApply = false
    @State private var confirmingRevert = false
    @State private var localFeedback: String?

    /// 「完全权限」（ToolAccess.level == 2）才允许写入 / 撤销容器 DNS。
    private var isFullPermission: Bool { ToolAccess.level >= 2 }

    private var validServers: [String]? {
        if case .success(let servers) = LumoDNSInput.parse(draft) { return servers }
        return nil
    }

    private var inputIssue: String? {
        if case .failure(let issue) = LumoDNSInput.parse(draft) {
            return issue.errorDescription ?? "输入无效。"
        }
        return nil
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section {
                Picker("目标容器", selection: $target) {
                    ForEach(LumoNetworkDNSTarget.allCases) { item in
                        Text(item.shortTitle).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                LumoNetworkValueRow(title: "引擎状态", value: engineStatus)
            } header: {
                Text("目标")
            } footer: {
                LumoNetworkHint(LumoNetworkDNSNotes.summary)
            }

            Section {
                Button {
                    localFeedback = nil
                    Task { await service.refresh(target: target) }
                } label: {
                    Text(service.isWorking && service.workingTarget == target ? "正在与容器通信…" : "读取当前 /etc/resolv.conf")
                        .font(.body.weight(.medium))
                }
                .disabled(service.isWorking)

                if service.isWorking && service.workingTarget == target {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在通过容器引擎执行…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if service.currentState == .missing {
                    LumoNetworkFeedback(symbol: "doc.badge.minus", text: "容器里目前没有 /etc/resolv.conf",
                                        detail: "写入时会记录这一点；撤销会删除本次新建的文件。")
                } else if let current = service.currentText {
                    if current.isEmpty {
                        LumoNetworkFeedback(symbol: "doc", text: "文件存在但内容为空", detail: "当前目标：\(target.title)")
                    } else {
                        Text(current)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    LumoNetworkFeedback(symbol: "circle.dashed", text: "尚未读取",
                                        detail: "点上面的按钮读取 \(target.title) 里的 /etc/resolv.conf。")
                }
            } header: {
                Text("当前 /etc/resolv.conf")
            }

            Section {
                TextField("例如 1.1.1.1, 2606:4700:4700::1111", text: $draft)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.numbersAndPunctuation)

                if let issue = inputIssue {
                    if trimmedDraft.isEmpty {
                        LumoNetworkFeedback(symbol: "circle.dashed", text: "尚未输入 DNS 服务器",
                                            detail: "支持逗号 / 空格 / 换行分隔，也可粘贴 nameserver 行；最多 3 个 IP 字面量。")
                    } else {
                        LumoNetworkFeedback(symbol: "exclamationmark.triangle.fill", text: "输入被拒绝，不会写入",
                                            tint: .orange, detail: issue)
                    }
                } else if let servers = validServers {
                    LumoNetworkFeedback(symbol: "checkmark.circle.fill", text: "输入有效：\(servers.joined(separator: "，"))",
                                        tint: .green, detail: "将写入以下内容：\n\(LumoDNSConfScript.previewText(servers))")
                }

                if !isFullPermission {
                    LumoNetworkFeedback(symbol: "lock.fill", text: "需要「完全权限」才能写入或撤销",
                                        tint: .orange,
                                        detail: "当前权限：\(currentPermissionLabel)。请先把权限调到「完全权限」，再回到本页操作。")
                } else {
                    Button {
                        requestApply()
                    } label: {
                        Text("写入 /etc/resolv.conf…")
                            .font(.body.weight(.medium))
                    }
                    .disabled(service.isWorking || validServers == nil)
                }
            } header: {
                Text("设置 DNS 服务器")
            } footer: {
                LumoNetworkHint("只接受 IPv4 / IPv6 字面量（不接受主机名、端口、%zone、网段），最多 3 个；点击写入后会弹出确认，确认前不会改动容器。")
            }

            Section {
                if let backup = service.backups[target] {
                    LumoNetworkFeedback(symbol: "arrow.uturn.backward.circle", text: "有可撤销的备份",
                                        detail: "备份时间：\(backup.savedAt.formatted(date: .abbreviated, time: .shortened))；撤销会恢复为\(backup.existed ? "第一次写入前的内容" : "写入前不存在 /etc/resolv.conf 的状态")。")
                } else {
                    LumoNetworkFeedback(symbol: "circle.dashed", text: "暂无可撤销的备份",
                                        detail: "只有通过本页成功写入后才会保存第一次写入前的内容。")
                }
                Button(role: .destructive) {
                    requestRevert()
                } label: {
                    Text("撤销写入（恢复原内容）")
                        .font(.body.weight(.medium))
                }
                .disabled(!canRevert)
            } header: {
                Text("撤销")
            } footer: {
                LumoNetworkHint(canRevert ? "点击后会再次确认；确认后才会把备份写回容器。" : "需要完全权限、该目标已有备份且当前没有其它 DNS 操作在进行。")
            }

            Section("操作反馈") {
                if let localFeedback {
                    LumoNetworkFeedback(symbol: "info.circle.fill", text: localFeedback)
                } else if let error = service.lastError {
                    LumoNetworkFeedback(symbol: "exclamationmark.triangle.fill", text: "操作未完成", tint: .orange, detail: error)
                } else {
                    LumoNetworkFeedback(symbol: "info.circle", text: service.lastMessage)
                }
            }

            Section("真实支持限度") {
                ForEach(LumoNetworkDNSNotes.limits, id: \.self) { note in
                    LumoNetworkHint(note)
                }
            }
        }
        .formStyle(.grouped)
        .alert("确认写入容器的 /etc/resolv.conf？", isPresented: $confirmingApply, presenting: pendingServers) { servers in
            Button("取消", role: .cancel) {
                pendingServers = nil
                localFeedback = "已取消写入：容器里的 /etc/resolv.conf 没有任何改动。"
            }
            Button("确认写入") {
                pendingServers = nil
                localFeedback = nil
                Task { await service.apply(servers: servers, target: target) }
            }
        } message: { servers in
            Text("目标：\(target.title)\n将写入 \(servers.count) 个 nameserver：\(servers.joined(separator: "，"))\n\n只会改动该容器内的 /etc/resolv.conf，不改 iOS 系统 DNS；写入前会保存原内容以便撤销。")
        }
        .alert("确认撤销并恢复原内容？", isPresented: $confirmingRevert) {
            Button("取消", role: .cancel) {
                localFeedback = "已取消撤销：/etc/resolv.conf 保持当前内容，备份仍然保留。"
            }
            Button("确认撤销", role: .destructive) {
                localFeedback = nil
                Task { await service.revert(target: target) }
            }
        } message: {
            Text("目标：\(target.title)\n会把 /etc/resolv.conf 恢复为 Lumo 第一次写入前的内容（写入前不存在则删除新建文件），并清除本机备份。")
        }
    }

    // MARK: 状态文案

    private var currentPermissionLabel: String {
        let labels = ToolAccess.labels
        let index = min(max(ToolAccess.level, 0), labels.count - 1)
        return labels[index]
    }

    private var engineStatus: String {
        switch target {
        case .ish:
            if alpine.busy { return "正在执行命令：\(alpine.status)" }
            if alpine.verified { return "已就绪（\(alpine.status)）" }
            return "尚未启动：首次读取会自动挂载并自检 Alpine 根文件系统"
        case .guestKit:
            switch guest.phase {
            case .ready:
                return "已就绪"
            case .preparing:
                return "正在准备…"
            case .booting(let step):
                return "正在启动：\(step)"
            case .failed(let message):
                return "启动失败：\(String(message.prefix(60)))"
            case .stopped(let message):
                return "已停止：\(String(message.prefix(60)))"
            case .unavailable(let reason):
                return "不可用：\(String(reason.prefix(60)))"
            case .idle:
                return "未启动：请先在 GuestKit 终端启动引擎并等它就绪"
            }
        }
    }

    private var canRevert: Bool {
        isFullPermission && !service.isWorking && service.hasBackup(for: target)
    }

    // MARK: 操作

    private func requestApply() {
        guard !service.isWorking else {
            localFeedback = "已有 DNS 操作在进行，请稍候再试。"
            return
        }
        guard isFullPermission else {
            localFeedback = "已拒绝写入：DNS 写入需要「完全权限」，当前为「\(currentPermissionLabel)」。"
            return
        }
        guard let servers = validServers else {
            localFeedback = "已拒绝写入：输入不是有效的 IPv4 / IPv6 字面量，或超过 3 个。"
            return
        }
        localFeedback = nil
        pendingServers = servers
        confirmingApply = true
    }

    private func requestRevert() {
        guard !service.isWorking else {
            localFeedback = "已有 DNS 操作在进行，请稍候再试。"
            return
        }
        guard isFullPermission else {
            localFeedback = "已拒绝撤销：DNS 撤销需要「完全权限」，当前为「\(currentPermissionLabel)」。"
            return
        }
        guard service.hasBackup(for: target) else {
            localFeedback = "没有可撤销的备份：Lumo 还没有在这个目标上写入过 /etc/resolv.conf。"
            return
        }
        localFeedback = nil
        confirmingRevert = true
    }
}
