import SwiftUI

/// 连点版本号 7 次解锁。这里都是会影响行为的开关，出问题先关掉。
@MainActor
struct DeveloperView: View {
    @AppStorage("dev.noStream")       private var noStream = false
    @AppStorage("dev.noTools")        private var noTools = false
    @AppStorage("dev.alwaysCompact")  private var alwaysCompact = false
    @AppStorage("dev.singleRound")    private var singleRound = false
    @AppStorage("dev.temp")           private var temp = -1.0
    @AppStorage("dev.maxTokens")      private var maxTokens = 0
    @AppStorage("dev.systemOverride") private var systemOverride = ""
    @AppStorage("dev.showRaw")        private var showRaw = false
    @AppStorage("dev.lockWallpaper")  private var lockWallpaper = false
    @AppStorage("dev.noMarkdown")     private var noMarkdown = false
    @AppStorage("dev.noImage")        private var noImage = false
    @AppStorage("dev.showCount")      private var showCount = false
    @AppStorage("dev.noAnim")         private var noAnim = false
    @AppStorage("dev.appearance")     private var appearance = 0
    @AppStorage("dev.timeout")        private var timeout = 300
    @AppStorage("dev.maxRounds")      private var maxRounds = 0
    @AppStorage("dev.simulateError")  private var simulateError = false
    @AppStorage("dev.logRequests")    private var logRequests = false
    @AppStorage("dev.editMode")        private var editMode = false
    @AppStorage("dev.glass")           private var glass = 0

    @State private var confirmReset = false
    @State private var confirmKeychain = false
    @State private var msg = ""

