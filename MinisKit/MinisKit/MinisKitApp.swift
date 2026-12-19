import SwiftUI

@main
@MainActor
struct MinisKitApp: App {
    @StateObject private var ai = AppState.shared
    @StateObject private var sideload = SideloadStore.shared
    @Environment(\.scenePhase) private var phase

    init() {
        RenewalScheduler.register()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            PhoneWatchBridge.shared.activate()
        }
        let on = UserDefaults.standard.object(forKey: "pref.keepAlive") as? Bool ?? false
        if on {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                KeepAlive.shared.start()
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(ai)
                .environmentObject(sideload)
                .environmentObject(ThemeStore.shared)
                .tint(.accentColor)
                .onChange(of: phase) { _, p in
                    if p == .active {
                        Task { await RenewalScheduler.checkOnForeground() }
                    } else if p == .background {
                        RenewalScheduler.scheduleNext()
                        AppState.shared.saveMessages()
                        KeepAlive.shared.extendOnBackground()
                    }
                }
                .onOpenURL { handleIncoming($0) }
        }
    }

    /// 从「文件」App 或分享菜单打开 IPA / 证书
    private func handleIncoming(_ url: URL) {
        // lumo://ask?q=要问的问题 —— 从快捷指令或别的 App 唤起
        if url.scheme?.lowercased() == "lumo" {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let q = comps?.queryItems?.first(where: { $0.name == "q" })?.value
            if let q, !q.isEmpty {
                Task { @MainActor in
                    ChatEngine.shared.draft = q
                }
            }
            return
        }

        let ext = url.pathExtension.lowercased()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let store = SideloadStore.shared
        let name = url.deletingPathExtension().lastPathComponent

        switch ext {
        case "ipa":
            do {
                let (info, _) = try store.importIPA(from: url)
                store.log(.success, "已收到 \(info.name)")
            } catch {
                store.log(.error, error.localizedDescription)
            }

        case "p12", "pfx":
            guard let d = try? Data(contentsOf: url) else {
                store.log(.error, "读取 p12 失败")
                return
            }
            do {
                try store.addProfile(p12: d, provision: nil, name: name)
                store.log(.info, "接着导入 .mobileprovision 完成配对")
            } catch {
                store.log(.error, error.localizedDescription)
            }

        case "mobileprovision", "provisionprofile":
            guard let d = try? Data(contentsOf: url) else {
                store.log(.error, "读取描述文件失败")
                return
            }
            do {
                try store.addProfile(p12: nil, provision: d, name: name)
            } catch {
                store.log(.error, error.localizedDescription)
            }

        default:
            // 普通文件：放进对话输入框当附件，并复制一份到 work/
            guard let data = try? Data(contentsOf: url) else { break }
            let st0 = AppState.shared
            let imgExt = ["png", "jpg", "jpeg", "heic", "webp", "gif"]
            if imgExt.contains(ext) {
                st0.incomingImage = data
            } else if let text = String(data: data, encoding: .utf8) {
                st0.incomingFileText = String(text.prefix(200_000))
                st0.incomingFileName = url.lastPathComponent
            } else {
                break
            }
            let fm = FileManager.default
            let work = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("work", isDirectory: true)
            try? fm.createDirectory(at: work, withIntermediateDirectories: true)
            let dst = work.appendingPathComponent(url.lastPathComponent)
            try? fm.removeItem(at: dst)
            try? fm.copyItem(at: url, to: dst)
        }
    }
}

@MainActor
/// iOS 26 用系统液态玻璃；低版本用毛玻璃兜底
struct TabBarGlass: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content
                .toolbarBackground(.ultraThinMaterial, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
        }
    }
}

import UIKit

@MainActor
enum OrientationLock {
    /// 桌面主题强制横屏，回到普通手机界面恢复全部方向
    static func apply(landscape: Bool) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        let m: UIInterfaceOrientationMask = landscape ? .landscape : .allButUpsideDown
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: m)) { _ in }
    }
}

