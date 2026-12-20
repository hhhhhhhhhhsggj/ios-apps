import SwiftUI

// MARK: - Linux 终端：模式 / 配色 / 会话 / 记录视图
//
// 三种模式各自独立，互不串台：
//   • AI 对话：只走 ChatEngine.shared（send / stop / resume），记录就是 st.messages，
//              流式显示正文、思考与工具状态；发送时临时借用 draft，发完立刻还原。
//   • 命令：  只走本文件里独立的 ConsoleInterpreter 实例（root = work/），记录只写 cmdLog，
//              不碰 Console.shared 的 lines / history / cwd。
//   • 代码：  多行 Python 走 PythonRunner.shared，记录只写 codeLog。
// 权限沿用全局 ToolAccess.level（只读 / 标准 / 完全，设置 → 工具箱切换），
// 终端自己不存权限、也不给任何越权后门。
// 自然语言在命令 / 代码模式都会被挡下并提示切到「AI 对话」，绝不当成命令或代码执行。

// MARK: 模式

enum LinuxTerminalMode: String, CaseIterable, Identifiable {
    case chat, command, code

    var id: String { rawValue }

    var label: String {
        switch self {
        case .chat: return "AI 对话"
        case .command: return "命令"
        case .code: return "代码"
        }
    }

    var symbol: String {
        switch self {
        case .chat: return "sparkles"
        case .command: return "terminal"
        case .code: return "chevron.left.forwardslash.chevron.right"
        }
    }

    var accent: Color {
        switch self {
        case .chat: return LinuxTermColor.cyan
        case .command: return LinuxTermColor.green
        case .code: return LinuxTermColor.amber
        }
    }
}

// MARK: 配色（黑底终端）

enum LinuxTermColor {
    static let bg = Color(red: 0.03, green: 0.035, blue: 0.04)
    static let fg = Color(red: 0.75, green: 0.95, blue: 0.75)
    static let green = Color(red: 0.35, green: 0.90, blue: 0.45)
    static let cyan = Color(red: 0.45, green: 0.85, blue: 1.0)
    static let amber = Color(red: 1.0, green: 0.78, blue: 0.35)
    static let red = Color(red: 1.0, green: 0.48, blue: 0.42)
    static let violet = Color(red: 0.72, green: 0.58, blue: 1.0)
    static let dim = Color(red: 0.45, green: 0.55, blue: 0.48)
}

// MARK: 一行记录

struct LinuxTerminalLine: Identifiable, Equatable {
    enum Kind: Equatable { case input, output, error, note }
    let id = UUID()
    var kind: Kind
    var text: String
}

// MARK: 会话（命令日志 + 代码日志 + AI 桥接）

@MainActor
final class LinuxTerminalSession: ObservableObject {
    @Published var cmdLog: [LinuxTerminalLine] = []
    @Published var codeLog: [LinuxTerminalLine] = []
    @Published var cwd: String = "/"
    @Published var history: [String] = []
    @Published private(set) var busy = false
    /// AI 模式的临时提示（/ 命令说明、发送被拒原因），不写进对话记录
    @Published var aiNotice: String?
    /// 命令模式拦下的自然语言：给一个「发给 AI」的直达入口
    @Published var suggestedAI: String?
    /// 代码模式的多行编辑内容
    @Published var code: String = "print(\"hello from Lumo\")\n"

    /// 本终端独有的解释器：root 固定 work/，cwd / vars 只属于这里，与 Console.shared 完全隔离
    private let shell: ConsoleInterpreter
    private var task: Task<Void, Never>?
    private var codeRuns = 0

