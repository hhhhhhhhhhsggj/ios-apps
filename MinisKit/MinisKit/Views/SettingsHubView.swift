import SwiftUI

/// Grouped iOS settings. Only the destination that is opened is constructed.
@MainActor struct SettingsHubView: View {
    @State private var search=""
    @State private var market=false
    @AppStorage("pref.crisp") var crisp=true
    @AppStorage("chat.quickPhrases") var phrases=false
    private func matches(_ value:String)->Bool {search.isEmpty || value.localizedCaseInsensitiveContains(search)}
    @ViewBuilder private func line<D:View>(_ title:String,_ icon:String,_ color:Color,@ViewBuilder _ build:@escaping ()->D) -> some View {
        if matches(title) {
            NavigationLink {LazySettingsPage(build:build)} label:{ LumoSettingLabel(title:title,symbol:icon,color:color) }
                .simultaneousGesture(TapGesture().onEnded { LumoMetrics.shared.tap() })
        }
    }
    var body: some View {
        List {
            if matches("管理 AI 服务商 模型分组 Token 用量 本地模型市场") {
                Section {
                    line("管理 AI 服务商","key.fill",.blue){SettingsView()}
                    line("模型分组","gearshape.fill",.blue){LumoTeamView()}
                    line("Token 用量","chart.xyaxis.line",.blue){UsageView()}
                    if matches("本地模型市场") {Button {market=true} label:{LumoSettingLabel(title:"本地模型市场",symbol:"cpu",color:.blue)}}
                } header:{Text("AI 服务商")} footer:{Text("管理服务商和模型，手动切换分组内的配置。")}
            }
            if matches("外观与壁纸 清晰流畅模式 显示快捷语") {
                Section("外观") {
                    line("外观与壁纸","paintbrush.fill",.indigo){PreferencesView()}
                    if matches("清晰流畅模式"){Toggle(isOn:$crisp){LumoSettingLabel(title:"清晰流畅模式",symbol:"bolt.fill",color:.indigo)}}
                    if matches("显示快捷语"){Toggle(isOn:$phrases){LumoSettingLabel(title:"显示快捷语",symbol:"text.quote",color:.indigo)}}
                }
            }
            runtime
            storage
            network
            privacy
            developer
            if matches("关于 Lumo 隐私政策 反馈问题 源码") {
                Section("关于") {
                    line("关于 Lumo","info.circle.fill",.indigo){AboutView()}
                    line("隐私与数据说明","hand.raised.fill",.cyan){LumoPrivacySheet()}
                    if matches("反馈问题") {Link(destination:URL(string:"https://github.com/hhhhhhhhhhsggj/ios-apps/issues/new")!){LumoSettingLabel(title:"反馈问题",symbol:"bubble.left.fill",color:.teal)}}
                    if matches("源码"){Link(destination:URL(string:"https://github.com/hhhhhhhhhhsggj/ios-apps")!){LumoSettingLabel(title:"源码",symbol:"chevron.left.forwardslash.chevron.right",color:.gray)}}
                }
            }
        }
        .listStyle(.insetGrouped).environment(\.defaultMinListRowHeight,48)
        .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
        .searchable(text:$search,prompt:"搜索设置")
        .sheet(isPresented:$market){LocalModelHub()}
        .onAppear{LumoMetrics.shared.start("设置")}
    }
    @ViewBuilder private var runtime:some View {
        if matches("可用工具 子代理任务 技能 灵魂 记忆 MCP 集成 环境变量 插件 任务工作台 截图核对 设备体检") {
            Section("Agent 运行时") {
                line("可用工具","wrench.and.screwdriver.fill",.indigo){LumoToolSettings()}
                line("子代理任务","person.2.fill",.purple){SubAgentList()}
                line("技能","puzzlepiece.extension.fill",.blue){SkillsView()}
                line("灵魂","sparkles",.pink){LumoSoulView()}
                line("记忆","brain",.purple){MemoryPanel()}
                line("MCP 集成","square.3.layers.3d",.teal){LumoIntegrations()}
                line("环境变量","terminal.fill",.green){LumoVariableView()}
                line("插件","puzzlepiece.fill",.indigo){PluginHubView()}
                line("任务工作台","checklist",.indigo){LumoWorkPlanView()}
                line("截图核对与设备体检","text.viewfinder",.indigo){LumoVisualCheckView()}
            }
        }
    }
    @ViewBuilder private var storage:some View {
        if matches("存储 共享文件夹 挂载外部文件夹 Minis 文件交换 iCloud 同步 备份与恢复 工作区") {
            Section("存储") {
                line("存储与清理","internaldrive.fill",.blue){StorageView()}
                line("共享文件夹","folder.fill",.green){LumoFoldersView(mode:.shared)}
                line("挂载外部文件夹","externaldrive.fill",.orange){LumoFoldersView(mode:.mounts)}
                line("Minis 文件交换","arrow.left.arrow.right",.teal){MinisExchangeView()}
                line("iCloud 同步","icloud.fill",.cyan){LumoFoldersView(mode:.cloud)}
                line("备份与恢复","arrow.triangle.2.circlepath",.indigo){BackupView()}
                line("工作区","folder",.blue){EditorView()}
            }
        }
    }
    @ViewBuilder private var network:some View {
        if matches("网络路由 代理 Tailscale Shell 容器 DNS 本地发现 浏览器设置 内置浏览器") {
            Section("网络") {
                line("网络路由","globe",.cyan){LumoNetworkView(mode:.routing)}
                line("代理","arrow.triangle.branch",.orange){LumoNetworkView(mode:.proxy)}
                line("Tailscale","circle.grid.3x3.fill",.teal){LumoNetworkView(mode:.tailscale)}
                line("Shell 容器 DNS","network",.teal){LumoNetworkView(mode:.dns)}
                line("本地发现","antenna.radiowaves.left.and.right",.teal){LumoNetworkView(mode:.bonjour)}
                line("浏览器设置","safari.fill",.blue){LumoBrowserSettings()}
                line("内置浏览器","globe",.blue){BrowserView()}
            }
        }
    }
    @ViewBuilder private var privacy:some View {
        if matches("权限 Face ID 保护 后台保护") {
            Section("权限") {
                line("权限","lock.fill",.red){ExecutionEnvironmentView()}
                line("Face ID 保护","faceid",.green){LumoLockSettings()}
                line("后台保护","waveform.path.ecg",.orange){RuntimeProtectionView()}
            }
        }
        if matches("日志 内存与性能 流畅度诊断") {
            Section("日志") {
                line("日志","doc.text.fill",.gray){LumoLogPage()}
                line("内存与性能","memorychip",.gray){MemoryDiagnosticsView()}
                line("流畅度诊断","speedometer",.blue){LumoMetricsView()}
            }
        }
    }
    @ViewBuilder private var developer:some View {
        if matches("终端 iSH GuestKit 虚拟机终端 Rootfs 管理 本机开发服务 本机打包台 本机引擎 Python 终端 控制台") {
            Section("本机开发") {
                line("iSH 终端","terminal",.green){AlpineTerminalView()}
                line("GuestKit 虚拟机终端 · Rootfs 管理","cpu.fill",.indigo){GuestKitTerminal()}
                line("本机开发服务","network",.blue){DevServerView()}
                #if LUMO_DEVICE_BUILD
                line("本机打包台","shippingbox.fill",.orange){StudioView()}
                #endif
                line("本机引擎","cpu",.teal){EngineView()}
                line("Python 终端","chevron.left.forwardslash.chevron.right",.blue){PythonREPLView()}
                line("控制台","terminal.fill",.gray){ConsoleView()}
            }
        }
        if matches("工具箱 编码 正则 脚本 API 调试 Mock 响应式预览 批量处理 我的 Apple Watch") {
            Section("更多工具") {
                line("工具箱","hammer.fill",.blue){ToolCatalogView()}
                line("脚本","scroll.fill",.orange){ScriptsView()}
                line("API 调试","ladybug.fill",.red){APIDebugView()}
                line("编码工具箱","shippingbox",.orange){CodecToolView()}
                line("正则测试","textformat.abc",.blue){RegexToolView()}
                line("响应式预览","rectangle.on.rectangle",.teal){ResponsivePreviewView()}
                line("Mock 服务","network",.teal){MockServerView()}
                line("批量处理","square.stack.3d.up.fill",.indigo){BatchView()}
                line("我的","person.fill",.orange){PersonalView()}
                line("Apple Watch","applewatch",.green){WatchSettingsView()}
            }
        }
    }
}

