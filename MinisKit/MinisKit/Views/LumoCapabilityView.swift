import SwiftUI

/// Lists the last explicitly discovered catalog, not reachability, hardware or agent claims.
@MainActor struct LumoCapabilityView: View {
    @ObservedObject private var remote = LumoRemoteMCPStore.shared
    @ObservedObject private var local = MCPServer.shared
    @ObservedObject private var state = AppState.shared
    @AppStorage("lumo.agent.localOnly.v1") private var localOnly = false
    @State private var query = ""
    @State private var selection: UUID?
    var body: some View {
        List {
            service
            Section {
                NavigationLink("管理外部服务器") {LumoRemoteMCPView()}
                NavigationLink("按当前对话选择服务器") {LumoRemoteMCPView(conversation:state.currentID)}
                if remote.servers.isEmpty {Text("还没有配置。手动添加可用的 Streamable HTTP 服务后再检查。")}
                ForEach(remote.servers) { item in server(item) }
            } header: { Text("远端设备与能力") } footer: {
                Text("按服务器分组展示上一次成功握手的声明，不代表持续在线。相同工具名不跨设备混用。这里只查清单，不执行工具。")
            }
            Section("使用边界") {
                NavigationLink("从相册核对画面") {LumoVisualCheckView()}
                NavigationLink("内置浏览器与手动接管") {BrowserView()}
                Text("Mac 镜像和外接输入设备需要各自的硬件与配套服务。这里不提供系统级读屏、跨应用输入或远程控制功能。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("设备与工具能力").navigationBarTitleDisplayMode(.inline)
        .searchable(text:$query,prompt:"按名称查已发现的工具")
    }
    private var service: some View {
        Section {
            NavigationLink("本机 MCP 服务") {MCPServerView()}
            LabeledContent("监听",value:local.endpoint == nil ? "未就绪" : "运行中")
            if local.endpoint != nil {
                LabeledContent("可用工具",value:String(local.tools.count))
                Text("GET /schema   ·   GET /skill").font(.callout.monospaced()).textSelection(.enabled)
            }
        } header:{Text("本机说明接口")} footer:{
            Text("同 MCP 服务端口，均须携带同一 Bearer 凭据，应用前台且已解锁时可读取。返回经过授权过滤的清单，不返回凭据或文件内容。")
        }
    }
    @ViewBuilder private func server(_ s: LumoRemoteMCPServer) -> some View {
        let names = remote.tools[s.id] ?? []
        let items = names.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        VStack(alignment:.leading,spacing:6) {
            Text(verbatim:s.name).font(.body.weight(.semibold))
            Text(status(s)).font(.footnote).foregroundStyle(.secondary)
            if s.enabled && remote.isSelected(server:s.id,conversation:state.currentID) {Text("本会话已选 · 调用仍需确认").font(.caption)}
            if remote.isHandshaking(s.id) {
                Button("取消检查") {remote.cancelHandshake(s.id)}.buttonStyle(.borderless)
            } else {
                Button(localOnly ? "本机模式已禁用联网" : "手动握手并检查") {remote.handshake(s.id)}
                    .buttonStyle(.borderless).disabled(localOnly || !s.enabled)
            }
        }
        if s.enabled && !names.isEmpty {
            DisclosureGroup("匹配工具 \(items.count) / \(names.count)",isExpanded:Binding(get:{selection == s.id}, set:{selection = $0 ? s.id : nil})) {
                ForEach(items) { entry in
                    VStack(alignment:.leading) {
                        Text(verbatim:entry.name).font(.body.monospaced())
                        Text(verbatim:entry.required.isEmpty ? "无必填参数" : "必填："+entry.required.joined(separator:"、")).font(.caption)
                    }
                }
            }
        }
    }
    private func status(_ s:LumoRemoteMCPServer) -> String {
        guard s.enabled else {return "已停用"}
        switch remote.phases[s.id] ?? .idle {
        case .idle: return "尚未检查"
        case .running: return "正在获取能力…"
        case .ready(let version,_): return "上次握手成功 · 协议 \(version)"
        case .failed(let note): return "未通过："+String(note.prefix(120))
        }
    }
}