    init() {
        shell = ConsoleInterpreter(root: ToolRunnerWorkRoot.url)
        cwd = shell.cwd
        cmdLog = [
            LinuxTerminalLine(kind: .note, text: "Welcome to Lumo Linux 1.0 (tty1)"),
            LinuxTerminalLine(kind: .note, text: ""),
            LinuxTerminalLine(kind: .note, text: "顶部切换三种模式，各自独立记录、互不串台："),
            LinuxTerminalLine(kind: .note, text: "  AI 对话  直接和模型说话：回车发送，正文 + 工具状态实时流式显示；"),
            LinuxTerminalLine(kind: .note, text: "            运行中可停止；/resume 继续上次中断的任务，/stop 打断"),
            LinuxTerminalLine(kind: .note, text: "  命令     只跑真实命令：ls / cat a.txt / python 1+1 / js \"1+2\" / sh x.sh"),
            LinuxTerminalLine(kind: .note, text: "  代码     多行 Python，点「运行」执行"),
            LinuxTerminalLine(kind: .error, text: "自然语言不会当命令或代码执行，会被拦下并提示切到「AI 对话」。"),
            LinuxTerminalLine(kind: .output, text: "内置：help / ls / date / whoami / uname / echo / clear / exit"),
            LinuxTerminalLine(kind: .output, text: "桌面：chat / settings / engine / python / plugins / market / files / calendar / clock / calc / notes / terminal")
        ]
    }

    var permissionLabel: String {
        let l = toolLevel
        return ToolAccess.labels.indices.contains(l) ? ToolAccess.labels[l] : "只读"
    }

    /// 全局权限档位（0 只读 / 1 标准 / 2 完全），非法值按 0 处理
    var toolLevel: Int {
        let l = ToolAccess.level
        return ToolAccess.labels.indices.contains(l) ? l : 0
    }

    func dismissNotice() { aiNotice = nil }

    // MARK: 记录

    func appendCommand(_ kind: LinuxTerminalLine.Kind, _ text: String) {
        cmdLog.append(LinuxTerminalLine(kind: kind, text: text))
        if cmdLog.count > 900 { cmdLog.removeFirst(cmdLog.count - 900) }
    }

    func appendCode(_ kind: LinuxTerminalLine.Kind, _ text: String) {
        codeLog.append(LinuxTerminalLine(kind: kind, text: text))
        if codeLog.count > 600 { codeLog.removeFirst(codeLog.count - 600) }
    }

    func clearCommand() {
        cmdLog.removeAll()
        suggestedAI = nil
    }

    func clearCode() { codeLog.removeAll() }

    // MARK: 自然语言判定（命令模式）

    private static let knownCommands: Set<String> = [
        "help", "clear", "pwd", "cd", "ls", "cat", "head", "tail", "wc", "mkdir", "touch",
        "rm", "rmdir", "mv", "cp", "echo", "grep", "sed", "sort", "uniq", "tr", "base64",
        "sha256sum", "md5", "find", "tree", "stat", "du", "df", "diff", "which", "date",
        "env", "export", "set", "sh", "bash", "source", ".", "js", "curl", "python", "py",
        "python3", "selftest", "whoami", "uname", "exit", "logout", "quit"
    ]

    private static func isCJK(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x2E80...0x2FFF, 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }

    /// 看起来是自然语言（而不是命令）→ true：绝不送进解释器
    static func looksLikeNaturalLanguage(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        let words = t.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = words.first else { return false }
        // 首词就是已知命令（echo 你好 / cat 文件 / python 代码）→ 一定是命令，放行
        if knownCommands.contains(first.lowercased()) { return false }
        // 带路径 / 选项 / 赋值 / 引号 / 重定向的按命令处理，交给解释器判断
        for bad in ["/", "\\", "-", "=", "\"", "'", "|", ">", "<", "$"] where t.contains(bad) {
            return false
        }
        if t.unicodeScalars.contains(where: { isCJK($0) }) { return true }
        if let last = t.last, "?？!！。，,、；;：:".contains(last) { return true }
        // 三个词以上、首词是纯英文单词、又不带命令特征 → 像一句话
        let alpha = first.allSatisfy { $0.isLetter || $0 == "_" }
        return alpha && words.count >= 3
    }

    /// 代码模式：只有中文、又没有 Python 语法特征 → 当成自然语言挡下
    static func looksLikeProse(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        guard t.unicodeScalars.contains(where: { isCJK($0) }) else { return false }
        let strong: Set<Unicode.Scalar> = Set("()[]{}:=_#\"'".unicodeScalars)
        if t.unicodeScalars.contains(where: { strong.contains($0) }) { return false }
        let kws: Set<String> = ["print", "import", "from", "def", "class", "for", "while",
                                "if", "elif", "else", "return", "with", "lambda", "try",
                                "except", "yield", "raise", "assert", "async", "await",
                                "global", "pass", "break", "continue"]
        let words = Set(t.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") })
            .map { $0.lowercased() })
        if !kws.isDisjoint(with: words) { return false }
        return true
    }

