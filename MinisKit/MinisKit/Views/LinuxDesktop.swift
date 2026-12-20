import SwiftUI

/// Linux 终端桌面：黑底绿字；每个窗口独立大小 / 位置 / 字体。
/// 背景终端有三种互不串台的模式：
///   AI 对话（ChatEngine.shared，st.messages 流式 + 工具状态 + 停止 + /resume）
///   命令（本终端独立的 ConsoleInterpreter，真实命令）
///   代码（多行 Python，PythonRunner）
/// 自然语言不会进解释器；权限沿用全局 ToolAccess.level。
@MainActor
struct LinuxDesktop: View {
    @EnvironmentObject private var st: AppState
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var term = LinuxTerminalSession()
    @ObservedObject private var chat = ChatEngine.shared
    @ObservedObject private var python = PythonRunner.shared

    @State private var wins: [DesktopWindow] = []
    @State private var mode: LinuxTerminalMode = .command
    @State private var cmdInput = ""
    @State private var aiInput = ""
    @FocusState private var typing: Bool

    /// 全局「清晰流畅」模式（默认 true）：桌面动效一并收敛
    @AppStorage("pref.crisp") private var crisp = true
    @AppStorage("pref.permLevel") private var permLevel = 1

    private let bg = LinuxTermColor.bg
    private let fg = LinuxTermColor.fg
    private let green = LinuxTermColor.green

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

    private let quickCommands = ["ls", "pwd", "help", "cat ", "python ", "js ", "date", "clear"]

    /// 清晰流畅或系统减弱动态：窗口动效降到最低
    private var motionReduce: Bool { reduceMotion || crisp }
    private var windowAnim: Animation? { crisp ? nil : DesktopMotion.window(motionReduce) }

    var body: some View {
        GeometryReader { geo in
            let portrait = DesktopLayoutMode.portrait(verticalSizeClass)
            let m = DesktopMetrics(w: geo.size.width, h: geo.size.height, portrait: portrait)
            let inset = m.s(6)
            let bar: CGFloat = 40
            let work = CGRect(x: inset,
                              y: bar,
                              width: max(180, geo.size.width - inset * 2),
                              height: max(110, geo.size.height - inset - bar))

            ZStack(alignment: .topLeading) {
                terminal(m: m, size: CGSize(width: geo.size.width, height: max(1, geo.size.height - bar)))
                    .offset(y: bar)

                ForEach(wins) { w in
                    DesktopWindowFrame(
                        window: displayed(w, vertical: portrait),
                        style: .linux,
                        title: titleOf(w),
                        m: m,
                        workArea: work,
                        active: wins.desktopIsActive(w.id),
                        cascade: wins.firstIndex(where: { $0.id == w.id }) ?? 0,
                        onFocus: { wins.desktopFocus(w.id) },
                        onClose: { withAnimation(windowAnim) { wins.desktopClose(w.id) } },
                        onMove: { c in update(w.id, portrait, c, nil) },
                        onResize: { sz, c in update(w.id, portrait, c, sz) },
                        onZoom: { withAnimation(windowAnim) { toggleZoom(w.id, portrait) } },
                        onFont: { s in wins.desktopFont(w.id, scale: s) }
                    ) {
                        appContent(w)
                    }
                    .zIndex(wins.desktopZIndex(w.id) + 1)
                    .desktopWindowSlot(active: wins.desktopIsActive(w.id), portrait: portrait)
                    .transition(DesktopMotion.windowTransition(
                        motionReduce, insertion: .scale(scale: 0.96).combined(with: .opacity)))
                }

                topBar(m: m, portrait: portrait)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(name: "desktop")
            .animation(crisp ? nil : DesktopMotion.layout(motionReduce), value: portrait)
            .animation(crisp ? nil : DesktopMotion.window(motionReduce), value: wins.last?.id)
        }
        .background { bg.ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .tint(green)
    }

    // MARK: 顶栏

    private func topBar(m: DesktopMetrics, portrait: Bool) -> some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(cmds, id: \.cmd) { item in
                    Button(item.cmd) { openApp(item.cmd) }
                }
            } label: { Label("应用", systemImage: "square.grid.2x2").font(.caption.bold()) }
            if !wins.isEmpty {
                Menu {
                    ForEach(wins) { win in Button(titleOf(win)) { wins.desktopFocus(win.id) } }
                } label: { Label("窗口", systemImage: "rectangle.on.rectangle").font(.caption.bold()) }
                Button { resetWindow(portrait) } label: { Image(systemName: "arrow.counterclockwise") }.accessibilityLabel("窗口居中复位")
            }
            Spacer(minLength: 2)
            exitButton(m: m)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(bg)
        .zIndex(700)
    }

