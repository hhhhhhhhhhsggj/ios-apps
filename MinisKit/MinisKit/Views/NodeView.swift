import SwiftUI

/// Node 运行时：跑 Documents/node/main.js
@MainActor
struct NodeView: View {
    @ObservedObject private var node = NodeRunner.shared
    @ObservedObject private var dsh = DSHBridge.shared
    @State private var out = ""

    var body: some View {
        List {
            Section {
                HStack {
                    Text("状态")
                    Spacer()
                    Text(node.running ? "运行中" : "空闲")
                        .foregroundStyle(node.running ? .green : .secondary)
                }
                if let e = node.lastError {
                    Text(e).font(.footnote).foregroundStyle(.orange)
                }
            } header: {
                Text("Node.js")
            } footer: {
                Text("内置 NodeMobile（Node 18）。脚本在 Documents/node/main.js，可在「文件」App 里改。")
            }

            Section {
                Button {
                    node.start()
                } label: {
                    Label(node.executing ? "运行中…" : "运行 main.js",
                          systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(node.executing)
                Text("脚本状态：\(node.mainState)").font(.caption).foregroundStyle(.secondary)

                Button {
                    out = node.outputText()
                } label: {
                    Label("查看输出", systemImage: "doc.text")
                }
            }

            Section {
                HStack {
                    Text("DSH 插件宿主")
                    Spacer()
                    Text(dsh.running ? "运行中" : "未启动")
                        .foregroundStyle(dsh.running ? .green : .secondary)
                }
                HStack {
                    Text("已注册工具")
                    Spacer()
                    Text(dsh.toolNames.isEmpty
                         ? "0（把插件放进 dsh/plugins）"
                         : "\(dsh.toolNames.count) 个")
                        .foregroundStyle(.secondary)
                }
                Button {
                    dsh.start()
                } label: {
                    Label("启动 DSH 插件宿主", systemImage: "play.circle")
                }
                .disabled(dsh.running)
            } header: {
                Text("DSH 插件")
            } footer: {
                Text("把 DSH 插件的 npm 包解压到 Documents/dsh/plugins/<名字>/（含 index.js）。启动后它们注册的工具会以 dsh_ 前缀出现在对话工具里。")
            }

            Section {
                Text(out.isEmpty ? "（点「查看输出」）" : out)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
            } header: {
                Text("输出")
            }
        }
        .navigationTitle("Node 运行时")
        .navigationBarTitleDisplayMode(.inline)
    }
}
