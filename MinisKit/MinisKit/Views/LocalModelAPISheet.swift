import SwiftUI

@MainActor struct LocalModelAPISheet: View {
    @ObservedObject private var store = LocalModelStore.shared
    @ObservedObject private var api = LocalModelAPI.shared
    @State private var selected = ""
    @State private var port = 0
    @State private var busy = false
    @State private var error = ""

    private var installed: [LocalModelEntry] { store.entries.filter { if case .installed = $0.status { return true }; return false } }
    var body: some View {
        NavigationStack {
            Form {
                Section("服务状态") {
                    LabeledContent("监听范围", value:"仅本机回环 · 127.0.0.1")
                    LabeledContent("服务", value:api.port == nil ? "已停止" : "运行中")
                    if let url = api.baseURL {
                        LabeledContent("API Base URL", value:url).textSelection(.enabled)
                        Text("其它本机 AI 客户端：模型填 lumo-local；如需 API Key 验证，可使用独立客户端设置的任意本地密钥（Lumo 不存储或转发该密钥）。远程 LAN/VPN 设备无法访问此回环地址。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("复制 Base URL") { UIPasteboard.general.string = url }
                    } else {
                        Text("服务默认关闭。只有你选好已下载模型并点击启动后，才开始占用内存与监听本机端口。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("模型与端口") {
                    if installed.isEmpty {
                        Text("还没有已安装 GGUF 模型，请先下载或导入。")
                    } else {
                        Picker("本地模型",selection:$selected) {
                            ForEach(installed) { e in Text(e.displayName).tag(e.id) }
                        }
                    }
                    Stepper("端口：\(port == 0 ? "自动" : String(port))",value:$port,in:0...65535)
                    Text("POST /v1/chat/completions · GET /v1/models · 仅单请求生成 · 无云端转发 · 不执行工具调用。切换模型或修改端口需停止后重启。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    if api.port == nil {
                        Button(busy ? "正在启动…" : "启动") { Task { await start() } }
                            .disabled(busy || installed.isEmpty || installed.first(where:{$0.id==selected}) == nil)
                    } else {
                        Button("停止",role:.destructive) { api.stop() }
                    }
                    if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled) }
                }
            }.navigationTitle("本地模型 API").navigationBarTitleDisplayMode(.inline)
                .onAppear { if selected.isEmpty { selected = installed.first?.id ?? "" } }
        }
    }
    private func start() async {
        guard let entry = installed.first(where:{$0.id==selected}), let url = store.fileURL(for:entry.id) else { error="模型文件不存在或未通过校验";return }
        busy=true;error="";defer{busy=false}
        do { let actual=try await api.start(model:url,requestedPort:UInt16(port));error="已监听 127.0.0.1:\(actual)" }
        catch { self.error=error.localizedDescription }
    }
}