    private func displayed(_ win: DesktopWindow, vertical: Bool) -> DesktopWindow {
        var w = win
        if vertical { w.center = win.portraitCenter; w.size = win.portraitSize; w.zoomed = win.portraitZoomed }
        return w
    }

    private func update(_ id: UUID, _ portrait: Bool, _ c: CGPoint, _ size: CGSize?) {
        guard let i = wins.firstIndex(where: { $0.id == id }) else { return }
        if portrait {
            wins[i].portraitCenter = c
            if let size { wins[i].portraitSize = size }
        } else {
            wins[i].center = c
            if let size { wins[i].size = size }
        }
    }

    private func toggleZoom(_ id: UUID, _ portrait: Bool) {
        guard let i = wins.firstIndex(where: { $0.id == id }) else { return }
        if portrait { wins[i].portraitZoomed.toggle() } else { wins.desktopZoom(id) }
        wins.desktopFocus(id)
    }

    private func resetWindow(_ portrait: Bool) {
        guard let i = wins.indices.last else { return }
        if portrait {
            wins[i].portraitCenter = nil; wins[i].portraitSize = nil; wins[i].portraitZoomed = false
        } else {
            wins[i].center = nil; wins[i].size = nil; wins[i].zoomed = false
            wins[i].savedSize = nil; wins[i].savedCenter = nil
        }
    }

    // MARK: 终端（模式条 + 记录 + 输入）

    private func terminal(m: DesktopMetrics, size: CGSize) -> some View {
        VStack(spacing: 0) {
            modeBar(m)
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.6)
            pane(m)
            // AI 终端小窗：只在 AI 对话模式露出，跟随当前会话的真实命令；命令/代码模式不显示
            TerminalPeek(isActive: mode == .chat, compact: true)
            inputBar(m)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(bg)
        .clipped()
    }

    @ViewBuilder
    private func pane(_ m: DesktopMetrics) -> some View {
        let fs = max(11, m.smallFont)
        switch mode {
        case .chat:
            LinuxChatTranscript(fontSize: fs, calm: motionReduce)
        case .command:
            LinuxLogView(lines: term.cmdLog, fontSize: fs, calm: motionReduce)
        case .code:
            LinuxLogView(lines: term.codeLog, fontSize: fs, calm: motionReduce)
        }
    }

    private func modeBar(_ m: DesktopMetrics) -> some View {
        let fs = max(11, m.smallFont)
        return HStack(spacing: 6) {
            ForEach(LinuxTerminalMode.allCases) { item in
                let on = (item == mode)
                Button { switchMode(item) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: item.symbol)
                            .font(.system(size: max(9, fs - 2), weight: .semibold))
                        Text(item.label)
                            .font(ThemeFonts.mono(fs, weight: on ? .bold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(on ? Color.black : item.accent.opacity(0.92))
                    .padding(.horizontal, m.s(8))
                    .padding(.vertical, m.s(5))
                    .background { Capsule().fill(on ? item.accent : Color.white.opacity(0.06)) }
                    .overlay {
                        Capsule().strokeBorder(item.accent.opacity(on ? 0 : 0.35), lineWidth: 0.8)
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.label + (on ? "，当前模式" : ""))
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : [.isButton])
            }
            Spacer(minLength: 4)
            modeStatus(m, fs: fs)
            // 键盘可达：任何模式下都能一键收起键盘（竖屏输入区被键盘压缩时可脱身）
            if typing {
                Button { typing = false } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.system(size: max(12, fs + 1), weight: .semibold))
                        .foregroundStyle(fg.opacity(0.85))
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起键盘")
            }
        }
        .padding(.horizontal, m.s(10))
        .padding(.vertical, m.s(6))
        .frame(minHeight: 34)
        .background(Color.white.opacity(0.03))
    }