    func refuseAsNaturalLanguage(_ raw: String) {
        let prompt = cwd == "/" ? "~" : cwd
        appendCommand(.input, "lumo@iphone:\(prompt)$ \(raw)")
        appendCommand(.error, "error: 这看起来是自然语言，不是命令，已拦下、没有执行。")
        appendCommand(.note, "→ 点上面的「发给 AI」或切到「AI 对话」模式再发送；要看命令列表输入 help。")
        suggestedAI = raw
    }

    // MARK: 权限（沿用全局 ToolAccess.level，只收不放）

    /// 这条命令需要的最低权限：0 只读 / 1 标准 / 2 完全
    static func requiredLevel(for raw: String) -> Int {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = t.split(whereSeparator: { $0 == " " || $0 == "\t" })
            .first.map { String($0).lowercased() } ?? ""
        if t.contains(">") { return 1 }                       // 重定向会写文件
        switch head {
        case "sh", "bash", "source", ".", "script_run": return 2
        case "python", "py", "python3", "js", "selftest": return 1
        case "mkdir", "touch", "rm", "rmdir", "mv", "cp": return 1
        case "sed": return t.contains("-i") ? 1 : 0
        case "pwd", "cd", "ls", "cat", "head", "tail", "wc", "echo", "grep", "sort", "uniq",
             "tr", "base64", "sha256sum", "md5", "find", "tree", "stat", "du", "df", "diff",
             "which", "date", "env", "export", "set", "curl", "help", "whoami", "uname":
            return 0
        default:
            return 1
        }
    }

    // MARK: 命令模式执行

    private func ownHelp() -> String {
        [
            "模式：AI 对话（聊天 + 工具）· 命令（真实命令）· 代码（多行 Python）",
            "命令根目录是 work/：「~」= work，「cd scripts」= work/scripts，路径出不去 work/。",
            "只读权限只能跑查询类命令；写文件、python、js 要「标准」；sh 脚本要「完全」。",
            "常用：ls · cat 文件 · echo 文本 · grep 关键词 . · mkdir / touch / rm · python 1+1 · js \"1+2\" · curl 网址",
            "桌面窗口：chat / settings / engine / python / plugins / market / files / calendar / clock / calc / notes / terminal",
            "模式切换在顶部；自然语言请用 AI 对话。更多内置命令可输入 help 后看 ConsoleInterpreter 的说明。"
        ].joined(separator: "\n")
    }

    func runCommand(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !busy else { return }
        let lower = line.lowercased()
        let prompt = cwd == "/" ? "~" : cwd
        suggestedAI = nil
        appendCommand(.input, "lumo@iphone:\(prompt)$ \(line)")
        if history.last != line { history.append(line) }
        if history.count > 200 { history.removeFirst(history.count - 200) }

        // 1) 全局权限
        let need = Self.requiredLevel(for: line)
        let level = toolLevel
        if level < need {
            let needName = ToolAccess.labels.indices.contains(need) ? ToolAccess.labels[need] : "标准"
            appendCommand(.error, "error: 当前权限「\(permissionLabel)」，这条需要「\(needName)」权限，未执行（设置 → 工具箱切换权限）。")
            return
        }

        // 2) 本地几条不依赖解释器的
        switch lower {
        case "whoami":
            appendCommand(.output, "lumo")
            return
        case "uname", "uname -a":
            appendCommand(.output, "Lumo-Linux 1.0 iPhone arm64")
            return
        case "help":
            appendCommand(.output, ownHelp())
            return
        default:
            break
        }

        // 3) 交给本终端独有的解释器（work/ 直连；越界路径、复合 shell 由它明确报错）
        busy = true
        task = Task { [weak self] in
            guard let self = self else { return }
            let out = await self.shell.run(line)
            if self.cwd != self.shell.cwd { self.cwd = self.shell.cwd }
            if !out.isEmpty {
                let kind: LinuxTerminalLine.Kind = out.hasPrefix("error:") ? .error : .output
                self.appendCommand(kind, out)
            }
            self.busy = false
            self.task = nil
        }
    }

