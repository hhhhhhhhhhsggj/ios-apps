import SwiftUI

/// Linux 终端桌面：黑底绿字，用命令打开窗口
@MainActor
struct LinuxDesktop: View {
    @EnvironmentObject private var st: AppState

    struct Win: Identifiable {
        let id = UUID()
        var kind: AppWindow.Kind
        var decor: String = ""
        var pos: CGPoint = .zero
    }
    @State private var wins: [Win] = []
    @State private var dragBase: CGPoint?
    @State private var winSize: CGSize = .zero
    @State private var winSizeBase: CGSize?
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
        "内置命令：help / ls / date / whoami / echo / uname / clear"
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
            ZStack {
                bg.ignoresSafeArea()

                VStack(spacing: 0) {
                    // 终端内容
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(0..<log.count, id: \.self) { i in
                                Text(log[i])
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(i < 2 ? .white : fg)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            HStack(spacing: 4) {
                                Text("lumo@iphone").foregroundStyle(green)
                                Text(":").foregroundStyle(fg)
                                Text("~").foregroundStyle(Color(red: 0.4, green: 0.6, blue: 0.95))
                                Text("$").foregroundStyle(fg)
                                TextField("", text: $input)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(fg)
                                    .tint(green)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .onSubmit { run(input) }
                            }
                            .font(.system(size: 12, design: .monospaced))
                        }
                        .padding(12)
                    }
                    .background(bg)
                }

                ForEach(wins) { w in
                    windowView(w, screen: geo.size)
                }
            }
        }
    }

    private func run(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        log.append("lumo@iphone:~$ " + text)
        input = ""
        if let c = cmds.first(where: { $0.cmd == t }) {
            withAnimation(.easeInOut(duration: 0.15)) {
                if wins.contains(where: { $0.kind == c.kind && $0.decor == c.decor }) {
                    // 已有 → 置顶
                    if let i = wins.firstIndex(where: { $0.kind == c.kind && $0.decor == c.decor }) {
                        let w = wins.remove(at: i); wins.append(w)
                    }
                } else {
                    wins.append(Win(kind: c.kind, decor: c.decor))
                }
            }
        } else if t == "clear" {
            log = []
        } else if t == "help" {
            log.append("命令：" + cmds.map { $0.cmd }.joined(separator: " "))
            log.append("内置：help / ls / date / whoami / echo / uname / clear")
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

    private func titleOf(_ w: Win) -> String {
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

    private func windowView(_ w: Win, screen: CGSize) -> some View {
        let m = DesktopMetrics(w: screen.width, h: screen.height)
        let width = winSize.width > 0 ? min(winSize.width, screen.width - m.s(24)) : min(screen.width - m.s(24), 600)
        let height = winSize.height > 0 ? min(winSize.height, screen.height - m.s(40)) : screen.height - m.s(64)
        let cx = screen.width / 2 + w.pos.x
        let cy = screen.height / 2 + w.pos.y

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("╭─ " + titleOf(w))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(green)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        wins.removeAll { $0.id == w.id }
                    }
                } label: {
                    Text("[x]")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(red: 0.09, green: 0.10, blue: 0.11))
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { v in
                        if dragBase == nil { dragBase = w.pos }
                        let base = dragBase ?? .zero
                        if let i = wins.firstIndex(where: { $0.id == w.id }) {
                            wins[i].pos = CGPoint(x: base.x + v.translation.width,
                                                  y: base.y + v.translation.height)
                        }
                    }
                    .onEnded { _ in dragBase = nil }
            )

            content(w)
        }
        .frame(width: width, height: height)
        .background(Color(red: 0.05, green: 0.055, blue: 0.06))
        .overlay(Rectangle().stroke(green.opacity(0.4), lineWidth: 1))
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(green)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
                .gesture(DragGesture().onChanged { v in
                    if winSizeBase == nil { winSizeBase = CGSize(width: width, height: height) }
                    let b = winSizeBase ?? CGSize(width: width, height: height)
                    winSize = CGSize(width: max(m.s(260), b.width + v.translation.width),
                                     height: max(m.s(200), b.height + v.translation.height))
                }.onEnded { _ in winSizeBase = nil })
        }
        .position(x: cx, y: cy)
        .zIndex(Double(wins.firstIndex { $0.id == w.id } ?? 0))
    }

    @ViewBuilder
    private func content(_ w: Win) -> some View {
        Group {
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
        .preferredColorScheme(.dark)
    }
}
