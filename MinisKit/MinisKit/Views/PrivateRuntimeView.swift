import SwiftUI
import UIKit

@MainActor struct PrivateRuntimeLinks: View {
    @ObservedObject private var protection = BackgroundProtection.shared
    @State private var market = false
    var body: some View {
        VStack(spacing: 0) {
            NavigationLink { RuntimeProtectionView() } label: {
                runtimeRow("后台保护", "waveform.path.ecg", protection.state)
            }
            Divider().padding(.leading,44)
            NavigationLink { MemoryDiagnosticsView() } label: { runtimeRow("内存与性能", "memorychip", "可调预算") }
            Divider().padding(.leading,44)
            Button { market = true } label: { runtimeRow("本地模型市场", "cpu", "GGUF") }
            Divider().padding(.leading,44)
            NavigationLink { DevServerView() } label: { runtimeRow("本机开发服务", "network", "HTTP") }
            Divider().padding(.leading,44)
            NavigationLink { MinisExchangeView() } label: { runtimeRow("Minis 文件交换", "arrow.left.arrow.right", "手动同步") }
            Divider().padding(.leading,44)
            NavigationLink { GuestKitTerminal() } label: { runtimeRow("虚拟机终端", "terminal", "实验功能") }
            #if LUMO_DEVICE_BUILD
            Divider().padding(.leading,44)
            NavigationLink { StudioView() } label: { runtimeRow("本机打包台", "shippingbox", "Swift → IPA") }
            #endif
        }.padding(.horizontal,14).background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:14))
        .sheet(isPresented:$market) { LocalModelHub() }
    }
    private func runtimeRow(_ name:String,_ icon:String,_ state:String) -> some View {
        HStack(spacing:12) {
            Image(systemName:icon).frame(width:28).foregroundStyle(.tint)
            Text(name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            Spacer()
            Text(state).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.secondary)
        }.frame(minHeight:49).contentShape(Rectangle())
    }
}

@MainActor struct RuntimeProtectionView: View {
    @ObservedObject private var guardState = BackgroundProtection.shared
    @ObservedObject private var prefs = Prefs.shared
    @ObservedObject private var linux = AlpineSession.shared
    @ObservedObject private var python = PythonSession.shared
    @ObservedObject private var engine = GGUFEngine.shared
    @ObservedObject private var chat = ChatEngine.shared
    @ObservedObject private var children = SubAgentPool.shared
    @State private var confirm = false
    @State private var confirmStop = false
    @AppStorage("lumo.eco") private var eco = true
    private var temperature: String { guardState.thermalText }
    private var memoryText: String {
        if guardState.memoryPressure { return "告急 · 已释放模型与缓存" }
        if let at = guardState.lastReliefAt {
            return "已降载 " + at.formatted(date: .omitted, time: .shortened)
        }
        return "正常"
    }
    var body: some View {
        Form {
            Section {
                LabeledContent("保护状态",value:guardState.state)
                LabeledContent("当前任务",value:guardState.taskText)
                Toggle("后台音频", isOn:Binding(get:{prefs.keepAlive},set:{ on in
                    prefs.keepAlive = on
                })).disabled(guardState.thermal == .critical)
                if prefs.keepAlive {
                    LabeledContent("静音播放器",value:guardState.audioDetail)
                    if !guardState.audioRunning && guardState.mayPlayAudio {
                        Button("重新尝试音频保护") { KeepAlive.shared.resumeExplicitly() }
                            .disabled(!guardState.foregroundNow || VoiceInput.shared.recording)
                    }
                    Text("切后台后卡住时，请先关闭音频保护并保存对话，再只测试一次切换。关闭不会停止 Linux 或删除进度。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("低精度定位",isOn:Binding(get:{guardState.positionEnabled},set:{ on in
                    if on { confirm = true } else { guardState.locationMode(false) }
                })).disabled(guardState.thermal == .critical)
                Text(guardState.note).font(.footnote).foregroundStyle(.secondary)
                Button("关闭全部保护",role:.destructive) { prefs.keepAlive = false; guardState.locationMode(false) }
            } header: { Text("按需启用") } footer: {
                Text("仅在对话、Alpine、Python 或本地生成任务活跃时尝试保护。音频可能影响其他播放；定位只在本次启动内启用，不保存轨迹。iOS 仍可暂停或回收应用，不保证锁屏持续运行。")
            }
            Section("工具权限确认") {
                Picker("完全权限后的询问", selection: Binding(get: { PermissionPromptPolicy.current.rawValue }, set: { UserDefaults.standard.set($0, forKey: "pref.permissionPromptPolicy") })) {
                    ForEach(PermissionPromptPolicy.allCases) { policy in
                        Text(policy.title).tag(policy.rawValue)
                    }
                }
                Text(PermissionPromptPolicy.current.detail).font(.footnote).foregroundStyle(.secondary)
                Text("完全不询问只跳过 Lumo 工具层确认；路径越界、权限不足、系统授权、用户主动提问和 iOS 沙盒限制仍然有效。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("资源策略") {
                Toggle("节能优先",isOn:$eco)
                LabeledContent("系统低电量模式",value:guardState.lowPower ? "开" : "关")
                LabeledContent("热状态",value:temperature)
                LabeledContent("内存状态",value:memoryText)
                if !guardState.lastRelief.isEmpty {
                    Text(guardState.lastRelief).font(.caption).foregroundStyle(.secondary)
                }
                if guardState.memoryPressure {
                    Button("内存已释放，恢复按任务评估") { guardState.clearMemoryPressure() }
                }
                Text("节能优先将本地模型限制在两线程；高温时降低上下文和输出上限；过热、内存警告或低电量时停止后台音频与定位（只让出可再生的内存，不删除用户数据）。") .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Lumo 自身任务") {
                LabeledContent("本应用 PID",value:String(ProcessInfo.processInfo.processIdentifier))
                LabeledContent("Alpine",value:linux.status)
                if linux.busy { Button("中断 Alpine",role:.destructive) { linux.stop() } }
                LabeledContent("Python",value:python.phase.text)
                if python.isActive { Button("中断 Python",role:.destructive) { python.stop() } }
                LabeledContent("离线推理",value:engine.busy ? "生成中" : "空闲")
                Button("停止并释放本地模型") { engine.unload() }
                if chat.running { Button("暂停对话并保留进度") { chat.stop(AppState.shared) } }
                if children.tasks.contains(where: { $0.state == .running || $0.state == .queued }) {
                    Button("取消全部子任务",role:.destructive) { confirmStop = true }
                }
                NavigationLink("查看本机服务状态") { DevServerView() }
            }
        }.navigationTitle("后台保护").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("允许在后台任务期间请求低精度定位？",isPresented:$confirm,titleVisibility:.visible) {
            Button("请求授权并开启") { guardState.locationMode(true) }
            Button("取消",role:.cancel) {}
        } message: { Text("iOS 可能显示定位指示。此保护不会把定位坐标发送给模型或保存，但会增加耗电。") }
        .confirmationDialog("确认停止所有 Lumo 子任务？",isPresented:$confirmStop,titleVisibility:.visible) {
            Button("全部取消",role:.destructive) { children.cancelAll() }
        }
    }
}