    // MARK: 代码模式执行（多行 Python）

    func runCode() {
        let src = code
        let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            appendCode(.error, "error: 代码是空的，没有运行。")
            return
        }
        guard !busy else { return }
        if Self.looksLikeProse(src) {
            appendCode(.error, "error: 这段内容像自然语言，不是 Python 代码，已拒绝执行。要聊天请切到「AI 对话」。")
            return
        }
        let need = 1
        let level = toolLevel
        guard level >= need else {
            let needName = ToolAccess.labels.indices.contains(need) ? ToolAccess.labels[need] : "标准"
            appendCode(.error, "error: 当前权限「\(permissionLabel)」，运行 Python 需要「\(needName)」权限。")
            return
        }
        busy = true
        codeRuns += 1
        let rows = trimmed.split(whereSeparator: { $0.isNewline }).count
        appendCode(.input, ">>> #\(codeRuns) 运行 Python（\(rows) 行）")
        task = Task { [weak self] in
            guard let self = self else { return }
            let out = await PythonRunner.shared.run(src)
            let kind: LinuxTerminalLine.Kind = out.hasPrefix("error:") ? .error : .output
            self.appendCode(kind, out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(没有输出)" : out)
            self.busy = false
            self.task = nil
        }
    }

    // MARK: AI 对话（只走 ChatEngine.shared，记录就是 st.messages）

    /// 发给模型：发送前后都保住 ChatEngine 里原本的 draft（临时占用，发完立刻还原）
    @discardableResult
    func sendToAI(_ text: String, st: AppState) -> Bool {
        let chat = ChatEngine.shared
        guard !chat.running else {
            aiNotice = "AI 正在运行：先停止，或等它结束再发。"
            return false
        }
        let keep = chat.draft
        chat.draft = text
        chat.send(st)
        chat.draft = keep          // draft 还原：ChatView 里没发出去的草稿不受影响
        aiNotice = nil
        return true
    }

    func stopAI(_ st: AppState) {
        guard ChatEngine.shared.running else {
            aiNotice = "当前没有正在运行的 AI 任务。"
            return
        }
        ChatEngine.shared.stop(st)
        aiNotice = "已停止。"
    }

    /// /resume：继续上一次被打断的任务（ChatEngine.shared.resume 由对话页实现）
    func resumeAI(_ st: AppState) {
        guard !ChatEngine.shared.running else {
            aiNotice = "AI 正在运行，不需要 resume。"
            return
        }
        ChatEngine.shared.resume(st)
        aiNotice = "已请求继续上一次的任务。"
    }

    /// AI 模式的 / 指令在本地处理；返回 true 表示已处理，不要再发给模型
    func handleAISlash(_ raw: String, st: AppState) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("/") else { return false }
        let cmd = t.split(whereSeparator: { $0 == " " || $0 == "\t" })
            .first.map { String($0).lowercased() } ?? ""
        switch cmd {
        case "/resume", "/continue":
            resumeAI(st)
        case "/stop", "/cancel":
            stopAI(st)
        case "/help", "/?":
            aiNotice = "可用：/resume 继续上次中断的任务 · /stop 停止运行 · /help 本提示；其他内容直接回车发给 AI。"
        default:
            aiNotice = "未知指令 \(cmd)：可用 /resume、/stop、/help；普通问题不用加 /。"
        }
        return true
    }
}

// MARK: - AI 对话记录（直接读 st.messages，流式）

@MainActor
struct LinuxChatTranscript: View {
    @EnvironmentObject private var st: AppState
    @ObservedObject private var chat = ChatEngine.shared

    let fontSize: CGFloat
    let calm: Bool

    private var bottomID: String { "lumo.linux.chat.bottom" }
    /// 终端只画最近这些条，完整记录在「对话」页
    private var tail: Int { 40 }

