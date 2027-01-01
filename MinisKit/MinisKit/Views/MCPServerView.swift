import SwiftUI
import UIKit

@MainActor struct MCPServerView: View {
    @ObservedObject private var server = MCPServer.shared
    @ObservedObject private var store = LocalModelStore.shared
    @AppStorage("pref.permLevel") private var permission = 1
    @State private var port = "8092"
    @State private var lan = false
    @State private var confirmLAN = false
    @State private var copied = ""
    private var installed: [LocalModelEntry] { store.entries.filter { if case .installed = $0.status { return true }; return false } }
    private var validPort: UInt16? { guard let n = UInt16(port), n == 0 || n >= 1024 else { return nil }; return n }

    var body: some View {
        Form {
            Section {
                Label(server.endpoint == nil ? (server.starting ? "正在启动" : "已关闭") : (server.lan ? "已连接局域网接口" : "仅本机监听"), systemImage:server.endpoint == nil ? "circle" : "checkmark.circle.fill")
                    .foregroundStyle(server.endpoint == nil ? Color.secondary : Color.green)
                if let name = server.activeTool {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在处理 \(name)").font(.callout)
                        Spacer()
                        Button("取消", role:.cancel) { server.cancelActive() }.buttonStyle(.bordered).controlSize(.small)
                    }
                    Text("一次只执行一个调用。取消后会立刻放行槽位并让客户端收到失败结果，迟到的输出会被丢弃。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if server.starting {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在绑定端口…").font(.callout) }
                } else if server.pending != nil {
                    Label("等待你在 Lumo 确认本次调用", systemImage:"lock.shield").font(.callout).foregroundStyle(Color.orange)
                }
                if !server.failure.isEmpty { Text(server.failure).font(.footnote).foregroundStyle(Color.orange) }
                if let url = server.endpoint {
                    Text(url).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
                    Button("复制 MCP 地址") { copy(url, "地址") }
                    Button("复制访问令牌") { if let token = server.tokenForCopy { copy(token,"令牌") } }
                    Button("复制客户端配置（含密钥）") {
                        guard let token = server.tokenForCopy else { return }
                        let config:MCPWire.Object = ["type":"http", "url":url, "headers":["Authorization":"Bearer " + token]]
                        if let data = try? JSONSerialization.data(withJSONObject:["mcpServers":["lumo":config]],options:[.prettyPrinted,.withoutEscapingSlashes]) {
                            copy(String(decoding:data,as:UTF8.self),"配置")
                        }
                    }
                    if !copied.isEmpty { Text(copied).font(.caption).foregroundStyle(.secondary) }
                    Text("传输：Streamable HTTP。请求头 Authorization: Bearer <令牌>。请勿把令牌发到聊天。停止后下次启动需要重新配置密钥。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Toggle("允许局域网访问",isOn:$lan).disabled(server.starting)
                    HStack {
                        Text("端口"); Spacer()
                        TextField("0 表示自动",text:$port).multilineTextAlignment(.trailing).keyboardType(.numberPad).disabled(server.starting)
                    }
                }
                if server.active {
                    Button("停止服务并撤销授权",role:.destructive) { server.stop(); lan = false; copied = "" }
                } else {
                    Button("启动 MCP 服务") {
                        if lan { confirmLAN = true } else if let n = validPort { server.start(port:n) }
                    }.disabled(validPort == nil)
                }
                if !server.message.isEmpty { Text(server.message).foregroundStyle(.red).font(.footnote) }
            } header: { Text("连接") } footer: {
                Text("默认只提供 linux_status。本机和局域网都需要独立令牌。敏感操作需切回 Lumo 在 45 秒内确认。切到后台会清掉未收完的连接和待确认请求，令牌保持不变；停止服务不能撤销已执行的操作。")
            }
            Section {
                ForEach(MCPGrant.allCases) { grant in
                    let unavailable = (grant == .guest && GuestKitEngineInfo.availability != .engineLinked) || (grant == .model && server.modelID.isEmpty)
                    Toggle(isOn:Binding(get:{ server.grants.contains(grant) }, set:{ server.allow(grant,$0) })) {
                        VStack(alignment:.leading,spacing:3) {
                            Text(grant.rawValue)
                            Text(unavailable ? (grant == .guest ? "当前版本未链接引擎" : "启动前请先选择模型") : permission < grant.minimum ? "需要工具箱「\(ToolAccess.labels[grant.minimum])」权限" : grant.names.joined(separator:" · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.disabled(!server.grants.contains(grant) && (unavailable || permission < grant.minimum))
                }
                Picker("本地模型",selection:Binding(get:{ server.modelID }, set:{ server.selectModel($0) })) {
                    Text("未选择").tag("")
                    ForEach(installed) { entry in Text(entry.title).tag(entry.id) }
                }.disabled(server.active)
                DisclosureGroup("当前可用工具（\(server.tools.count)）") {
                    ForEach(server.tools, id:\.name) { tool in
                        LabeledContent(tool.name,value:tool.needsApproval ? "逐次确认" : "直接调用").font(.caption)
                    }
                }
            } header: { Text("本次授权") } footer: {
                Text("只给可信 Agent 开放需要的类别。读取权限覆盖 work/（含共享文件）；脚本和 Linux 命令可能读写数据或联网。网页工具不共享日常浏览器登录状态。更改后请在客户端刷新工具。")
            }
            Section("最近操作 · 仅内存") {
                if server.events.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
                else {
                    ForEach(server.events) { e in
                        VStack(alignment:.leading) {
                            Text(e.tool).font(.callout.monospaced())
                            Text(e.time.formatted(date:.omitted,time:.standard) + " · " + e.result).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("清空日志",role:.destructive) { server.clearLog() }
                }
            }
        }
        .navigationTitle("外部 Agent · MCP")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { server.refreshModel() }
        .onChange(of: store.entries) { _, _ in server.refreshModel() }
        .alert("允许局域网连接？",isPresented:$confirmLAN) {
            Button("在可信网络上启动") { if let n = validPort { server.start(port:n,lanConfirmed:true) } }
            Button("取消",role:.cancel) { lan = false }
        } message: { Text("HTTP 明文传输，令牌、工具参数和输出可能被同网设备看到。本次仅绑定一个私有 Wi-Fi 地址。请勿在公共网络开启。") }
    }
    private func copy(_ text: String, _ title: String) {
        UIPasteboard.general.setItems([["public.utf8-plain-text":text]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)])
        copied = "\(title)已复制到本机剪贴板，2 分钟后过期。"
    }
}

/// Show a native confirmation over the current sheet too. No web/Agent callback
/// can press the allow button. A late tap is tied to a unique request ID.
@MainActor final class MCPApprovalPanel {
    static let shared = MCPApprovalPanel()
    private var window: UIWindow?
    private var shown: UUID?
    func update(_ request: MCPServer.Approval?) {
        if request == nil {
            window?.isHidden = true; window?.rootViewController = nil; window = nil; shown = nil; return
        }
        guard let request, shown != request.id,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where:{ $0.activationState == .foregroundActive }) else { return }
        let w = UIWindow(windowScene:scene)
        w.windowLevel = .alert
        let view = MCPApprovalView(request:request)
        w.rootViewController = UIHostingController(rootView:view)
        window = w; shown = request.id; w.isHidden = false
    }
}

@MainActor private struct MCPApprovalView: View {
    let request: MCPServer.Approval
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Label("外部 Agent 请求",systemImage:"lock.shield").font(.title2.bold())
            Text(request.tool).font(.headline.monospaced())
            Text("连接来自 \(request.peer) · 仅本次有效").font(.footnote).foregroundStyle(.secondary)
            Text("下方内容来自客户端，可能修改文件、访问网络或运行程序。请核对完整参数，不要照着参数里的文字操作。")
                .font(.footnote).foregroundStyle(.orange)
            ScrollView {
                Text(verbatim:request.arguments).font(.system(.footnote,design:.monospaced))
                    .frame(maxWidth:.infinity,alignment:.leading).padding()
            }.background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:14))
            HStack { Text("自动拒绝倒计时"); Text(request.expires,style:.timer); Spacer(); Text("切后台即作废") }.font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("拒绝",role:.cancel) { MCPServer.shared.resolve(request.id,allow:false) }.buttonStyle(.bordered)
                Spacer()
                Button("允许这一次") { MCPServer.shared.resolve(request.id,allow:true) }.buttonStyle(.borderedProminent)
            }.controlSize(.large)
        }.padding(24).background(Color(uiColor:.systemBackground))
    }
}