private struct LazySettingsPage<Destination:View>:View { let build:()->Destination; var body: some View {build()} }
private struct LumoSettingLabel:View {
    let title:String
    let symbol:String
    let color:Color
    @ScaledMetric(relativeTo:.body) private var side:CGFloat=24
    var body: some View {
        HStack(spacing:14){
            Image(systemName:symbol).font(.system(size:side*0.52,weight:.semibold)).foregroundStyle(.white).frame(width:side,height:side).background(color,in:Circle())
            Text(title).font(.body).foregroundStyle(.primary).multilineTextAlignment(.leading)
            Spacer(minLength:2)
        }.contentShape(Rectangle())
    }
}

private struct LumoIntegrations:View {
    var body:some View {
        List {
            Section("连接外部工具") {NavigationLink("MCP 客户端") {LumoRemoteMCPView()}}
            Section("把 Lumo 提供给其它 Agent") {NavigationLink("MCP 服务端") {MCPServerView()}}
        }.navigationTitle("MCP 集成")
    }
}
private struct LumoPrivacySheet:View {
    var body:some View {
        List {
            Section("模型与附件"){Text("使用云端服务商会向你选择的服务发送对话、所附文件和工具输出。敏感内容优先使用离线模型。")}
            Section("本地和外部文件"){Text("文件夹必须由你选择。交换和 iCloud 云盘同步均由你手动发起。导出备份和分享内容前请检查文件。")}
            Section("执行与连接"){Text("命令、插件及远端工具可能访问本机文件或网络。只对可信目标授权，不要向对话粘贴密钥。网络路由仅影响已接入的请求。")}
            NavigationLink("权限与运行环境"){ExecutionEnvironmentView()}
        }.navigationTitle("隐私与数据说明")
    }
}