    private var doneToolIDs: Set<String> {
        Set(st.messages.compactMap { $0.role == .tool ? $0.toolCallID : nil })
    }

    private var pendingTools: [String] {
        guard st.busy || chat.running else { return [] }
        guard let last = st.messages.last(where: { $0.role == .assistant }) else { return [] }
        let done = doneToolIDs
        return last.toolCalls.filter { !done.contains($0.id) }.map { ToolGuide.title($0.name) }
    }

    private var shown: [ChatMessage] { Array(st.messages.suffix(tail)) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if st.messages.count > tail {
                        Text("… 上面还有 \(st.messages.count - tail) 条，完整记录见「对话」页")
                            .font(ThemeFonts.mono(max(9, fontSize - 1)))
                            .foregroundStyle(LinuxTermColor.dim)
                    }
                    if st.messages.isEmpty {
                        emptyHint
                    }
                    ForEach(shown) { msg in
                        row(msg)
                    }
                    if st.busy || chat.running {
                        statusRow
                    }
                    Color.clear.frame(height: 1).id(bottomID)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: st.messages.count) { _, _ in scroll(proxy) }
            .onChange(of: st.messages.last?.text) { _, _ in scroll(proxy) }
            .onChange(of: st.statusText) { _, _ in scroll(proxy) }
            .onChange(of: chat.running) { _, _ in scroll(proxy) }
            .onAppear { scroll(proxy) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 行

    @ViewBuilder
    private func row(_ msg: ChatMessage) -> some View {
        switch msg.role {
        case .user:
            HStack(alignment: .top, spacing: 5) {
                Text("you›")
                    .font(ThemeFonts.mono(fontSize, weight: .bold))
                    .foregroundStyle(LinuxTermColor.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(msg.text.isEmpty ? "（附件）" : msg.text)
                        .font(ThemeFonts.mono(fontSize))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if msg.imageData != nil || msg.fileText != nil {
                        Text(msg.imageData != nil ? "[图片]" : "[文件 \(msg.fileName ?? "")]")
                            .font(ThemeFonts.mono(max(9, fontSize - 1)))
                            .foregroundStyle(LinuxTermColor.dim)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .assistant:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("ai❯")
                        .font(ThemeFonts.mono(fontSize, weight: .bold))
                        .foregroundStyle(LinuxTermColor.green)
                    if let origin = msg.localOrigin {
                        Text(origin == "manual" ? "手动插入" : (origin == "ai_say" ? "AI 进度" : "本地提示"))
                            .font(ThemeFonts.mono(max(9, fontSize - 1)))
                            .foregroundStyle(LinuxTermColor.amber)
                    }
                }
                if let r = msg.reasoning, !r.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("思考：" + String(r.suffix(240)))
                        .font(ThemeFonts.mono(max(9, fontSize - 1)))
                        .foregroundStyle(LinuxTermColor.dim)
                        .lineLimit(3)
                }
                if !msg.text.isEmpty {
                    Text(msg.text)
                        .font(ThemeFonts.mono(fontSize))
                        .foregroundStyle(LinuxTermColor.fg)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(msg.toolCalls) { tc in
                    toolStatus(tc)
                }
            }
            .padding(.leading, 8)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(LinuxTermColor.green.opacity(0.35))
                    .frame(width: 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .tool:
            HStack(spacing: 5) {
                Text(toolFailed(msg) ? "×" : "✓")
                    .foregroundStyle(toolFailed(msg) ? LinuxTermColor.red : LinuxTermColor.green)
                Text(ToolGuide.title(msg.toolName ?? "tool"))
                    .foregroundStyle(LinuxTermColor.fg.opacity(0.85))
                    .lineLimit(1)
                if let ms = msg.elapsedMS {
                    Text(ms < 1000 ? "\(ms)ms" : String(format: "%.1fs", Double(ms) / 1000))
                        .foregroundStyle(LinuxTermColor.dim)
                }
                Spacer(minLength: 0)
            }
            .font(ThemeFonts.mono(max(9, fontSize - 1)))
            .padding(.leading, 16)
            .frame(maxWidth: .infinity, alignment: .leading)

        case .system:
            Text("· " + msg.text)
                .font(ThemeFonts.mono(max(9, fontSize - 1)))
                .foregroundStyle(LinuxTermColor.dim)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func toolFailed(_ msg: ChatMessage) -> Bool {
        let t = msg.text.lowercased()
        return t.hasPrefix("error:") || t.contains("\nerror:") || msg.text.hasPrefix("⚠️")
    }

    private func toolStatus(_ tc: ToolCall) -> some View {
        let done = doneToolIDs.contains(tc.id)
        let working = st.busy || chat.running
        let mark = done ? "✓" : (working ? "…" : "·")
        let state = done ? "完成" : (working ? "进行中" : "未执行")
        let tint: Color = done ? LinuxTermColor.green : (working ? LinuxTermColor.amber : LinuxTermColor.dim)
        return HStack(spacing: 5) {
            Text(mark).foregroundStyle(tint)
            Image(systemName: "wrench.fill").font(.system(size: max(8, fontSize - 2)))
            Text(ToolGuide.title(tc.name))
                .foregroundStyle(LinuxTermColor.fg.opacity(0.9))
                .lineLimit(1)
            Text(state).foregroundStyle(LinuxTermColor.dim)
            Spacer(minLength: 0)
        }
        .font(ThemeFonts.mono(max(9, fontSize - 1)))
    }

    private var statusRow: some View {
        let text = st.statusText.isEmpty ? "处理中…" : st.statusText
        let pending = pendingTools
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if calm {
                    Text("…").foregroundStyle(LinuxTermColor.amber)
                } else {
                    ProgressView().controlSize(.mini).tint(LinuxTermColor.amber)
                }
                Text(text).foregroundStyle(LinuxTermColor.amber)
                Spacer(minLength: 0)
            }
            if !pending.isEmpty {
                Text("工具：" + pending.joined(separator: "、"))
                    .foregroundStyle(LinuxTermColor.amber.opacity(0.85))
            }
        }
        .font(ThemeFonts.mono(max(9, fontSize - 1)))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyHint: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AI 对话模式")
                .font(ThemeFonts.mono(fontSize, weight: .bold))
                .foregroundStyle(LinuxTermColor.cyan)
            Text("· 在下方直接输入，回车发给 AI；回复、思考与工具调用会在这里实时流式显示。")
            Text("· 运行中点「停止」或输入 /stop 打断；/resume 继续上一次中断的任务。")
            Text("· 要执行命令切到「命令」，要跑多行 Python 切到「代码」；两边不会把话当代码跑。")
            if st.current == nil {
                Text("· 还没有模型：设置 → 模型与密钥 添加一个。")
                    .foregroundStyle(LinuxTermColor.amber)
            }
        }
        .font(ThemeFonts.mono(max(10, fontSize - 1)))
        .foregroundStyle(LinuxTermColor.dim)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        if calm {
            proxy.scrollTo(bottomID, anchor: .bottom)
        } else {
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(bottomID, anchor: .bottom) }
        }
    }
}

// MARK: - 命令 / 代码记录（两者各传各的数组，互不混写）

@MainActor
struct LinuxLogView: View {
    let lines: [LinuxTerminalLine]
    let fontSize: CGFloat
    let calm: Bool

    private var bottomID: String { "lumo.linux.log.bottom" }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(lines) { l in
                        Text(l.text.isEmpty ? " " : l.text)
                            .font(ThemeFonts.mono(fontSize))
                            .foregroundStyle(color(l.kind))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .id(l.id)
                    }
                    Color.clear.frame(height: 1).id(bottomID)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: lines.count) { _, _ in scroll(proxy) }
            .onChange(of: lines.last?.id) { _, _ in scroll(proxy) }
            .onAppear { scroll(proxy) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func color(_ kind: LinuxTerminalLine.Kind) -> Color {
        switch kind {
        case .input: return Color.white.opacity(0.92)
        case .output: return LinuxTermColor.fg
        case .error: return LinuxTermColor.red
        case .note: return LinuxTermColor.dim
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        if calm {
            proxy.scrollTo(bottomID, anchor: .bottom)
        } else {
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(bottomID, anchor: .bottom) }
        }
    }
}
