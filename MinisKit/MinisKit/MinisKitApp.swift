import SwiftUI
import UIKit
import BackgroundTasks

@main
@MainActor
struct MinisKitApp: App {
    private let launch: LumoLaunchGuard

    init() {
        launch = LumoLaunchGuard()
        // 必须在启动结束前注册。恢复进程只应答系统调度，不加载配对或续签存储。
        if launch.route == .recovery {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: RenewalScheduler.taskID, using: nil) {
                $0.setTaskCompleted(success: false)
            }
        } else {
            RenewalScheduler.register()
        }
    }

    var body: some Scene {
        WindowGroup { LumoLaunchGate(launch: launch) }
    }
}

@MainActor
private struct LumoLaunchGate: View {
    @ObservedObject var launch: LumoLaunchGuard
    @ObservedObject private var shield = LumoShield.shared
    @Environment(\.scenePhase) private var phase
    @State private var pendingURL: URL?

    var body: some View {
        content
            .onChange(of: phase, initial: true) { _, p in
                shield.phase(p)
                launch.phaseChanged(p)
                if p == .background { pendingURL = nil }
                launch.startIfReady(p)
                deliverURLIfReady()
            }
            .onChange(of: shield.locked) { _, locked in
                if locked { pendingURL = nil }
                else { launch.startIfReady(phase) }
            }
            .onOpenURL { url in
                guard launch.route != .recovery, !shield.locked, !shield.masking else { return }
                pendingURL = url // 冷启 URL 可能先于首个 active 到达，仅在内存中等待。
                deliverURLIfReady()
            }
    }

    // AnyView 隔开主树的泛型元数据；非正常分支不构造主树，也不创建其状态对象。
    private var content: AnyView {
        if launch.route == .normal {
            return AnyView(LumoNormalRoot(launch: launch)
                .allowsHitTesting(!shield.locked && !shield.masking)
                .accessibilityHidden(shield.locked || shield.masking))
        }
        if launch.route == .recovery && phase == .active && !shield.locked && !shield.masking {
            return AnyView(LumoRecoveryView(diagnostic: launch.diagnostic) {
                launch.startIfReady(phase, manual: true)
            })
        }
        return AnyView(Color(uiColor: .systemBackground).ignoresSafeArea())
    }