    @ViewBuilder
    private func modeStatus(_ m: DesktopMetrics, fs: CGFloat) -> some View {
        switch mode {
        case .chat:
            HStack(spacing: 4) {
                Circle()
                    .fill(chat.running ? LinuxTermColor.amber
                          : (st.current == nil ? LinuxTermColor.red : green))
                    .frame(width: 6, height: 6)
                Text(chat.running ? "运行中…" : (st.current?.model ?? "未配置模型"))
                    .font(ThemeFonts.mono(max(10, fs - 1)))
                    .foregroundStyle(fg.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(chat.running ? "AI 运行中" : "当前模型 \(st.current?.model ?? "未配置")")
        case .command:
            HStack(spacing: 5) {
                Text("权限:\(permName)")
                    .foregroundStyle(permColor)
                Text(term.cwd == "/" ? "work/" : "work" + term.cwd)
                    .foregroundStyle(fg.opacity(0.7))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .font(ThemeFonts.mono(max(10, fs - 1)))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("权限 \(permName)，当前目录 work\(term.cwd)")
        case .code:
            Text("Python " + pythonShortState)
                .font(ThemeFonts.mono(max(10, fs - 1)))
                .foregroundStyle(fg.opacity(0.7))
                .lineLimit(1)
                .accessibilityLabel("Python 运行时" + pythonShortState)
        }
    }

    private var permLevelSafe: Int {
        ToolAccess.labels.indices.contains(permLevel) ? permLevel : 0
    }

    private var permName: String {
        ToolAccess.labels.indices.contains(permLevelSafe) ? ToolAccess.labels[permLevelSafe] : "只读"
    }

    private var permColor: Color {
        switch permLevelSafe {
        case 0: return LinuxTermColor.red
        case 1: return green
        default: return LinuxTermColor.violet
        }
    }

    private var pythonShortState: String {
        switch python.state {
        case .idle: return "未启动"
        case .loading: return "加载中…"
        case .ready: return "就绪"
        case .failed: return "不可用"
        }
    }

    // MARK: 输入区

    @ViewBuilder
    private func inputBar(_ m: DesktopMetrics) -> some View {
        switch mode {
        case .chat: aiBar(m)
        case .command: commandBar(m)
        case .code: codeBar(m)
        }
    }

    private var canSubmitCommand: Bool {
        !cmdInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !term.busy
    }

    private var canSubmitAI: Bool {
        !aiInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func commandBar(_ m: DesktopMetrics) -> some View {
        let fs = max(11, m.smallFont)
        return VStack(spacing: 0) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.6)

            if let s = term.suggestedAI {
                Button { promoteToAI(s) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles").font(.system(size: max(10, fs - 1)))
                        Text("已拦下 · 发给 AI：").lineLimit(1)
                        Text(s)
                            .foregroundStyle(Color.white.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 2)
                        Image(systemName: "arrow.right")
                    }
                    .font(ThemeFonts.mono(max(10, fs - 1)))
                    .foregroundStyle(LinuxTermColor.cyan)
                    .padding(.horizontal, m.s(10))
                    .padding(.vertical, m.s(6))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinuxTermColor.cyan.opacity(0.12))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("把这句发给 AI 对话")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(quickCommands, id: \.self) { q in
                        Button { useQuick(q) } label: {
                            Text(q.trimmingCharacters(in: .whitespaces))
                                .font(ThemeFonts.mono(max(10, fs - 1)))
                                .foregroundStyle(green.opacity(0.92))
                                .padding(.horizontal, m.s(7))
                                .padding(.vertical, m.s(4))
                                .background(Color.white.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 5))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(green.opacity(0.25), lineWidth: 0.7)
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(term.busy)
                        .accessibilityLabel("快捷输入 \(q)")
                    }
                    if term.busy {
                        HStack(spacing: 4) {
                            if motionReduce {
                                Text("…")
                            } else {
                                ProgressView().controlSize(.mini).tint(green)
                            }
                            Text("运行中…")
                        }
                        .font(ThemeFonts.mono(max(10, fs - 1)))
                        .foregroundStyle(green)
                        .accessibilityLabel("命令运行中")
                    }
                }
                .padding(.horizontal, m.s(10))
                .padding(.vertical, m.s(5))
            }

            HStack(spacing: 4) {
                Text("lumo@iphone").foregroundStyle(green)
                Text(":").foregroundStyle(fg)
                Text(term.cwd == "/" ? "~" : term.cwd)
                    .foregroundStyle(LinuxTermColor.cyan)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: m.s(88), alignment: .leading)
                Text("$").foregroundStyle(fg)
                TextField("输入命令（聊天请切到 AI 对话）", text: $cmdInput)
                    .focused($typing)
                    .font(ThemeFonts.mono(fs))
                    .foregroundStyle(fg)
                    .tint(green)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.send)
                    .onSubmit { submitCommand() }
                Button { submitCommand() } label: {
                    Image(systemName: canSubmitCommand ? "arrow.up.circle.fill" : "arrow.up.circle")
                        .font(.system(size: max(20, fs + 8), weight: .semibold))
                        .foregroundStyle(canSubmitCommand ? green : LinuxTermColor.dim)
                }
                .buttonStyle(.plain)
                .disabled(!canSubmitCommand)
                .accessibilityLabel("执行命令")
            }
            .font(ThemeFonts.mono(fs))
            .padding(.horizontal, m.s(10))
            .padding(.vertical, m.s(7))
        }
        .background(Color.white.opacity(0.035))
    }

    private func aiBar(_ m: DesktopMetrics) -> some View {
        let fs = max(11, m.smallFont)
        let running = chat.running
        return VStack(spacing: 0) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.6)

            if let note = term.aiNotice {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle").font(.system(size: max(9, fs - 2)))
                    Text(note)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { term.dismissNotice() } label: {
                        Image(systemName: "xmark").font(.system(size: max(9, fs - 2)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭提示")
                }
                .font(ThemeFonts.mono(max(10, fs - 1)))
                .foregroundStyle(LinuxTermColor.cyan.opacity(0.92))
                .padding(.horizontal, m.s(10))
                .padding(.vertical, m.s(5))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinuxTermColor.cyan.opacity(0.08))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    aiChip("/resume", "继续中断的任务") { term.resumeAI(st) }
                    aiChip("/stop", "打断运行") { term.stopAI(st) }
                    aiChip("/help", "提示") { _ = term.handleAISlash("/help", st: st) }
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: max(9, fs - 2)))
                        Text(running ? "AI 运行中，可停止" : "回车发送给 AI")
                    }
                    .font(ThemeFonts.mono(max(10, fs - 1)))
                    .foregroundStyle(fg.opacity(0.55))
                    .lineLimit(1)
                }
                .padding(.horizontal, m.s(10))
                .padding(.vertical, m.s(5))
            }

            HStack(spacing: 5) {
                Text("ai❯")
                    .foregroundStyle(LinuxTermColor.cyan)
                    .font(ThemeFonts.mono(fs, weight: .bold))
                TextField("/resume 继续 · 直接输入问题回车发给 AI", text: $aiInput)
                    .focused($typing)
                    .font(ThemeFonts.mono(fs))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .tint(LinuxTermColor.cyan)
                    .submitLabel(.send)
                    .onSubmit { submitAI() }
                if running {
                    Button { term.stopAI(st) } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "stop.fill").font(.system(size: max(9, fs - 2)))
                            Text("停止").font(ThemeFonts.mono(fs, weight: .bold))
                        }
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, m.s(8))
                        .padding(.vertical, m.s(6))
                        .background(Capsule().fill(LinuxTermColor.red))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("停止 AI")
                } else {
                    Button { submitAI() } label: {
                        Image(systemName: canSubmitAI ? "arrow.up.circle.fill" : "arrow.up.circle")
                            .font(.system(size: max(20, fs + 8), weight: .semibold))
                            .foregroundStyle(canSubmitAI ? LinuxTermColor.cyan : LinuxTermColor.dim)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmitAI)
                    .accessibilityLabel("发送给 AI")
                }
            }
            .font(ThemeFonts.mono(fs))
            .padding(.horizontal, m.s(10))
            .padding(.vertical, m.s(7))
        }
        .background(Color.white.opacity(0.035))
    }

    private func aiChip(_ title: String, _ hint: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(ThemeFonts.mono(max(10, 10)))
                .foregroundStyle(LinuxTermColor.cyan.opacity(0.92))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(LinuxTermColor.cyan.opacity(0.25), lineWidth: 0.7)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) \(hint)")
    }

    private func codeBar(_ m: DesktopMetrics) -> some View {
        let fs = max(11, m.smallFont)
        let editorH = min(m.s(120), max(72, m.s(96)))
        return VStack(spacing: 0) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.6)

            HStack(spacing: 6) {
                Text(">>> Python")
                    .foregroundStyle(LinuxTermColor.amber)
                    .lineLimit(1)
                    .fixedSize()
                Text("只在这里运行，不当聊天发送")
                    .foregroundStyle(fg.opacity(0.55))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button { term.code = "" } label: {
                    Text("清空")
                        .font(ThemeFonts.mono(max(10, fs - 1)))
                        .foregroundStyle(fg.opacity(0.8))
                        .padding(.vertical, m.s(4))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空代码")
                Button { term.clearCode() } label: {
                    Text("清屏")
                        .font(ThemeFonts.mono(max(10, fs - 1)))
                        .foregroundStyle(fg.opacity(0.8))
                        .padding(.vertical, m.s(4))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空输出")
                Button { term.runCode() } label: {
                    HStack(spacing: 3) {
                        Image(systemName: term.busy ? "hourglass" : "play.fill")
                            .font(.system(size: max(9, fs - 2)))
                        Text(term.busy ? "运行中" : "运行")
                            .font(ThemeFonts.mono(fs, weight: .bold))
                    }
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, m.s(8))
                    .padding(.vertical, m.s(5))
                    .background(Capsule().fill(term.busy ? LinuxTermColor.dim : LinuxTermColor.amber))
                }
                .buttonStyle(.plain)
                .disabled(term.busy || term.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("运行 Python 代码")
            }
            .font(ThemeFonts.mono(max(10, fs - 1)))
            .padding(.horizontal, m.s(10))
            .padding(.vertical, m.s(5))

            ZStack(alignment: .topLeading) {
                TextEditor(text: $term.code)
                    .font(ThemeFonts.mono(fs))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .tint(LinuxTermColor.amber)
                    .scrollContentBackground(.hidden)
                    .background(Color.black.opacity(0.35))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .disabled(term.busy)
                    .padding(.horizontal, m.s(6))
                if term.code.isEmpty {
                    Text("在这里写多行 Python，例如 print(\"hi\")")
                        .font(ThemeFonts.mono(fs))
                        .foregroundStyle(LinuxTermColor.dim)
                        .padding(.horizontal, m.s(12))
                        .padding(.vertical, m.s(10))
                        .allowsHitTesting(false)
                }
            }
            .frame(height: editorH)
        }
        .background(Color.white.opacity(0.035))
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
        .frame(minHeight: 36)
    }

    // MARK: 模式切换与共用动作

    private func switchMode(_ next: LinuxTerminalMode) {
        guard next != mode else { return }
        // 收起键盘：避免上一模式的草稿被当成这一模式的输入提交
        typing = false
        mode = next
    }

    private func openApp(_ cmd: String) {
        guard let c = cmds.first(where: { $0.cmd == cmd }) else { return }
        typing = false
        withAnimation(windowAnim) {
            wins.desktopOpen(c.kind, decor: c.decor)
        }
    }

    // MARK: 命令模式

    private func useQuick(_ q: String) {
        guard !term.busy else { return }
        if q == "clear" {
            cmdInput = ""
            term.clearCommand()
            return
        }
        if q == "help" {
            cmdInput = ""
            term.runCommand("help")
            return
        }
        cmdInput = q
        typing = true
    }

    private func submitCommand() {
        let raw = cmdInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !term.busy else { return }
        let lower = raw.lowercased()
        term.suggestedAI = nil

        // 1) 桌面应用（单条命令名）
        if cmds.contains(where: { $0.cmd == lower }) {
            cmdInput = ""
            term.appendCommand(.note, "› 打开 \(lower) 窗口")
            openApp(lower)
            return
        }
        // 2) 退出
        if ["exit", "logout", "quit"].contains(lower) {
            let prompt = term.cwd == "/" ? "~" : term.cwd
            term.appendCommand(.input, "lumo@iphone:\(prompt)$ \(raw)")
            term.appendCommand(.note, "logout")
            cmdInput = ""
            typing = false
            DesktopExit.leave()
            return
        }
        // 3) 只清本终端的命令记录（不动 Console.shared 的日志）
        if lower == "clear" {
            cmdInput = ""
            term.clearCommand()
            return
        }
        // 4) 自然语言绝不当命令执行：保留输入 + 给「发给 AI」入口
        if LinuxTerminalSession.looksLikeNaturalLanguage(raw) {
            term.refuseAsNaturalLanguage(raw)
            return
        }
        // 5) 真实命令交给本终端独立解释器
        cmdInput = ""
        term.runCommand(raw)
    }

    /// 命令模式拦下的那句话，一键转到 AI 对话模式发送
    private func promoteToAI(_ text: String) {
        term.suggestedAI = nil
        cmdInput = ""
        aiInput = text
        mode = .chat
        typing = false
        // 等新模式的输入框挂上再聚焦
        Task { @MainActor in
            typing = true
        }
    }

    // MARK: AI 对话模式

    private func submitAI() {
        let raw = aiInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if term.handleAISlash(raw, st: st) {
            aiInput = ""
            return
        }
        if chat.running {
            term.aiNotice = "AI 正在运行：等它结束，或点「停止」/ 输入 /stop。"
            return
        }
        aiInput = ""
        term.sendToAI(raw, st: st)
    }

    // MARK: 窗口标题与内容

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
