import SwiftUI

/// 工作台里的「Agent 协作」区：只做本机能做的四件事，全部复用已有能力。
///
/// 1. 手动多设备分享脱敏摘要：生成到临时目录，交给系统分享面板，由用户自己选目标；
/// 2. 限轮与中止：只读显示已有的轮数上限，并在运行中提供与聊天页相同的停止调用；
/// 3. 离线模型与权限诊断：复用 `LumoDeviceCheck` 的只读探测与已有权限档位；
/// 4. MCP 设备工具：只列出当前「已授权且可用」的工具，配置入口按需点开。
///
/// 不联网、不自动发送、不改授权、不启动服务、不连接任何外部设备。
@MainActor
struct LumoAgentCollabSection: View {
    @ObservedObject private var state = AppState.shared
    @ObservedObject private var engine = GGUFEngine.shared
    @ObservedObject private var server = MCPServer.shared
    @ObservedObject private var models = LocalModelStore.shared
    @ObservedObject private var prefs = Prefs.shared
    @AppStorage("pref.permLevel") private var level = 1

    @State private var checks: [LumoDeviceCheck.Item] = []
    @State private var brief: URL?
    @State private var rows = 0
    @State private var notice = ""
    @State private var busy = false

    private var title: String {
        let t = state.conversations.first { $0.id == state.currentID }?.title ?? "Lumo 会话"
        return t.count > 24 ? String(t.prefix(24)) + "…" : t
    }

    @ViewBuilder var body: some View {
        shareSection
        limitSection
        checkSection
        mcpSection
    }

    // MARK: 手动多设备分享脱敏摘要

    private var shareSection: some View {
        Section {
            Button {
                makeBrief()
            } label: {
                Label(busy ? "正在生成摘要…" : "生成本会话脱敏摘要", systemImage: "doc.text.magnifyingglass")
            }
            .disabled(busy || state.messages.isEmpty)
            if let brief {
                ShareLink(item: brief) {
                    Label("用系统分享面板发给另一台设备…", systemImage: "square.and.arrow.up")
                }
                Text("已生成 \(brief.lastPathComponent) · \(rows) 条可见对话。发不发、发给谁，都由你在系统面板里选。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("多设备协作 · 手动分享脱敏摘要")
        } footer: {
            LumoVisualHint("摘要只在本机生成到临时目录：跳过工具结果、附件原文与本地注入消息，逐条脱敏并截断。不会自动发送、不会上传，也不会连接其它设备；另一台设备仍要你自己接收。")
        }
    }

    // MARK: 限轮与中止

    private var limitSection: some View {
        Section {
            LabeledContent("最大工具轮数", value: ToolRounds.label(prefs.maxRounds))
            LabeledContent("当前会话", value: state.isRunningContext ? "正在运行" : "空闲")
            if state.isRunningContext {
                Button(role: .destructive) {
                    ChatEngine.shared.stop(state)
                    notice = "已请求停止当前任务；已经写入的文件不会回滚，也不会被删除。"
                } label: {
                    Label("停止当前任务", systemImage: "stop.circle")
                }
            }
        } header: {
            Text("限轮与中止")
        } footer: {
            LumoVisualHint("轮数上限只读显示，改在「会话与模型」或编程页；停止按钮与聊天页的停止走同一个调用，只停当前会话，不改权限、不删记录。")
        }
    }

    // MARK: 离线模型与权限诊断

    private var checkSection: some View {
        Section {
            ForEach(checks) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.title).font(.subheadline).foregroundStyle(.primary)
                        Spacer(minLength: 6)
                        Text(item.value).font(.footnote.monospaced()).foregroundStyle(.primary)
                            .multilineTextAlignment(.trailing)
                    }
                    Text(item.detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(LumoAgentCollab.policyLines(level: level, rounds: prefs.maxRounds)) { line in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.title).font(.subheadline).foregroundStyle(.primary)
                        Spacer(minLength: 6)
                        Text(line.value).font(.footnote).foregroundStyle(.primary).multilineTextAlignment(.trailing)
                    }
                    Text(line.detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            NavigationLink("权限与运行环境") { ExecutionEnvironmentView() }
        } header: {
            Text("离线模型与权限诊断（只读）")
        } footer: {
            LumoVisualHint("推理引擎是否链接或运行、MCP 是否打开（不读口令）、模型目录里有没有 GGUF，都来自已有的只读探测；这里不会载入模型，也不会替你打开服务。")
        }
    }

    // MARK: MCP 设备工具（只读）

    private var mcpSection: some View {
        Section {
            ForEach(LumoAgentCollab.toolLines(server.tools.map(\.name))) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(line.title).font(.subheadline).foregroundStyle(.primary)
                    Spacer(minLength: 6)
                    Text(line.value).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            if server.tools.isEmpty {
                Text("当前没有已授权可用的 MCP 工具；需要时自己到 MCP 服务端页逐项授权。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            NavigationLink("MCP 服务端（自己授予或收回设备工具）") { MCPServerView() }
            NavigationLink("外部设备 MCP（手动发现、逐次审批）") { LumoRemoteMCPView() }
        } header: {
            Text("MCP 设备工具（只读）")
        } footer: {
            LumoVisualHint("只显示当前已授权且可用的工具；这一页不改授权、不启动服务。外部设备要你自己填地址、手动发现并逐个批准；Mac 镜像、ESP32/HID 这类外设方案本机没有实现，也不会显示成已连接。")
        }
    }

    // MARK: 动作

    /// 生成摘要在后台线程完成；主线程只接结果。
    private func makeBrief() {
        guard !busy else { return }
        let messages = state.messages
        let name = title
        busy = true
        notice = ""
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) { () -> (URL, Int) in
                    let url = try LumoAgentBrief.write(title: name, messages: messages)
                    return (url, LumoAgentBrief.rows(messages).count)
                }.value
                brief = result.0
                rows = result.1
            } catch {
                brief = nil
                rows = 0
                notice = "当前没有可分享的可见对话，或临时文件写入失败。"
            }
        }
    }

    private func refresh() {
        checks = LumoDeviceCheck.items(engine: engine, server: server, store: models)
        server.refreshModel()
    }
}