    var body: some View {
        List {
            Section {
                Toggle("禁用 Markdown 渲染", isOn: $noMarkdown)
                Toggle("禁用图片发送", isOn: $noImage)
                Toggle("显示每条字数", isOn: $showCount)
                Toggle("关闭壁纸动画", isOn: $noAnim)
                Toggle("记录完整请求", isOn: $logRequests)
            } header: {
                Text("渲染与网络")
            } footer: {
                Text("排查「看起来不对」的问题：关掉 Markdown 看原文，关掉动画测性能。")
            }

            Section {
                Picker("强制外观", selection: $appearance) {
                    Text("跟随系统").tag(0)
                    Text("浅色").tag(1)
                    Text("深色").tag(2)
                }

                HStack {
                    Text("请求超时")
                    Spacer()
                    Text("\(timeout) 秒")
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { Double(timeout) },
                    set: { timeout = Int($0) }
                ), in: 30...600, step: 30)

                HStack {
                    Text("最大工具轮数")
                    Spacer()
                    TextField("默认 8", value: $maxRounds, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                }
            } header: {
                Text("运行时")
            } footer: {
                Text("改这里会立刻生效；填 0 表示用默认值。")
            }

            Section {
                Toggle("模拟请求失败", isOn: $simulateError)
                Button(role: .destructive) {
                    AppState.shared.wipeAllConversations()
                    msg = "已清空全部对话"
                } label: {
                    Label("清空全部对话", systemImage: "trash")
                }
            } header: {
                Text("危险")
            } footer: {
                Text("模拟失败用来验证错误提示；清空对话不可恢复。")
            }

            Section {
                Picker("桌面玻璃质感（Material 主题）", selection: $glass) {
                    Text("液态玻璃").tag(0)
                    Text("磨砂玻璃").tag(1)
                    Text("纯净（无玻璃）").tag(2)
                }
            } header: {
                Text("玻璃质感测试")
            } footer: {
                Text("液态玻璃：高光 + 折射光晕 + 半透明；磨砂玻璃：高斯模糊毛玻璃。切换后到 Material 主题桌面查看。")
            }

            Section {
                Toggle("编辑模式（AI 可改聊天界面）", isOn: $editMode)
                    .onChange(of: editMode) { _, on in
                        if on {
                            CreativeSession.shared.installTemplateIfNeeded()
                            msg = "编辑模式已开：对话页改为 creative/index.html 自定义界面；AI 可用 fs_write 写 creative/xxx。关闭后恢复原生聊天界面。"
                        } else {
                            msg = "编辑模式已关：恢复原生聊天界面，自定义文件保留在 creative/backup。"
                        }
                    }
            } header: {
                Text("编辑模式")
            } footer: {
                Text("打开后，对话页由 Documents/creative/index.html 渲染（重启后仍是它，原界面已自动备份到 creative/backup）。AI 可通过 fs_write 直接修改 creative/ 下的 html/css/js，改完立即刷新。")
            }

            Section {
                Toggle("禁用流式输出", isOn: $noStream)
                Toggle("禁用工具调用", isOn: $noTools)
                Toggle("每轮强制压缩上下文", isOn: $alwaysCompact)
                Toggle("只跑一轮工具", isOn: $singleRound)
                Toggle("记录原始请求", isOn: $showRaw)
            } header: {
                Text("请求")
            } footer: {
                Text("出问题时用这些开关定位：模型不听话就关工具，卡住就关流式。日常别开。")
            }

            Section {
                HStack {
                    Text("温度覆盖")
                    Spacer()
                    Text(temp < 0 ? "不覆盖" : String(format: "%.1f", temp))
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Slider(value: $temp, in: -1...2, step: 0.1)
                Button("清除覆盖") { temp = -1 }

                HStack {
                    Text("最大输出")
                    Spacer()
                    TextField("不限制", value: $maxTokens, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }
            } header: {
                Text("参数覆盖")
            } footer: {
                Text("对所有模型生效，优先级高于单个 Provider 的设置。")
            }

            Section {
                TextEditor(text: $systemOverride)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 100)
                    .overlay(alignment: .topLeading) {
                        if systemOverride.isEmpty {
                            Text("留空使用内置提示词")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
            } header: {
                Text("系统提示词覆盖")
            } footer: {
                Text("改这里会直接影响模型行为。想恢复就清空。")
            }

            Section {
                Button {
                    Task { await exportDiagnostics() }
                } label: {
                    Label("导出诊断信息", systemImage: "square.and.arrow.up")
                }

                NavigationLink {
                    CreativePage()
                } label: {
                    Label("创造模式（改对话界面源码）", systemImage: "paintbrush")
                }

                NavigationLink {
                    ScriptsView()
                } label: {
                    Label("脚本（scripts/ 文件夹）", systemImage: "chevron.left.forwardslash.chevron.right")
                }

                Button(role: .destructive) {
                    confirmKeychain = true
                } label: {
                    Label("清空钥匙串里的所有密钥", systemImage: "key.slash")
                }

                Button(role: .destructive) {
                    confirmReset = true
                } label: {
                    Label("重置全部设置", systemImage: "arrow.counterclockwise")
                }
            } header: {
                Text("数据")
            } footer: {
                if !msg.isEmpty { Text(msg) }
            }
        }
        .navigationTitle("开发者选项")
        .navigationBarTitleDisplayMode(.inline)
        .alert("清空所有 API Key？", isPresented: $confirmKeychain) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                for p in AppState.shared.providers {
                    Keychain.delete(p.keyRef)
                }
                msg = "已清空，需要重新填密钥"
            }
        } message: {
            Text("每个 Provider 的密钥都会删除，对话不受影响。")
        }
        .alert("重置全部设置？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("重置", role: .destructive) {
                noStream = false
                noTools = false
                alwaysCompact = false
                singleRound = false
                temp = -1
                maxTokens = 0
                systemOverride = ""
                showRaw = false
                UserDefaults.standard.removeObject(forKey: "pref.ctxTokens")
                UserDefaults.standard.removeObject(forKey: "pref.maxRounds")
                msg = "已恢复默认"
            }
        } message: {
            Text("只重置开关和参数，不动对话和密钥。")
        }
    }

    private func exportDiagnostics() async {
        let st = AppState.shared
        let info = """
        # Lumo 诊断
        版本: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
        构建: \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")
        系统: \(ProcessInfo.processInfo.operatingSystemVersionString)
        Provider 数: \(st.providers.count)
        当前模型: \(st.current?.model ?? "无")
        对话数: \(st.conversations.count)
        当前消息数: \(st.messages.count)
        工具数: \(ToolRunner.specs.count)

        ## 开关
        禁用流式: \(noStream)
        禁用工具: \(noTools)
        强制压缩: \(alwaysCompact)
        单轮工具: \(singleRound)
        温度覆盖: \(temp)
        最大输出: \(maxTokens)
        系统提示词覆盖: \(systemOverride.isEmpty ? "无" : "有（\(systemOverride.count) 字）")
        """
        let url = ChatArchiveStore.folder.appendingPathComponent("diagnostics.md")
        try? info.write(to: url, atomically: true, encoding: .utf8)
        ShareBus.shared.share(url)
        msg = "已生成诊断文件"
    }
}