    private func deliverURLIfReady() {
        guard let url = pendingURL, launch.route == .normal, phase == .active,
              !shield.locked, !shield.masking else { return }
        pendingURL = nil
        handleIncoming(url)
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
private struct LumoNormalRoot: View {
    let launch: LumoLaunchGuard
    @StateObject private var ai = AppState.shared
    @StateObject private var sideload = SideloadStore.shared
    @ObservedObject private var shield = LumoShield.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        AnyView(RootTabView()
            .modifier(LumoWelcome())
            .environmentObject(ai)
            .environmentObject(sideload)
            .environmentObject(ThemeStore.shared)
            .tint(.accentColor))
            .onAppear { launch.normalRootAppeared(phase) }
            .task {
                BackgroundProtection.shared.configure()
                do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                PhoneWatchBridge.shared.activate()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                LumoChatMedia.cache.removeAllObjects()
                GuestKitSession.shared.reclaimMemoryForPressure()
            }
            .onReceive(MCPServer.shared.$pending) { item in
                MCPApprovalPanel.shared.update(canPresent ? item : nil)
            }
            .onChange(of: canPresent) { _, allowed in
                MCPApprovalPanel.shared.update(allowed ? MCPServer.shared.pending : nil)
            }
            .onChange(of: phase, initial: true) { _, p in normalPhase(p) }
    }

    private var canPresent: Bool {
        phase == .active && !shield.locked && !shield.masking
    }

    private func normalPhase(_ p: ScenePhase) {
        LumoMetrics.shared.activate(p == .active)
        let vm = GuestKitSession.shared
        if p == .active {
            vm.setPaused(false)
            if vm.phase == .idle && UserDefaults.standard.bool(forKey: GuestKitConfiguration.autoStartKey) && ToolAccess.level == 2 { vm.start() }
            MCPServer.shared.foregroundChanged(true)
            Task { await RenewalScheduler.checkOnForeground() }
        } else if p == .background {
            vm.setPaused(true)
            RenewalScheduler.scheduleNext()
            AppState.shared.saveCurrentMessages()
            AppState.shared.saveConversations()
            AppState.shared.saveMessages()
            CodeSessionStore.shared.flush()
            MCPServer.shared.foregroundChanged(false)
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

@MainActor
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

    @AppStorage("lumo.palette") private var palette = 0
    @State private var tab = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showRunWarning = false
    @State private var started = false
    private var selectedTab: Binding<Int> {
        Binding(get: { tab }, set: { new in
            if st.isRunningContext && ((tab == 4) != (new == 4)) {
                showRunWarning = true
                return
            }
            if new == 4 { st.enterCode() }
            else if tab == 4 { st.leaveCode() }
            tab = new
        })
    }
    @AppStorage("dev.editMode") private var editMode = false
    @StateObject private var browser = BrowserBus.shared
    @StateObject private var prefs = Prefs.shared
    @StateObject private var ask = AskBus.shared
    @StateObject private var share = ShareBus.shared
    @StateObject private var wallpaper = Wallpaper.shared
    @StateObject private var theme = ThemeStore.shared
    /// 快捷指令交接：只有根视图开这一处 sheet，所以冷启动 / 任何 tab / 桌面主题都能把工作台打开。
    @StateObject private var handoff = LumoWorkHandoffCenter.shared
    @ObservedObject private var shield = LumoShield.shared
    @ObservedObject private var mcpServer = MCPServer.shared
    @Environment(\.scenePhase) private var scenePhase

    enum ActiveSheet: Identifiable {
        case ask(AskBus.Question)
        case share(URL)
        case browser
        case workbench

        var id: String {
            switch self {
            case .ask(let q):   return "ask-\(q.id.uuidString)"
            case .share(let u): return "share-\(u.lastPathComponent)"
            case .browser:      return "browser"
            case .workbench:    return "workbench"
            }
        }
    }

    /// 交接是否已经可以打开：必须在前台、已解锁、并且没有待处理的审批（审批优先，绝不抢）。
    private var handoffReady: Bool {
        handoff.requested && scenePhase == .active && !shield.locked && mcpServer.pending == nil
    }

    /// 三个来源合并成一个 sheet，避免多个 .sheet 互相抢占；优先级 审批 > 分享 > 快捷指令工作台。
    private var activeSheet: Binding<ActiveSheet?> {
        Binding(
            get: {
                if let q = ask.pending { return .ask(q) }
                if let s = share.item { return .share(s.url) }
                if handoffReady { return .workbench }
                return nil
            },
            set: { v in
                guard v == nil else { return }
                // 审批优先：如果这是「工作台 → 审批」的切换，不能顺手把审批取消。
                if ask.pending != nil && handoff.requested && scenePhase == .active && !shield.locked {
                    return
                }
                if ask.pending != nil { ask.cancel() }
                share.item = nil
                browser.isOpen = false
                LumoWorkHandoffCenter.shared.dismiss()
            }
        )
    }

    /// 桌面主题：竖屏用单栏最大化布局、横屏恢复多窗口，两套布局都在主题内部完成，不按方向换掉整套界面
    private var isDesktopTheme: Bool { theme.theme != .standard }

    /// 桌面主题显示桌面；「编程」会话仍走手机原生 tab（保证编程会话上下文绑定）
    private var showsDesktop: Bool { isDesktopTheme && tab != 4 }

    var body: some View {
        ZStack {
            // 桌面主题常驻挂载：横竖切换只改桌面内部的单栏 / 多窗口布局；
            // 临时去「编程」tab 时也只是变透明，回来时已打开的窗口还在
            if isDesktopTheme {
                desktopRoot
                    .opacity(showsDesktop ? 1 : 0)
                    .allowsHitTesting(showsDesktop)
                    .accessibilityHidden(!showsDesktop)
            }
            // 手机原生 tab 只在需要时挂载，避免和桌面里的聊天窗口重复渲染
            if !showsDesktop {
                phoneTabs
                    .transition(.opacity)
            }
        }
        // 桌面 ↔ 手机原生界面、主题之间的切换只做交叉淡化；减弱动态时更短
        .animation(DesktopMotion.fade(reduceMotion), value: showsDesktop)
        .animation(DesktopMotion.fade(reduceMotion), value: theme.theme)
        .onAppear {
            guard !started else { return }
            started = true
            if st.isCodeConversation { tab = 4 }
            PluginWatcher.shared.seedConfigIfNeeded()
            PluginWatcher.shared.start()
            CreativeSession.shared.autoBackup()
        }
        .modifier(DSHWebPresenter())
        .alert("请先停止正在运行的任务，再切换编程会话", isPresented: $showRunWarning) {
            Button("知道了", role: .cancel) {}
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
            case .workbench:
                LumoActionPanel { LumoWorkPlanView() }
            }
        }
    }

    /// 各主题桌面：同一个视图在竖屏 / 横屏都保持挂载，所以已打开的窗口状态不会因旋转丢失
    private var desktopRoot: AnyView {
        switch theme.theme {
        case .workbench:
            return AnyView(ComputerDesk(toCode: { selectedTab.wrappedValue = 4 })
                .preferredColorScheme(devScheme ?? prefs.colorScheme))
        case .pseudo:   return AnyView(PseudoSystemView())
        case .macos:    return AnyView(MacShell())
        case .win95:    return AnyView(WinDesktop(xp: false))
        case .winxp:    return AnyView(WinDesktop(xp: true))
        case .linux:    return AnyView(LinuxDesktop())
        case .material: return AnyView(MaterialDesktop())
        case .standard: return AnyView(EmptyView())
        }
    }

    private var conversationTab: AnyView {
        if editMode { return AnyView(NavigationStack { CreativePage() }) }
        return AnyView(NavigationStack { ChatView() })
    }

    private var phoneTabs: AnyView {
        AnyView(TabView(selection: selectedTab) {
            conversationTab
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
                    Label("工作区", systemImage: "chevron.left.forwardslash.chevron.right")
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
        .tint(palette == 5 && wallpaper.image != nil ? wallpaper.accent : LumoPalette.tint(palette))
        .modifier(TabBarGlass())
        .preferredColorScheme(devScheme ?? prefs.colorScheme))
    }
}