struct RootTabView: View {
    @EnvironmentObject var st: AppState
    /// 开发者选项里的强制外观
    private var devScheme: ColorScheme? {
        switch UserDefaults.standard.integer(forKey: "dev.appearance") {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }

    @State private var tab = 0
    @AppStorage("dev.editMode") private var editMode = false
    @StateObject private var browser = BrowserBus.shared
    @StateObject private var prefs = Prefs.shared
    @StateObject private var ask = AskBus.shared
    @StateObject private var share = ShareBus.shared
    @StateObject private var wallpaper = Wallpaper.shared
    @StateObject private var theme = ThemeStore.shared

    enum ActiveSheet: Identifiable {
        case ask(AskBus.Question)
        case share(URL)
        case browser

        var id: String {
            switch self {
            case .ask(let q):   return "ask-\(q.id.uuidString)"
            case .share(let u): return "share-\(u.lastPathComponent)"
            case .browser:      return "browser"
            }
        }
    }

    /// 三个来源合并成一个 sheet，避免多个 .sheet 互相抢占
    private var activeSheet: Binding<ActiveSheet?> {
        Binding(
            get: {
                if let q = ask.pending { return .ask(q) }
                if let s = share.item { return .share(s.url) }
                return nil
            },
            set: { v in
                guard v == nil else { return }
                if ask.pending != nil { ask.cancel() }
                share.item = nil
                browser.isOpen = false
            }
        )
    }

    var body: some View {
        Group {
            if theme.theme == .pseudo {
                PseudoSystemView()
            } else if theme.theme == .macos {
                MacShell()
            } else if theme.theme == .win95 || theme.theme == .winxp {
                WinDesktop(xp: theme.theme == .winxp)
            } else if theme.theme == .linux {
                LinuxDesktop()
            } else if theme.theme == .material {
                MaterialDesktop()
            } else {
                phoneTabs
            }
        }
        .overlay {
            if browser.isOpen { FloatingBrowser() }
        }
        .sheet(item: activeSheet) { item in
            switch item {
            case .ask(let q):
                AskCard(q: q)
            case .share(let url):
                ShareSheet(url: url)
            case .browser:
                WebSheet()
            }
        }
    }

    private var phoneTabs: some View {
        TabView(selection: $tab) {
            Group {
                if editMode {
                    NavigationStack { CreativePage() }
                } else {
                    NavigationStack { ChatView() }
                }
            }
            .tabItem { Label("对话", systemImage: "bubble.left.and.bubble.right.fill") }
            .tag(0)

            NavigationStack { TasksView() }
                .tabItem { Label("任务", systemImage: "square.stack.3d.up.fill") }
                .tag(1)

            NavigationStack { ConsoleView() }
                .tabItem { Label("控制台", systemImage: "terminal.fill") }
                .tag(2)

            NavigationStack { EditorView() }
                .tabItem {
                    Label("代码", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .tag(3)

            NavigationStack { CodeAgentView() }
                .tabItem {
                    Label("编程", systemImage: "hammer.fill")
                }
                .tag(4)

            NavigationStack { CreativePage() }
                .tabItem {
                    Label("创造", systemImage: "paintbrush.fill")
                }
                .tag(5)

        }
        .onChange(of: tab) { old, new in
            if new == 4 { st.enterCode() }
            else if old == 4 { st.leaveCode() }
        }
        .onAppear { OrientationLock.apply(landscape: theme.theme != .standard) }
        .onChange(of: theme.theme) { _, t in OrientationLock.apply(landscape: t != .standard) }
        .tint(wallpaper.image == nil ? Color.accentColor : wallpaper.accent)
        .onAppear {
            Wallpaper.shared.load()
            PluginWatcher.shared.seedConfigIfNeeded()
            PluginWatcher.shared.start()
            CreativeSession.shared.autoBackup()
        }
        .modifier(TabBarGlass())
        .preferredColorScheme(devScheme ?? prefs.colorScheme)
        .sheet(item: activeSheet) { item in
            switch item {
            case .ask(let q):
                AskCard(q: q)
            case .share(let url):
                ShareSheet(url: url)
            case .browser:
                WebSheet()
            }
        }
    }
}

// MARK: - 设置总入口

@MainActor
struct SettingsHubView: View {
    @EnvironmentObject var ai: AppState
    @EnvironmentObject var sideload: SideloadStore
    @ObservedObject private var watch = PhoneWatchBridge.shared
    @ObservedObject private var bash = BashKernel.shared
    @ObservedObject private var dsh = DSHMarket.shared

    var body: some View {
        List {
            Section {
                NavigationLink {
                    SettingsView()
                } label: {
                    HStack(spacing: 12) {
                        icon("brain.head.profile", .purple)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("模型与密钥")
                            Text(ai.current.map { "\($0.name) · \($0.model)" }
                                 ?? "未配置")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("AI")
            }


            Section("通用") {
                navRow("paintpalette.fill", .pink, "外观与壁纸", nil) {
                    PreferencesView()
                }
                navRow("internaldrive.fill", .gray, "存储与清理",
                       nil) { StorageView() }
                navRow("externaldrive.badge.timemachine", .blue, "备份与恢复", nil) {
                    BackupView()
                }
                navRow("applewatch", .green, "Apple Watch",
                       watch.state) { WatchSettingsView() }
            }

            Section("工具") {
                navRow("terminal.fill", .black, "控制台",
                       bash.ready ? "bash 已就绪" : "启动中…") { ConsoleView() }
                navRow("shippingbox.fill", .orange, "编码工具箱",
                       "Base64 / JWT / 哈希") { CodecToolView() }
                navRow("textformat.abc", .blue, "正则测试", nil) { RegexToolView() }
                navRow("rectangle.on.rectangle", .teal, "响应式预览", nil) {
                    ResponsivePreviewView()
                }
                navRow("network", .indigo, "Mock 服务", nil) { MockServerView() }
                navRow("doc.text.fill", .brown, "文件编辑", nil) { EditorView() }
                navRow("ladybug.fill", .red, "API 调试", nil) { APIDebugView() }
            }

            Section("扩展") {
                navRow("person.crop.circle", .orange, "我的（收藏/常用语/日记/习惯）", nil) {
                    PersonalView()
                }
                navRow("cpu.fill", .teal, "本机引擎",
                       "bash · Node · Python") {
                    EngineView()
                }
                navRow("chevron.left.forwardslash.chevron.right", .green,
                       "Python 终端", "逐行交互") {
                    PythonREPLView()
                }
                navRow("chart.bar.fill", .green, "用量统计", nil) {
                    UsageView()
                }
                navRow("square.stack.3d.up.fill", .indigo, "批量处理", nil) {
                    BatchView()
                }
                navRow("doc.badge.gearshape", .mint, "技能", nil) {
                    SkillsView()
                }
                navRow("puzzlepiece.extension.fill", .purple, "插件", nil) {
                    PluginHubView()
                }
                navRow("list.bullet.rectangle", .cyan, "任务与子 Agent", nil) {
                    TasksView()
                }
                navRow("globe", .blue, "内置浏览器", nil) { BrowserView() }
            }

            Section {
                navRow("info.circle.fill", .gray, "关于 Lumo", nil) {
                    AboutView()
                }
            } header: {
                Text("其他")
            }

            Section("关于") {
                row("工具", "\(ToolRunner.specs.count) 个")
                row("控制台", "\(Console.shared.history.count > 0 ? "内置 · 已用" : "内置")")
                row("证书有效期", "7 天")
                row("版本", Bundle.main.infoDictionary?["CFBundleShortVersionString"]
                    as? String ?? "1.0")
                row("依赖", "无第三方")
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func navRow<D: View>(_ sys: String, _ color: Color, _ title: String,
                                 _ sub: String? = nil,
                                 @ViewBuilder dest: () -> D) -> some View {
        NavigationLink {
            dest()
        } label: {
            HStack(spacing: 12) {
                icon(sys, color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let sub, !sub.isEmpty {
                        Text(sub)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func icon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background {
                ZStack {
                    LinearGradient(colors: [color, color.opacity(0.78)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    // 顶部高光
                    LinearGradient(colors: [Color.white.opacity(0.30), Color.white.opacity(0.02)],
                                   startPoint: .top, endPoint: .center)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .stroke(Color.white.opacity(0.25), lineWidth: 0.5)
            }
            .shadow(color: color.opacity(0.40), radius: 2.5, y: 1.5)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
            Spacer()
            Text(v).foregroundStyle(.secondary)
        }
    }
}
