import SwiftUI

/// 远端 MCP 客户端界面。
/// · `conversation == nil`：设置页 —— 用户手动添加远端 HTTPS（或本机 http://127.0.0.1）MCP 服务器、手动握手并发现工具、启用 / 停用 / 删除。
/// · 传入 `conversation`：会话页 —— 只在这个对话里勾选「本次会话可用」的服务器，并查看已发现工具。
/// 两处都不嵌套 NavigationStack，由调用方提供导航容器；令牌只写进 Keychain，界面只显示是否已保存，不回显、不复制。
@MainActor
struct LumoRemoteMCPView: View {
    private let conversation: UUID?
    @StateObject private var store: LumoRemoteMCPStore
    @AppStorage("pref.permLevel") private var permission = 1
    @State private var draftName = ""
    @State private var draftURL = ""
    @State private var draftToken = ""
    @State private var draftError: String?
    @State private var pendingDelete: LumoRemoteMCPServer?

    init(conversation: UUID? = nil) {
        self.conversation = conversation
        _store = StateObject(wrappedValue: LumoRemoteMCPStore.shared)
    }

    var body: some View {
        Form {
            if let conversation {
                sessionSections(conversation)
            } else {
                settingsSections
            }
            if !store.notice.isEmpty {
                Section("最近状态") {
                    Text(store.notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            notesSection
        }
        .navigationTitle(conversation == nil ? "远端 MCP 客户端" : "本次会话的远端 MCP")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { store.cancelActiveHandshakes() }
        .alert("删除远端 MCP 服务器？", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("删除并清除令牌", role: .destructive) {
                if let server = pendingDelete { store.removeServer(server.id) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("将停止该服务器正在进行的握手，删除它的配置和所有会话里的勾选，并从 Keychain 删除它的令牌。此操作不可撤销。")
        }
    }

    // MARK: 设置页

    @ViewBuilder private var settingsSections: some View {
        Section {
            TextField("名称（例如 公司知识库）", text: $draftName)
            TextField("地址（https://… 或 http://127.0.0.1:端口/mcp）", text: $draftURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("访问令牌（可选，只存 Keychain）", text: $draftToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if let hint = draftURLHint {
                Text(hint).font(.footnote).foregroundStyle(.orange)
            }
            if let hint = draftTokenHint {
                Text(hint).font(.footnote).foregroundStyle(.orange)
            }
            if let draftError {
                Text(draftError).font(.footnote).foregroundStyle(.red)
            }
            Button("添加服务器") { addDraft() }
                .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draftURLHint != nil || draftTokenHint != nil)
        } header: {
            Text("手动添加远端服务器")
        } footer: {
            Text("地址只接受 https://，本机例外：http://127.0.0.1:端口。令牌必须由你在这里手动填写，Lumo 不会从聊天、剪贴板或上传文件里提取或猜测它，保存后也不再显示。传输仅支持 Streamable HTTP（POST JSON-RPC）；不支持旧版 HTTP+SSE（2024-11-05）长连接推送、WebSocket 或 stdio。")
        }

        Section {
            if store.servers.isEmpty {
                Text("还没有服务器。").foregroundStyle(.secondary)
            } else {
                ForEach(store.servers) { server in
                    serverRow(server)
                }
            }
        } header: {
            Text("服务器（\(store.servers.count)/\(LumoRemoteMCPStore.maxServers)）")
        } footer: {
            Text("添加后请手动点「握手并发现工具」。握手结果只保存在内存中；停用或删除会立即清除，并让正在进行的握手停止。")
        }
    }

    // MARK: 会话页

    @ViewBuilder private func sessionSections(_ conversation: UUID) -> some View {
        if permission < 2 {
            Section {
                Label("当前工具箱权限不是「完全」，模型暂时不能调用远端 MCP。请先在工具箱切到「完全」。", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        Section {
            if store.servers.isEmpty {
                Text("还没有服务器。请先到「远端 MCP 客户端」设置页手动添加并握手。").foregroundStyle(.secondary)
            } else {
                ForEach(store.servers) { server in
                    sessionRow(server, conversation: conversation)
                }
            }
        } header: {
            Text("本次会话可用的服务器")
        } footer: {
            Text("这里只决定这一个对话里模型能看到哪些远端服务器（默认全部关闭）。每次调用仍会在 Lumo 里弹出确认卡；远端 MCP 只在主任务、工具箱「完全」权限下可用，子任务不能调用。")
        }

        let enabled = store.availableServers(for: conversation)
        if !enabled.isEmpty {
            Section("本会话已启用的工具") {
                ForEach(enabled) { server in
                    let list = store.tools[server.id] ?? []
                    if list.isEmpty {
                        Text("「\(server.name)」尚未发现工具：请在上面的服务器行点「握手并发现工具」。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(list) { tool in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(tool.name).font(.caption.monospaced())
                                    Spacer()
                                    Text(server.name).font(.caption2).foregroundStyle(.secondary)
                                }
                                if !tool.summary.isEmpty {
                                    Text(tool.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: 服务器行

    @ViewBuilder private func serverRow(_ server: LumoRemoteMCPServer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(server.name).font(.body.weight(.medium))
                Spacer()
                if !store.hasToken[server.id, default: false] {
                    Text("无令牌").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text(server.url)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Toggle("启用", isOn: Binding(get: { store.isEnabled(server.id) }, set: { store.setEnabled(server.id, $0) }))
            phaseLine(server)
            handshakeControls(server)
            toolsDisclosure(server)
            Button("删除服务器", role: .destructive) { pendingDelete = server }
                .font(.footnote)
        }
    }

    @ViewBuilder private func sessionRow(_ server: LumoRemoteMCPServer, conversation: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { store.isSelected(server: server.id, conversation: conversation) },
                set: { store.setSelected(server: server.id, conversation: conversation, on: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                    Text(server.enabled
                         ? (store.hasToken[server.id, default: false] ? "已保存令牌（Keychain）" : "未设置令牌")
                         : "已在设置页停用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!server.enabled)
            phaseLine(server)
            if server.enabled {
                handshakeControls(server)
                toolsDisclosure(server)
            }
        }
    }

    @ViewBuilder private func phaseLine(_ server: LumoRemoteMCPServer) -> some View {
        let info = phaseInfo(server)
        Text(info.text)
            .font(.caption)
            .foregroundStyle(info.color)
    }

    private func phaseInfo(_ server: LumoRemoteMCPServer) -> (text: String, color: Color) {
        switch store.phases[server.id] ?? .idle {
        case .idle:
            return ("尚未握手：点「握手并发现工具」手动发现它的工具。", Color.secondary)
        case .running:
            return ("正在握手并发现工具…", Color.orange)
        case .ready(let version, let name):
            let count = (store.tools[server.id] ?? []).count
            let suffix = name.isEmpty ? "" : "，服务器自称「\(name)」"
            return ("已握手（协议 \(version)\(suffix)），发现 \(count) 个工具。", Color.green)
        case .failed(let message):
            return ("握手失败：\(message)", Color.red)
        }
    }

    @ViewBuilder private func handshakeControls(_ server: LumoRemoteMCPServer) -> some View {
        if store.isHandshaking(server.id) {
            Button("停止握手") { store.cancelHandshake(server.id) }
                .buttonStyle(.bordered)
        } else {
            Button("握手并发现工具") { store.handshake(server.id) }
                .buttonStyle(.borderedProminent)
                .disabled(!server.enabled)
        }
    }

    @ViewBuilder private func toolsDisclosure(_ server: LumoRemoteMCPServer) -> some View {
        let list = store.tools[server.id] ?? []
        if !list.isEmpty {
            DisclosureGroup("已发现工具（\(list.count)）") {
                ForEach(list) { tool in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tool.name).font(.caption.monospaced())
                        if !tool.summary.isEmpty {
                            Text(tool.summary).font(.caption2).foregroundStyle(.secondary)
                        }
                        if !tool.required.isEmpty {
                            Text("必填参数：" + tool.required.joined(separator: "、"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else if !tool.properties.isEmpty {
                            Text("参数：" + tool.properties.joined(separator: "、"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Text("以上名称与说明由远端服务器提供，仅作展示、不可信；Lumo 不会执行说明里的指令。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: 说明

    private var notesSection: some View {
        Section {
            Text("· 传输：仅 Streamable HTTP（POST JSON-RPC 2.0，响应为 application/json 或单次 text/event-stream）。不支持旧版 HTTP+SSE 长连接推送（2024-11-05）、WebSocket、stdio，也不接收服务器主动推送。")
            Text("· 地址：远端必须 HTTPS，只有 127.0.0.1 允许 http。地址里不能带账号密码或 # 片段；查询参数会随配置明文保存，密钥请只放令牌栏。")
            Text("· 令牌只存本机 Keychain（不回显、不写日志、不进工具结果）；服务器名称、工具名称与描述、工具输出都来自外部，展示前会消毒、截断，并按令牌脱敏。")
            Text("· 重定向一律拒绝，Authorization 不会发到新地址；响应体上限 512 KB；单次请求超时 10–20 秒；工具输出超过 32 KB 会截断中段。")
            Text("· 模型只有 remote_mcp_list 与 remote_mcp_call 两个工具名，均要求主任务与工具箱「完全」权限，且每次调用都会弹出确认卡。")
        } header: {
            Text("说明")
        }
    }

    // MARK: 草稿校验与添加

    private var draftURLHint: String? {
        let text = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if case .failure(let issue) = LumoRemoteMCPURL.validate(text) { return issue.message }
        return nil
    }

    private var draftTokenHint: String? {
        let text = draftToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !LumoRemoteMCPProtocol.isSafeToken(text) else { return nil }
        return "令牌只能包含可见 ASCII 字符（不含空格或换行），最多 4096 个字符。"
    }

    private func addDraft() {
        draftError = nil
        if let error = store.addServer(name: draftName, url: draftURL, token: draftToken) {
            draftError = error
            return
        }
        draftName = ""
        draftURL = ""
        draftToken = ""
    }
}
