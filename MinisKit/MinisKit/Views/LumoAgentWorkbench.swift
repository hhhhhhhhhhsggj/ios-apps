import SwiftUI
import AppIntents

/// Built only after opening the workbench. Never mount a heavy destination during chat launch.
@MainActor struct LumoAgentWorkbenchLinks: View {
    @AppStorage("lumo.agent.localOnly.v1") private var local = false
    var body: some View {
        Section("工作流") {
            NavigationLink { LumoTaskBoardView() } label: { Label("本机任务与报告",systemImage:"checklist") }
            NavigationLink { LumoHandoffRoomView() } label: { Label("共享话题与版本对比",systemImage:"person.2") }
            NavigationLink { LumoAgentPreferences() } label: {
                LabeledContent { Text(local ? "仅本机" : "标准") } label:{Label("Agent 运行边界",systemImage:"shield.lefthalf.filled")}
            }
            NavigationLink { LumoCapabilityView() } label: { Label("设备与工具能力",systemImage:"rectangle.connected.to.line.below") }
        }
    }
}

@MainActor struct LumoAgentPreferences: View {
    @ObservedObject private var app = AppState.shared
    @ObservedObject private var pool = SubAgentPool.shared
    @ObservedObject private var mcp = MCPServer.shared
    @AppStorage("lumo.agent.localOnly.v1") private var local = false
    @AppStorage("lumo.agent.protectEffects.v1") private var protect = true
    @State private var confirm = false
    @State private var market = false
    @State private var notice = ""
    private var locked: Bool {
        app.isRunningContext || mcp.activeTool != nil || AskBus.shared.pending != nil ||
        pool.tasks.contains { $0.state == .queued || $0.state == .running }
    }
    private var usable: Bool {
        guard let provider = app.current, provider.kind == .localGGUF, provider.localModelID != nil else {return false}
        return !app.isGroupConversation
    }
    var body: some View {
        Form {
            localSection
            protectionSection
            Section("当前限制") {
                LabeledContent("当前模型",value:app.current?.name ?? "未选择")
                LabeledContent("本机只读白名单",value:"\(LumoAgentPolicy.localTools.count) 项")
                if locked { Text("当前有任务或审批，请结束后再调整。") }
                if !notice.isEmpty {Text(notice).foregroundStyle(.secondary)}
            }
        }.navigationTitle("Agent 运行边界").navigationBarTitleDisplayMode(.inline)
         .sheet(isPresented:$market) { LocalModelHub() }
         .alert("关闭额外的敏感操作保护？",isPresented:$confirm) {
            Button("取消",role:.cancel) {}
            Button("关闭额外保护",role:.destructive) { if !locked { protect=false } }
         } message:{Text("关闭后遵循工具自身权限及原有审批设置；不会提升权限。")}
    }
    private var localSection: some View {
        Section {
            Toggle("本机 Agent 模式",isOn:Binding(get:{local},set:{ value in
                guard !locked else {return}
                if value { LumoRemoteMCPStore.shared.cancelActiveHandshakes() }
                local=value
                notice = value ? "已阻止新的云模型与远端工具请求。" : "已恢复常规模型和工具策略。"
            })).disabled(locked)
            if local && !usable {Text("未选择本地模型或当前为群聊。请在普通对话使用本地 GGUF。")}
            Button("选择本地模型") {market=true}.disabled(locked)
        } header:{Text("模型与工具")} footer:{
            Text("仅允许本地 GGUF 推理与限定的只读工具。不回退云模型，不调用 Linux、网络工具、脚本或远端 MCP，群聊暂停。不是整机断网：手动浏览、下载、系统同步和已启动的服务仍独立运行。无法撤回已发请求。")
        }
    }
    private var protectionSection: some View {
        Section {
            Toggle("敏感操作逐次确认",isOn:Binding(get:{protect},set:{value in
                if value {protect=true} else {confirm=true}
            })).disabled(locked)
        } header:{Text("额外保护")} footer:{
            Text("删除、替换、外发、剪贴板写入、系统写入、网页点击与输入等内置操作须再次确认。不会判断任意脚本的含义；支付等操作请本人完成。")
        }
    }
}

@available(iOS 17.0, *)
struct LumoQuickActions: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent:LumoWorkPlanIntent(), phrases:["打开 \(.applicationName) 工作台", "把任务带进 \(.applicationName)"],shortTitle:"打开任务工作台",systemImageName:"checklist")
    }
}
