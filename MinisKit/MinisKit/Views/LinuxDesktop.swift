import SwiftUI

/// Linux 终端桌面：黑底绿字，用命令打开窗口；每个窗口独立大小 / 位置 / 字体。
@MainActor
struct LinuxDesktop: View {
    @EnvironmentObject private var st: AppState
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var wins: [DesktopWindow] = []
    @State private var input = ""
    @State private var log: [String] = [
        "Welcome to Lumo Linux 1.0 (tty1)",
        "",
        "可用命令：",
        "  chat       打开对话      settings   设置",
        "  engine     本机引擎      python     Python",
        "  plugins    插件          market    市场",
        "  files      文件          calendar   日历",
        "  clock      时钟          calc       计算器",
        "  notes      备忘录        terminal   终端",
        "",
        "内置命令：help / ls / date / whoami / echo / uname / clear / exit"
    ]

    private let bg = Color(red: 0.03, green: 0.035, blue: 0.04)
    private let fg = Color(red: 0.75, green: 0.95, blue: 0.75)
    private let green = Color(red: 0.35, green: 0.90, blue: 0.45)

    private let cmds: [(cmd: String, kind: AppWindow.Kind, decor: String)] = [
        ("chat", .chat, ""),
        ("settings", .settings, ""),
        ("engine", .engine, ""),
        ("python", .python, ""),
        ("plugins", .plugins, ""),
        ("market", .market, ""),
        ("files", .decor, "访达"),
        ("calendar", .decor, "日历"),
        ("clock", .decor, "时钟"),
        ("calc", .decor, "计算器"),
        ("notes", .decor, "备忘录"),
        ("terminal", .decor, "终端")
    ]

    var body: some View {
        GeometryReader { geo in
            let portrait = DesktopLayoutMode.portrait(verticalSizeClass)
            let m = DesktopMetrics(w: geo.size.width, h: geo.size.height, portrait: portrait)
            let inset = m.s(6)
            let work = CGRect(x: inset,
                              y: inset,
                              width: max(180, geo.size.width - inset * 2),
                              height: max(120, geo.size.height - inset * 2))

            ZStack(alignment: .topLeading) {
                terminal(m: m, size: geo.size)

                ForEach(wins) { w in
                    DesktopWindowFrame(
                        window: w,
                        style: .linux,
                        title: titleOf(w),
                        m: m,
                        workArea: work,
                        active: wins.desktopIsActive(w.id),
                        cascade: wins.firstIndex(where: { $0.id == w.id }) ?? 0,
                        onFocus: { wins.desktopFocus(w.id) },
                        onClose: { withAnimation(DesktopMotion.window(reduceMotion)) { wins.desktopClose(w.id) } },
                        onMove: { c in wins.desktopMove(w.id, to: c) },
                        onResize: { sz, c in wins.desktopResize(w.id, to: sz, center: c) },
                        onZoom: { withAnimation(DesktopMotion.window(reduceMotion)) { wins.desktopZoom(w.id) } },
                        onFont: { s in wins.desktopFont(w.id, scale: s) }
                    ) {
                        appContent(w)
                    }
                    .zIndex(wins.desktopZIndex(w.id) + 1)
                    .desktopWindowSlot(active: wins.desktopIsActive(w.id), portrait: portrait)
                    .transition(DesktopMotion.windowTransition(
                        reduceMotion, insertion: .scale(scale: 0.96).combined(with: .opacity)))
                }

                exitButton(m: m)
                    .zIndex(700)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(name: "desktop")
            .animation(DesktopMotion.layout(reduceMotion), value: portrait)
            .animation(DesktopMotion.window(reduceMotion), value: wins.last?.id)
        }
        .background { bg.ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .tint(green)
    }

    // MARK: 终端

    private func terminal(m: DesktopMetrics, size: CGSize) -> some View {
        let fs = max(10, m.smallFont)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(0..<log.count, id: \.self) { i in
                        Text(log[i])
                            .font(ThemeFonts.mono(fs))
                            .foregroundStyle(i < 2 ? Color.white : fg)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    promptRow(fs: fs)
                        .id("end")
                }
                .padding(m.s(12))
            }
            .onChange(of: log.count) { _, _ in
                withAnimation { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func promptRow(fs: CGFloat) -> some View {
        HStack(spacing: 4) {
            Text("lumo@iphone").foregroundStyle(green)
            Text(":").foregroundStyle(fg)
            Text("~").foregroundStyle(Color(red: 0.4, green: 0.6, blue: 0.95))
            Text("$").foregroundStyle(fg)
            TextField("", text: $input)
                .font(ThemeFonts.mono(fs))
                .foregroundStyle(fg)
                .tint(green)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.send)
                .onSubmit { run(input) }
        }
        .font(ThemeFonts.mono(fs))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func exitButton(m: DesktopMetrics) -> some View {
        Button {
            DesktopExit.leave()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.system(size: max(10, m.smallFont)))
                Text("exit")
                    .font(ThemeFonts.mono(max(10, m.smallFont)))
            }
            .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.55))
            .padding(.horizontal, m.s(8))
            .padding(.vertical, m.s(4))
            .background(Color(red: 0.12, green: 0.06, blue: 0.05).opacity(0.9),
                        in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color(red: 1.0, green: 0.62, blue: 0.45).opacity(0.6), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .padding(m.s(10))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    // MARK: 命令

    private func run(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        log.append("lumo@iphone:~$ " + text)
        input = ""
        if let c = cmds.first(where: { $0.cmd == t }) {
            withAnimation(DesktopMotion.window(reduceMotion)) {
                wins.desktopOpen(c.kind, decor: c.decor)
            }
        } else if t == "clear" {
            log = []
        } else if t == "exit" || t == "logout" || t == "quit" {
            log.append("logout")
            DesktopExit.leave()
        } else if t == "help" {
            log.append("命令：" + cmds.map { $0.cmd }.joined(separator: " "))
            log.append("内置：help / ls / date / whoami / echo / uname / clear / exit")
        } else if t == "ls" {
            log.append(cmds.map { $0.cmd }.joined(separator: "  "))
        } else if t == "date" {
            log.append(Date().formatted(date: .abbreviated, time: .standard))
        } else if t == "whoami" {
            log.append("lumo")
        } else if t.hasPrefix("echo ") {
            log.append(String(t.dropFirst(5)))
        } else if t == "uname" || t == "uname -a" {
            log.append("Lumo-Linux 1.0 iPhone arm64")
        } else if !t.isEmpty {
            log.append("bash: " + t + ": command not found")
        }
    }

    private func titleOf(_ w: DesktopWindow) -> String {
        switch w.kind {
        case .chat: return "chat"
        case .engine: return "engine"
        case .settings: return "settings"
        case .python: return "python"
        case .plugins: return "plugins"
        case .market: return "market"
        case .decor: return w.decor.isEmpty ? "app" : w.decor
        }
    }

    @ViewBuilder
    private func appContent(_ w: DesktopWindow) -> some View {
        switch w.kind {
        case .chat: NavigationStack { ChatView() }
        case .engine: NavigationStack { EngineView() }
        case .python: NavigationStack { PythonREPLView() }
        case .settings: NavigationStack { SettingsHubView() }
        case .plugins: NavigationStack { PluginHubView() }
        case .market: NavigationStack { DSHMarketView() }
        case .decor: DecorAppHost(name: w.decor)
        }
    }
}
