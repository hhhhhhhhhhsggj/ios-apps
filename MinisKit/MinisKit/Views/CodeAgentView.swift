import SwiftUI
import Foundation

// MARK: - 终端配色

private enum CodeTheme {
    static let bg = Color(red: 0.094, green: 0.094, blue: 0.102)
    static let panel = Color(red: 0.125, green: 0.125, blue: 0.137)
    static let fg = Color(red: 0.89, green: 0.89, blue: 0.91)
    static let dim = Color(red: 0.55, green: 0.55, blue: 0.60)
    static let accent = Color(red: 1.0, green: 0.62, blue: 0.20)
    static let tool = Color(red: 0.65, green: 0.65, blue: 0.85)
    static let ok = Color(red: 0.45, green: 0.85, blue: 0.55)
    static let err = Color(red: 1.0, green: 0.48, blue: 0.45)
}

// MARK: - 时间线

/// 终端里的一行：要么是模型消息，要么是本地命令/工具输出
private enum CodeRow: Identifiable, Equatable {
    case message(ChatMessage)
    case line(CodeLogLine)

    var id: String {
        switch self {
        case .message(let m): return "m-" + m.id.uuidString
        case .line(let l): return "l-" + l.id.uuidString
        }
    }
}

/// /write 的多行录入状态
private struct PendingWrite: Identifiable, Equatable {
    let id = UUID()
    var path: String
    var title: String
}

// MARK: - 编程终端（opencode 风格）

/// 左侧会话列表 + 中间对话流 + 底部命令输入。
/// - 会话、模型选择、终端输出持久化在 AppState / CodeSessionStore 里，切换能恢复
/// - 模型调用与工具循环全部走 ChatEngine.shared（send / cancel），不自己造 loop
/// - `/` 命令真实执行；文件/命令/搜索类命令直接调用 ToolRunner.shared.run（含权限校验）
@MainActor
struct CodeAgentView: View {
    @EnvironmentObject private var st: AppState
    @ObservedObject private var code = CodeSessionStore.shared
    @ObservedObject private var prefs = Prefs.shared
    @AppStorage("pref.codeFont") private var codeFont: Double = 12
    @AppStorage("pref.permLevel") private var permLevel = 1

    @State private var input = ""
    @State private var showSide = true
    @State private var showModels = false
    @State private var modelQuery = ""
    @State private var pending: PendingWrite?
    @State private var pendingText = ""
    @State private var cmdRunning = false
    @State private var toolTask: Task<Void, Never>?
    @State private var visible = false
    @State private var expanded: Set<UUID> = []
    @FocusState private var focused: Bool

    private let banner = " ██╗    ██╗   ██╗███╗   ███╗ ██████╗\n ██║    ██║   ██║████╗ ████║██╔═══██╗\n ██║    ██║   ██║██╔████╔██║██║   ██║\n ██║    ██║   ██║██║╚██╔╝██║██║   ██║\n ███████╗╚██████╔╝██║ ╚═╝ ██║╚██████╔╝\n ╚══════╝ ╚═════╝ ╚═╝     ╚═╝ ╚═════╝"

    private let helpText = """
    会话   /new [标题]   /sessions   /open <序号>   /rename <标题>
    模型   /model [名称]   /models
    运行   /stop   /retry   /rounds [0|5|8|-1]   /perm [0|1|2]
    输出   /clear   /help
    工具   /ls [路径]   /read <路径>   /search <关键词> [路径]
           /write <路径>（多行录入）   /edit <路径> <旧> => <新>
           /exec <命令>   /py <代码>   /web <查询>
    """

    private let commandHints: [(cmd: String, desc: String)] = [
        ("/new", "新会话"), ("/sessions", "会话列表"), ("/model", "切换模型"),
        ("/models", "模型列表"), ("/ls", "列目录"), ("/read", "读文件"),
        ("/write", "写文件"), ("/edit", "改文件"), ("/search", "搜文件"),
        ("/exec", "跑命令"), ("/py", "跑 Python"), ("/web", "联网搜"),
        ("/perm", "工具权限"), ("/rounds", "工具轮次"), ("/stop", "停止"), ("/resume", "继续"),
        ("/retry", "重跑"), ("/clear", "清屏"), ("/help", "帮助")
    ]

    /// 有任务在跑：会话、模型、权限全部锁定，避免串台
    private var locked: Bool { st.busy || cmdRunning }

