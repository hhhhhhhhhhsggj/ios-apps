import SwiftUI

@MainActor struct LocalModelAPISheet: View {
    @ObservedObject private var store = LocalModelStore.shared
    @ObservedObject private var api = LocalModelAPI.shared
    @State private var selected = ""
    @State private var port = 0
    @State private var busy = false
    @State private var error = ""
    @State private var allowLAN = false
    @State private var confirmLAN = false

    private var installed: [LocalModelEntry] { store.entries.filter { if case .installed = $0.status { return true }; return false } }
    var body: some View {
        NavigationStack {
            Form {
                Section("服务状态") {
                    LabeledContent("监听范围", value: api.scope == .lan ? "局域网（令牌保护）" : "仅本机回环 · 127.0.0.1")
                    LabeledContent("服务", value:api.port == nil ? "已停止" : "运行中")
                    if let url = api.baseURL {
                        LabeledContent("API Base URL", value:url).textSelection(.enabled)
                        Text(api.scope == .lan ? "局域网模式：其它设备必须在 Authorization 中发送 Bearer 令牌；当前使用明文 HTTP，请只在可信 Wi‑Fi 开启。" : "其它本机 AI 客户端：模型填 lumo-local。")
                            .font(.footnote).foregroundStyle(api.scope == .lan ? .orange : .secondary)
                        if api.scope == .lan, !api.token.isEmpty {
                            Text("访问令牌：\(api.token)").font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            Button("复制访问令牌") { UIPasteboard.general.string = api.token }
                        }
                        Button("复制 Base URL") { UIPasteboard.general.string = url }
                    } else {
                        Text("服务默认关闭。只有你选好已下载模型并点击启动后，才开始占用内存与监听本机端口。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("模型与端口") {
                    Toggle("允许局域网访问", isOn: $allowLAN)
                        .disabled(api.port != nil || busy)
                    if allowLAN {
                        Text("同一 Wi‑Fi 下其它设备可以调用。HTTP 未加密，启动时会生成一次性令牌；停止后令牌立即失效。")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if installed.isEmpty {
                        Text("还没有已安装 GGUF 模型，请先下载或导入。")
                    } else {
                        Picker("本地模型",selection:$selected) {
                            ForEach(installed) { e in Text(e.title).tag(e.id) }
                        }
                    }
                    Stepper("端口：\(port == 0 ? "自动" : String(port))",value:$port,in:0...65535)
                    Text("POST /v1/chat/completions · GET /v1/models · 仅单请求生成 · 无云端转发 · 不执行工具调用。切换模型或修改端口需停止后重启。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    if api.port == nil {
                        Button(busy ? "正在启动…" : "启动") {
                            if allowLAN { confirmLAN = true } else { Task { await start() } }
                        }
                            .disabled(busy || installed.isEmpty || installed.first(where:{$0.id==selected}) == nil)
                    } else {
                        Button("停止",role:.destructive) { api.stop() }
                    }
                    if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled) }
                }
            }.navigationTitle("本地模型 API").navigationBarTitleDisplayMode(.inline)
                .onAppear { if selected.isEmpty { selected = installed.first?.id ?? "" } }
                .alert("启用局域网监听？", isPresented: $confirmLAN) {
                    Button("启用局域网") { Task { await start() } }
                    Button("取消", role: .cancel) { allowLAN = false }
                } message: {
                    Text("同一 Wi‑Fi 下的其它设备可调用本机模型；HTTP 明文传输，令牌可能被同网设备看到，只在可信网络使用。")
                }
        }
    }
    private func start() async {
        guard let entry = installed.first(where:{$0.id==selected}), let url = store.fileURL(for:entry.id) else { error="模型文件不存在或未通过校验";return }
        busy=true;error="";defer{busy=false}
        do {
            let actual = try await api.start(model: url, requestedPort: UInt16(port), scope: allowLAN ? .lan : .loopback)
            error = allowLAN ? "已监听局域网端口 \(actual)，请使用页面显示的 Bearer 令牌" : "已监听 127.0.0.1:\(actual)"
        }
        catch { self.error=error.localizedDescription }
    }
}