    // MARK: 主体

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 620
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    if wide && showSide {
                        sideList(wide: true)
                    }
                    VStack(spacing: 0) {
                        topBar
                        transcript
                    }
                }
                if !wide && showSide {
                    sideOverlay
                }
            }
            .background(CodeTheme.bg)
            .onAppear { if showSide != wide { showSide = wide } }
            .onChange(of: wide) { _, isWide in
                withAnimation(.easeInOut(duration: 0.18)) { showSide = isWide }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .sheet(isPresented: $showModels) { modelSheet }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            visible = true
            bootstrap()
        }
        .onDisappear { visible = false }
        .onChange(of: st.currentID) { _, id in
            if visible { restoreSelection(for: id) }
        }
        .onChange(of: st.busy) { _, busy in
            // 跑完之后自动切回编程会话（只在页面可见时，避免在别的标签页乱切上下文）
            if visible && !busy && !st.isCodeConversation && !st.isRunningContext { bootstrap() }
        }
    }

    private func bootstrap() {
        if !st.isRunningContext && !st.isCodeConversation { st.enterCode() }
        restoreSelection(for: st.currentID)
        code.prune(keeping: Set(st.conversations.map { $0.id }))
    }

    // MARK: 模型选择面板

    private var modelSheet: some View {
        NavigationStack {
            List {
                ForEach(st.providers) { p in
                    Section(p.name) {
                        let ms: [String] = candidates(p)
                            .filter { modelQuery.isEmpty
                                || $0.lowercased().contains(modelQuery.lowercased())
                                || p.name.lowercased().contains(modelQuery.lowercased()) }
                        ForEach(ms, id: \.self) { m in
                            Button {
                                applyModel(p, m)
                                append(.ok, "已切换模型：\(p.name) · \(m)")
                                showModels = false
                            } label: {
                                HStack {
                                    Text(m)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    if st.current?.id == p.id && st.current?.model == m {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    }
                                }
                            }
                            .disabled(locked)
                        }
                    }
                }
            }
            .searchable(text: $modelQuery, prompt: "搜索模型")
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showModels = false }
                }
            }
        }
    }

    /// 一个 provider 可选的全部模型
    private func candidates(_ p: Provider) -> [String] {
        var out = p.models
        if p.model.isEmpty == false && !out.contains(p.model) { out.insert(p.model, at: 0) }
        return out.isEmpty ? [p.model] : out
    }

    // MARK: 左侧会话

    private func sideList(wide: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 11))
                    .foregroundStyle(CodeTheme.accent)
                Text("会话")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CodeTheme.dim)
                Spacer()
                Button {
                    newSession()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12))
                        .foregroundStyle(locked ? CodeTheme.dim.opacity(0.4) : CodeTheme.dim)
                }
                .buttonStyle(.plain)
                .disabled(locked)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(st.codeConversations) { c in
                        Button {
                            select(c.id, wide: wide)
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(c.id == st.currentID
                                          ? CodeTheme.accent : CodeTheme.dim.opacity(0.4))
                                    .frame(width: 5, height: 5)
                                Text(c.title)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(c.id == st.currentID ? CodeTheme.fg : CodeTheme.dim)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(c.id == st.currentID
                                        ? Color.white.opacity(0.06)
                                        : Color.clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                st.duplicateConversation(c.id, activate: false)
                                info("已复制为新会话")
                            } label: {
                                Label("复制为新会话", systemImage: "plus.square.on.square")
                            }
                            Button(role: .destructive) {
                                st.deleteConversation(c.id)
                            } label: {
                                Label("删除会话", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .frame(width: wide ? 176 : 232)
        .frame(maxHeight: .infinity)
        .background(CodeTheme.panel)
        .overlay(alignment: .trailing) {
            Rectangle().fill(CodeTheme.dim.opacity(0.16)).frame(width: 1)
        }
    }

    private var sideOverlay: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { showSide = false } }
            sideList(wide: false)
                .transition(.move(edge: .leading))
        }
    }

    private func select(_ id: UUID, wide: Bool) {
        guard !locked else {
            err("任务正在运行，等它结束或先 /stop，再切换会话")
            return
        }
        if id != st.currentID {
            guard st.requestSwitch(id) else {
                err("任务正在运行，暂时不能切换会话")
                return
            }
            st.codeCurrentID = id
            restoreSelection(for: id)
        }
        if !wide { withAnimation(.easeInOut(duration: 0.18)) { showSide = false } }
        focused = false
    }

    private func newSession() {
        guard !locked else {
            err("任务正在运行，等它结束或先 /stop，再新建会话")
            return
        }
        guard st.newCodeConversation() != nil else { return }
        info("新会话已就绪。输入任务回车，模型会自己调工具干活。")
        focused = true
    }

    // MARK: 顶部条

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showSide.toggle() }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13))
                    .foregroundStyle(CodeTheme.dim)
            }
            .buttonStyle(.plain)

            Button {
                showModels = true
            } label: {
                HStack(spacing: 5) {
                    Text(st.current?.name ?? "模型")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CodeTheme.fg)
                        .lineLimit(1)
                    Text(st.current?.model ?? "")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(CodeTheme.dim)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9))
                        .foregroundStyle(CodeTheme.dim)
                }
            }
            .buttonStyle(.plain)
            .disabled(locked)

            Spacer(minLength: 4)

            if locked {
                HStack(spacing: 5) {
                    ProgressView().scaleEffect(0.55)
                    Text(statusLine)
                        .font(.system(size: 10.5))
                        .foregroundStyle(CodeTheme.dim)
                        .lineLimit(1)
                    Button {
                        stopAll()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(CodeTheme.err)
                    }
                    .buttonStyle(.plain)
                }
            }

            Menu {
                Section("工具权限") {
                    ForEach(0..<3, id: \.self) { i in
                        Button {
                            permLevel = i
                            info("工具权限：\(ToolAccess.labels[i])")
                        } label: {
                            Text(permLevel == i ? "✓ \(ToolAccess.labels[i])" : ToolAccess.labels[i])
                        }
                    }
                }
                Section("最大工具轮次") {
                    ForEach(ToolRounds.steps, id: \.self) { v in
                        Button {
                            prefs.maxRounds = v
                            info("最大工具轮次：\(ToolRounds.label(v))")
                        } label: {
                            Text(prefs.maxRounds == v ? "✓ \(ToolRounds.label(v))"
                                                      : ToolRounds.label(v))
                        }
                    }
                }
                Divider()
                Button { newSession() } label: { Label("新会话", systemImage: "plus") }
                Button { code.clearLog(for: st.currentID) } label: {
                    Label("清屏", systemImage: "eraser")
                }
                Button { launch("/help") } label: {
                    Label("帮助", systemImage: "questionmark.circle")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(CodeTheme.dim)
            }
            .disabled(locked)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(CodeTheme.panel)
        .overlay(alignment: .bottom) {
            Rectangle().fill(CodeTheme.dim.opacity(0.16)).frame(height: 1)
        }
    }

    private var statusLine: String {
        if cmdRunning { return "执行命令…" }
        let s = st.statusText
        return s.isEmpty ? "运行中…" : s
    }

    // MARK: 对话流（懒加载）

    private var convID: UUID { st.currentID }

    private var logLines: [CodeLogLine] { code.log(for: convID) }

    /// 把「模型消息」和「本地输出」按时间归并：输出记录自己诞生时已有的消息条数
    private var rows: [CodeRow] {
        let logs = logLines
        let msgs = st.messages
        if logs.isEmpty { return msgs.map { .message($0) } }
        if msgs.isEmpty { return logs.map { .line($0) } }
        var buckets: [Int: [CodeLogLine]] = [:]
        for l in logs {
            buckets[min(max(l.after, 0), msgs.count), default: []].append(l)
        }
        var out: [CodeRow] = []
        out.reserveCapacity(msgs.count + logs.count)
        for i in 0...msgs.count {
            if let ls = buckets[i] { for l in ls { out.append(.line(l)) } }
            if i < msgs.count { out.append(.message(msgs[i])) }
        }
        return out
    }

    private var tailLength: Int {
        guard let last = st.messages.last else { return 0 }
        return last.text.count + (last.reasoning?.count ?? 0)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    let items = rows
                    if items.isEmpty {
                        welcome
                    }
                    ForEach(items) { row in
                        CodeRowView(row: row,
                                    font: codeFont,
                                    expanded: expanded.contains(rowUUID(row)),
                                    onTap: { toggle(rowUUID(row)) })
                            .id(row.id)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(CodeTheme.bg)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: st.messages.count) { _, _ in scrollEnd(proxy, animated: true) }
            .onChange(of: logLines.count) { _, _ in scrollEnd(proxy, animated: true) }
            .onChange(of: tailLength) { _, _ in
                if st.busy { scrollEnd(proxy, animated: false) }
            }
            .onAppear { scrollEnd(proxy, animated: false) }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(banner)
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(CodeTheme.accent)
                .lineLimit(6)
                .minimumScaleFactor(0.4)
            Text("""
            opencode · 编程终端
            ─────────────────
            > 输入任务回车：模型自己读写文件、跑命令、搜索
            > /help 看全部命令；/ls /read /write /exec /search 直接调工具
            > /model 选模型，/perm 切权限，/rounds 设轮次
            """)
            .font(.system(size: codeFont, design: .monospaced))
            .foregroundStyle(CodeTheme.dim)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scrollEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("end", anchor: .bottom) }
        } else {
            proxy.scrollTo("end", anchor: .bottom)
        }
    }

    private func rowUUID(_ row: CodeRow) -> UUID {
        switch row {
        case .message(let m): return m.id
        case .line(let l): return l.id
        }
    }

    private func toggle(_ id: UUID) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    // MARK: 输入区

    private var composer: some View {
        VStack(spacing: 0) {
            // AI 终端小窗：贴在命令输入上方，compact 单行，离开页面自动隐藏
            TerminalPeek(isActive: visible, compact: true)
            Rectangle().fill(CodeTheme.dim.opacity(0.16)).frame(height: 1)
            if let p = pending {
                pendingEditor(p)
            } else {
                hintRow
                inputRow
            }
        }
        .background(CodeTheme.panel)
    }

    @ViewBuilder
    private var hintRow: some View {
        if input.hasPrefix("/") && !input.contains(" ") {
            let matches = commandHints.filter { $0.cmd.hasPrefix(input.lowercased()) }
            if !matches.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(matches, id: \.cmd) { c in
                            Button {
                                input = c.cmd + " "
                                focused = true
                            } label: {
                                HStack(spacing: 4) {
                                    Text(c.cmd)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(CodeTheme.accent)
                                    Text(c.desc)
                                        .font(.system(size: 11))
                                        .foregroundStyle(CodeTheme.dim)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .frame(height: 28)
            }
        }
    }

    private var inputRow: some View {
        HStack(spacing: 6) {
            Text(locked ? "…" : ">")
                .font(.system(size: codeFont, design: .monospaced))
                .foregroundStyle(locked ? CodeTheme.dim : CodeTheme.accent)
            TextField("输入任务，或 /help 看命令", text: $input)
                .font(.system(size: codeFont, design: .monospaced))
                .foregroundStyle(CodeTheme.fg)
                .tint(CodeTheme.accent)
                .focused($focused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.send)
                .onSubmit { submit() }
            Button {
                if locked { stopAll() } else { submit() }
            } label: {
                Image(systemName: locked ? "stop.circle.fill" : "arrow.up.circle.fill")
                    .font(.system(size: 19))
                    .foregroundStyle(locked ? CodeTheme.err : CodeTheme.accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }

    private func pendingEditor(_ p: PendingWrite) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(p.title)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(CodeTheme.accent)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("取消") {
                    pending = nil
                    pendingText = ""
                }
                .font(.system(size: 11))
                .foregroundStyle(CodeTheme.dim)
                Button("写入") { commitPending() }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CodeTheme.ok)
            }
            TextEditor(text: $pendingText)
                .font(.system(size: codeFont, design: .monospaced))
                .foregroundStyle(CodeTheme.fg)
                .tint(CodeTheme.accent)
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .background(CodeTheme.bg.opacity(0.65))
                .frame(height: 110)
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .stroke(CodeTheme.dim.opacity(0.25), lineWidth: 1))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: 发送 / 停止

    private func submit() {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if locked {
            let low = t.lowercased()
            if low == "/stop" || low == "/cancel" {
                input = ""
                stopAll()
            } else {
                info("任务正在运行：先 /stop，或等它跑完（运行中不能切换会话 / 改设置）")
            }
            return
        }
        if t.hasPrefix("/") {
            input = ""
            focused = false
            append(.cmd, t)
            launch(t)
            return
        }
        guard st.isCodeConversation else {
            err("当前会话不是编程会话：任务跑完进入编程页后会自动切回来")
            return
        }
        guard let p = st.current else {
            err("还没有模型：去设置里添加一个 provider")
            return
        }
        guard p.kind == .localGGUF || !st.apiKey(for: p).isEmpty else {
            err("「\(p.name)」还没填 API Key，填好再发")
            return
        }
        input = ""
        focused = false
        if !CodeEngine.send(st, text: t) {
            err("上一轮还没结束，稍等一下")
        }
    }

    private func launch(_ command: String) {
        toolTask?.cancel()
        toolTask = Task { await runCommand(command) }
    }

    private func stopAll() {
        if cmdRunning {
            toolTask?.cancel()
            cmdRunning = false
            st.commandID = nil
            info("已取消等待；已开始的外部操作可能仍在执行。")
        }
        if st.busy || CodeEngine.running {
            CodeEngine.cancel(st)
            info("已请求停止")
        }
    }

    private func commitPending() {
        guard let p = pending else { return }
        let content = pendingText
        let path = p.path
        pending = nil
        pendingText = ""
        let id = st.currentID
        append(.tool, "fs_write \(path)（\(content.count) 字符）", to: id)
        Task {
            await runTool("fs_write", ["path": path, "content": content],
                          label: "fs_write \(path)", id: id, logCall: false)
        }
    }

    // MARK: 本地输出

    private func append(_ kind: CodeLogLine.Kind, _ text: String, to id: UUID? = nil) {
        let target = id ?? st.currentID
        let n = target == st.currentID
            ? st.messages.count
            : (st.conversations.first { $0.id == target }?.messages.count ?? 0)
        code.append(CodeLogLine(kind: kind, text: text, after: n), to: target)
    }

    private func info(_ t: String) { append(.info, t) }
    private func ok(_ t: String) { append(.ok, t) }
    private func err(_ t: String) { append(.err, t) }

    // MARK: / 命令

    private func runCommand(_ raw: String) async {
        let id = st.currentID
        let parts = raw.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            .map(String.init)
        let cmd = (parts.first ?? "").lowercased()
        let rest = parts.count > 1
            ? parts[1].trimmingCharacters(in: .whitespaces) : ""

        switch cmd {
        case "/help", "/?", "/h":
            append(.info, helpText, to: id)

        case "/new":
            guard !locked else { append(.err, "任务正在运行，结束后再新建会话", to: id); return }
            guard let nid = st.newCodeConversation() else {
                append(.err, "没法新建会话（有任务在跑）", to: id)
                return
            }
            if !rest.isEmpty { st.renameConversation(nid, to: rest) }
            append(.info, "新会话已就绪。输入任务回车，模型会自己调工具。", to: nid)
            focused = true

        case "/sessions":
            let list = st.codeConversations
            guard !list.isEmpty else { append(.info, "还没有编程会话", to: id); return }
            var lines: [String] = []
            for (i, c) in list.prefix(20).enumerated() {
                let mark = c.id == st.currentID ? "▶" : " "
                let rounds = c.messages.filter { $0.role == .user }.count
                lines.append("\(mark) \(i + 1). \(c.title)   · \(rounds) 轮")
            }
            append(.info, lines.joined(separator: "\n") + "\n用 /open <序号> 切换", to: id)

        case "/open":
            guard let n = Int(rest), n >= 1, n <= st.codeConversations.count else {
                append(.err, "用法：/open <序号>（先 /sessions 看列表）", to: id)
                return
            }
            let target = st.codeConversations[n - 1]
            guard target.id != st.currentID else {
                append(.info, "已经在「\(target.title)」", to: id)
                return
            }
            guard st.requestSwitch(target.id) else {
                append(.err, "任务正在运行，不能切换会话", to: id)
                return
            }
            st.codeCurrentID = target.id
            restoreSelection(for: target.id)
            append(.ok, "已切到「\(target.title)」", to: st.currentID)

        case "/rename":
            guard !rest.isEmpty else { append(.err, "用法：/rename <新标题>", to: id); return }
            st.renameConversation(id, to: rest)
            append(.ok, "已重命名：\(rest)", to: id)

        case "/model":
            if rest.isEmpty {
                append(.info, modelLine(), to: id)
            } else {
                switchModel(query: rest, id: id)
            }

        case "/models":
            guard !st.providers.isEmpty else { append(.info, "还没配置模型", to: id); return }
            var lines: [String] = []
            for p in st.providers {
                for m in candidates(p) {
                    let mark = (st.current?.id == p.id && st.current?.model == m) ? "✓" : " "
                    lines.append("\(mark) \(p.name) · \(m)")
                }
            }
            append(.info, lines.joined(separator: "\n") + "\n用 /model <名字> 切换", to: id)

        case "/resume":
            ChatEngine.shared.resume(st)
        case "/rounds":
            if let v = Int(rest == "无限制" ? "-1" : rest), ToolRounds.steps.contains(v) {
                let n = v
                prefs.maxRounds = n
                append(.ok, "最大工具轮次：\(ToolRounds.label(n))", to: id)
            } else {
                append(.info, "最大工具轮次：\(ToolRounds.label(prefs.maxRounds))（/rounds 0|5|8|-1；0 表示只用对话不调工具）", to: id)
            }

        case "/perm":
            if let v = Int(rest), v >= 0, v <= 2 {
                permLevel = v
                append(.ok, "工具权限：\(ToolAccess.labels[v])", to: id)
            } else {
                let cur = min(max(permLevel, 0), 2)
                append(.info, "工具权限：\(ToolAccess.labels[cur])（/perm 0 只读 · 1 标准 · 2 完全）", to: id)
            }

        case "/stop", "/cancel":
            stopAll()

        case "/retry":
            guard !locked else { append(.err, "任务正在运行", to: id); return }
            guard st.messages.contains(where: { $0.role == .user }) else {
                append(.err, "还没有可以重跑的任务", to: id)
                return
            }
            guard let p = st.current, !st.apiKey(for: p).isEmpty else {
                append(.err, "还没有可用模型或 API Key", to: id)
                return
            }
            append(.info, "重跑最后一轮…", to: id)
            CodeEngine.retry(st)

        case "/clear":
            code.clearLog(for: id)

        case "/ls":
            let path = rest.isEmpty ? "work" : rest
            await runTool("fs_list", ["path": path], label: "fs_list \(path)", id: id)

        case "/read":
            guard !rest.isEmpty else { append(.err, "用法：/read <路径>", to: id); return }
            await runTool("fs_read", ["path": rest], label: "fs_read \(rest)", id: id)

        case "/search":
            guard !rest.isEmpty else {
                append(.err, "用法：/search <关键词> [路径]", to: id)
                return
            }
            let sp = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                .map(String.init)
            let kw = sp[0]
            var args: [String: Any] = ["keyword": kw, "max_hits": 40]
            if sp.count > 1 { args["path"] = sp[1] }
            await runTool("fs_search", args, label: "fs_search \(kw)", id: id)

        case "/write":
            guard !rest.isEmpty else {
                append(.err, "用法：/write <路径>，然后在下面的多行框里输入内容", to: id)
                return
            }
            pendingText = ""
            pending = PendingWrite(path: rest, title: "写入 \(rest) — 输入内容后点「写入」")
            focused = false

        case "/edit":
            // /edit <路径> <旧内容> => <新内容>
            guard let sp = rest.firstIndex(of: " ") else {
                append(.err, "用法：/edit <路径> <旧内容> => <新内容>（换行写 \\n）", to: id)
                return
            }
            let path = String(rest[..<sp]).trimmingCharacters(in: .whitespaces)
            let bodyText = String(rest[rest.index(after: sp)...])
            let comps = bodyText.components(separatedBy: "=>")
            guard comps.count >= 2, !path.isEmpty else {
                append(.err, "用法：/edit <路径> <旧内容> => <新内容>（换行写 \\n）", to: id)
                return
            }
            let old = unescape(comps[0].trimmingCharacters(in: .whitespaces))
            let new = unescape(comps[1...].joined(separator: "=>")
                .trimmingCharacters(in: .whitespaces))
            guard !old.isEmpty else {
                append(.err, "旧内容不能为空", to: id)
                return
            }
            await runTool("fs_edit", ["path": path, "old": old, "new": new],
                          label: "fs_edit \(path)", id: id)

        case "/exec", "/sh":
            guard !rest.isEmpty else { append(.err, "用法：/exec <命令>", to: id); return }
            await runTool("console_exec", ["command": rest],
                          label: "console_exec \(rest.prefix(60))", id: id)

        case "/py", "/python":
            guard !rest.isEmpty else { append(.err, "用法：/py <Python 代码>", to: id); return }
            await runTool("python_exec", ["code": rest],
                          label: "python_exec \(rest.prefix(40))", id: id)

        case "/web":
            guard !rest.isEmpty else { append(.err, "用法：/web <查询>", to: id); return }
            await runTool("web_search", ["query": rest, "limit": 6],
                          label: "web_search \(rest.prefix(40))", id: id)

        default:
            append(.err, "未知命令：\(raw)\n输入 /help 看全部命令", to: id)
        }
    }

    private func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "\t")
    }

    // MARK: 工具真实执行（ToolRunner.shared.run）

    /// 统一的工具调用：权限前置校验 → ToolRunner.shared.run → 分类回显
    private func runTool(_ name: String, _ args: [String: Any],
                         label: String, id: UUID, logCall: Bool = true) async {
        if logCall { append(.tool, label, to: id) }

        // 权限校验：与 ToolRunner.run 内部同一套规则（ToolAccess），先给可读提示
        let need = ToolAccess.minimum(name, args)
        let level = ToolAccess.level
        guard level >= need else {
            append(.err, "\(name) 需要「\(ToolAccess.labels[need])」权限，当前是「\(ToolAccess.labels[level])」。用 /perm \(need) 切换。", to: id)
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: args),
              let json = String(data: data, encoding: .utf8) else {
            append(.err, "工具参数不是合法 JSON", to: id)
            return
        }

        guard !st.isRunningContext, st.currentID == id, !Task.isCancelled else { return }
        let command = UUID()
        st.commandID = command
        cmdRunning = true
        let out = await ToolRunner.shared.run(name: name, arguments: json)
        guard st.commandID == command else { return }
        st.commandID = nil
        cmdRunning = false
        if Task.isCancelled { return }

        let text = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("error:") {
            let body = String(text.dropFirst("error:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            append(.err, body.isEmpty ? "工具返回错误" : body, to: id)
        } else if text.isEmpty {
            append(.ok, "（没有输出）", to: id)
        } else {
            append(.ok, text, to: id)
        }
    }

    // MARK: 模型选择（真实生效 + 按会话持久化）

    private func modelLine() -> String {
        guard let p = st.current else { return "还没配置模型" }
        return "当前：\(p.name) · \(p.model)（/model <名字> 切换，/models 看全部）"
    }

    // 会话覆盖不写全局 Provider。ChatEngine 通过 st.current 取得该会话的快照。
    private func applyModel(_ p: Provider, _ m: String, persist: Bool = true) {
        guard !locked, st.isCodeConversation else { return }
        code.setSelection(CodeModelSelection(providerID: p.id, model: m), for: st.currentID)
    }

    private func restoreSelection(for id: UUID) {
        guard !locked, st.isCodeConversation, let sel = code.selection(for: id) else { return }
        if !st.providers.contains(where: { $0.id == sel.providerID }) {
            code.setSelection(nil, for: id)
            append(.info, "原服务商不可用，已回到当前默认模型。", to: id)
        }
    }

    private func switchModel(query: String, id: UUID) {
        let q = query.lowercased()
        var hits: [(p: Provider, m: String, score: Int)] = []
        for p in st.providers {
            let pn = p.name.lowercased()
            for m in candidates(p) {
                let mn = m.lowercased()
                var score = 0
                if pn == q || mn == q { score = 3 }
                else if mn.hasPrefix(q) || pn.hasPrefix(q) { score = 2 }
                else if mn.contains(q) || pn.contains(q) { score = 1 }
                if score > 0 { hits.append((p, m, score)) }
            }
        }
        hits.sort { $0.score > $1.score }
        guard let best = hits.first else {
            append(.err, "没找到匹配「\(query)」的模型，/models 看全部", to: id)
            return
        }
        let top = hits.filter { $0.score == best.score }
        if top.count > 1 {
            let list = top.prefix(8).map { "\($0.p.name) · \($0.m)" }.joined(separator: "\n")
            append(.info, "匹配到多个：\n\(list)\n用 /model <更完整的名字> 指定", to: id)
            return
        }
        applyModel(best.p, best.m)
        append(.ok, "已切换模型：\(best.p.name) · \(best.m)", to: id)
    }
}

// MARK: - 单行渲染

/// 一行终端内容：模型消息（user / assistant / tool / system）或本地输出。
/// 长内容默认截断，点一下展开（展开状态由父视图持有，懒加载时不会丢）。
private struct CodeRowView: View, Equatable {
    let row: CodeRow
    let font: Double
    let expanded: Bool
    let onTap: () -> Void

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if isLong { onTap() } }
    }

    /// 只有内容真的变了才重算这一行（流式输出时其它行直接跳过），避免长会话卡顿
    static func == (a: CodeRowView, b: CodeRowView) -> Bool {
        a.font == b.font && a.expanded == b.expanded && a.row == b.row
    }

    @ViewBuilder
    private var content: some View {
        switch row {
        case .message(let m): messageView(m)
        case .line(let l): lineView(l)
        }
    }

    private var isLong: Bool {
        switch row {
        case .message(let m):
            if m.role == .assistant {
                return m.text.count > 900 || (m.reasoning?.count ?? 0) > 900
            }
            return m.text.count > 900
        case .line(let l):
            return l.text.count > 900
        }
    }

    // MARK: 模型消息

    @ViewBuilder
    private func messageView(_ m: ChatMessage) -> some View {
        switch m.role {
        case .user:
            mono("> " + m.text, color: CodeTheme.accent)

        case .assistant:
            VStack(alignment: .leading, spacing: 3) {
                if let r = m.reasoning, !r.isEmpty {
                    mono("✳ " + shown(r, limit: 700), color: CodeTheme.dim.opacity(0.85))
                }
                if !m.toolCalls.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(m.toolCalls) { tc in
                            mono("  ⚙ " + summary(tc), color: CodeTheme.tool)
                        }
                    }
                }
                if !m.text.isEmpty {
                    mono(shown(m.text, limit: 900), color: CodeTheme.fg)
                } else if m.toolCalls.isEmpty {
                    mono("  …", color: CodeTheme.dim)
                }
            }

        case .tool:
            let bad = isError(m.text)
            VStack(alignment: .leading, spacing: 1) {
                mono("  \(bad ? "✗" : "✓") \(m.toolName ?? "工具")",
                     color: bad ? CodeTheme.err : CodeTheme.ok)
                if !m.text.isEmpty {
                    mono(shown(m.text, limit: 1200),
                         color: bad ? CodeTheme.err.opacity(0.92) : CodeTheme.dim)
                }
            }

        case .system:
            mono(m.text, color: CodeTheme.dim)
        }
    }

    // MARK: 本地输出

    @ViewBuilder
    private func lineView(_ l: CodeLogLine) -> some View {
        switch l.kind {
        case .cmd:
            mono("> " + l.text, color: CodeTheme.accent)
        case .out:
            mono(shown(l.text, limit: 900), color: CodeTheme.fg)
        case .tool:
            mono("  ⚙ " + l.text, color: CodeTheme.tool)
        case .ok:
            mono("  ✓ " + shown(l.text, limit: 900), color: CodeTheme.ok)
        case .err:
            mono("  ✗ " + shown(l.text, limit: 900), color: CodeTheme.err)
        case .info:
            mono(shown(l.text, limit: 1400), color: CodeTheme.dim)
        }
    }

    // MARK: 小工具

    private func mono(_ t: String, color: Color) -> some View {
        Text(t)
            .font(.system(size: font, design: .monospaced))
            .foregroundStyle(color)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isError(_ t: String) -> Bool {
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return s.hasPrefix("error") || s.hasPrefix("✗")
    }

    /// 默认折叠显示，点一下展开；展开后仍限制在 20000 字符内，避免超长输出拖慢布局
    private func shown(_ s: String, limit: Int) -> String {
        let cap = expanded ? 20000 : limit
        if s.count <= cap { return s }
        let head = String(s.prefix(cap))
        if expanded {
            return head + "\n…（共 \(s.count) 字符，只显示前 \(cap) 字符）"
        }
        return head + "\n… 点一下展开全部（共 \(s.count) 字符）"
    }

    /// 工具调用的一行摘要
    private func summary(_ tc: ToolCall) -> String {
        guard let d = tc.arguments.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { return tc.name }
        if let p = obj["path"] as? String { return "\(tc.name) \(p)" }
        if let c = obj["command"] as? String { return "\(tc.name) \(c.prefix(60))" }
        if let k = obj["keyword"] as? String { return "\(tc.name) \(k)" }
        if let q = obj["query"] as? String { return "\(tc.name) \(q.prefix(40))" }
        if let u = obj["url"] as? String { return "\(tc.name) \(u.prefix(40))" }
        if let code = obj["code"] as? String { return "\(tc.name) \(code.prefix(40))" }
        return tc.name
    }
}
