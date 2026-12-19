import Foundation
import WebKit
import UIKit
import Combine

/// 工作区 Python 的「持续会话」运行时。
///
/// 和 `PythonRunner.shared`（AI 工具 / 控制台的一次性执行）完全分开：这里自己持有
/// 一个独立的 WKWebView（无持久化存储 + 自己的 WebContent 进程），页面是
/// Resources/pyodide/session.html + session.js。于是：
///
/// - **持续**：解释器一直活着，变量 / 函数 / import 跨次运行保留；脚本停下等 input() 时
///   页面也原样留着。
/// - **实时输出**：Pyodide 每 flush 一行就 postMessage，这里按 80ms 节流刷新 `tail`；
///   内存有上限（`tailLimit` / `fullLimit`），死循环狂打印也只会保留尾部。
/// - **随时输入**：input() / sys.stdin 走 `window.prompt`，WKUIDelegate 同步挂住 JS 线程，
///   这里的原生队列（`PythonInputQueue`）负责应答：正在等就立刻喂，没在等就排队。
/// - **可中断**：Python 在 WebContent 进程里同步执行，死循环时页面内没有任何 JS 机会
///   打断它 —— 所以 `stop()` 直接丢弃整个 WebView（配合 Python 执行检查点中断循环）。
///   代价：解释器状态一起没了，下次运行要重新加载 Pyodide。
@MainActor
final class PythonSession: NSObject, ObservableObject {

    static let shared = PythonSession()

    // MARK: 阶段

    enum Phase: Equatable {
        case idle          // 还没有 WebView
        case booting       // 正在加载 Pyodide
        case ready         // 解释器就绪，空闲
        case running       // 脚本在执行
        case waitingInput  // 脚本停在 input() / sys.stdin 上等输入
        case failed(String)
        case stopped       // 被中断（解释器已丢弃）

        var isBusy: Bool { self == .running || self == .waitingInput }

        var text: String {
            switch self {
            case .idle:            return "未启动"
            case .booting:         return "正在加载 CPython…"
            case .ready:           return "就绪"
            case .running:         return "运行中"
            case .waitingInput:    return "等待输入"
            case .failed(let s):   return "失败：\(s)"
            case .stopped:         return "已中断"
            }
        }
    }

    /// window.prompt 的消息前缀，必须和 session.js 的 INPUT_MARK 一致
    static let inputMark = "@@LUMO_INPUT@@"

    // MARK: 对外状态

    @Published private(set) var phase: Phase = .idle
    /// 本次运行的输出尾部（UI 直接画它），实时刷新
    @Published private(set) var tail: String = ""
    /// 正在等输入的提示文案（没在等时为空）
    @Published private(set) var prompt: String = ""
    /// 预排队、还没被脚本消费的行
    @Published private(set) var queued: [String] = []
    @Published private(set) var queuedEOF: Bool = false
    /// 输出超过上限被截断过（只保留尾部）
    @Published private(set) var truncated: Bool = false
    /// 正在跑 / 刚跑完的脚本名
    @Published private(set) var scriptName: String = ""
    /// 已经点了运行、还在等解释器就绪
    @Published private(set) var starting: Bool = false

    /// 本次运行的完整输出（有上限，见 `fullLimit`；「复制输出」用）
    var fullOutput: String { runOutput }

    /// 有脚本在跑、在等输入、或者正在等解释器就绪 —— UI 用这个决定显示「运行」还是「停止」
    var isActive: Bool { phase.isBusy || starting }

    // MARK: 内部状态

    private let tailLimit = 24_000        // UI 只画尾部这么多字符
    private let fullLimit = 400_000       // 本次运行完整输出上限（复制用）
    private let bootLimit: Double = 90    // 加载 Pyodide 的超时保护

    private var web: WKWebView?
    private var controller: WKUserContentController?
    private var messageHandler: SessionMessageHandler?
    private var promptDelegate: SessionPromptDelegate?

    private var queue = PythonInputQueue()
    private var pendingPrompt: ((String?) -> Void)?
    private var runCont: CheckedContinuation<String, Never>?
    private var readyWaiters: [CheckedContinuation<Bool, Never>] = []

    private var runID = 0
    private var runOutput = ""
    private var publishing = false
    private var bootWatchdog: Task<Void, Never>?
    private var runWatchdog: Task<Void, Never>?

    // MARK: 启动 / 预热

    /// 提前把解释器拉起来（进页面时调，省掉第一次点运行的干等）
    func prewarm() {
        guard web == nil, phase != .booting else { return }
        _ = ensureWebView()
    }

    /// 有没有一个活着的 WebView（含正在加载）
    var hasWebView: Bool { web != nil }

    private func ensureWebView() -> WKWebView? {
        if let w = web { return w }
        guard let dir = Bundle.main.url(forResource: "pyodide", withExtension: nil),
              FileManager.default.fileExists(atPath: dir.appendingPathComponent("session.html").path),
              let url = URL(string: "lumo-session://app/session.html") else {
            phase = .failed("找不到内置的 Python 会话页面（Resources/pyodide/session.html）")
            return nil
        }

        // 两个 Pyodide 实例同时驻留很吃内存：AI 那边的运行器空闲时先放掉它
        PythonRunner.shared.releaseIfIdle()

        let cfg = WKWebViewConfiguration()
        // 非持久化存储：不落 Web 缓存，也让这个 WebView 走自己的 WebContent 进程，
        // 丢弃时才能把死循环所在的进程一起收掉，且不影响 AI 那边的运行器。
        cfg.websiteDataStore = .nonPersistent()
        cfg.suppressesIncrementalRendering = false
        let ucc = WKUserContentController()
        let handler = SessionMessageHandler(self)
        ucc.add(handler, name: "pySession")
        cfg.userContentController = ucc
        cfg.setURLSchemeHandler(BundleSchemeHandler(rootDir: dir, scheme: "lumo-session"),
                                forURLScheme: "lumo-session")

        let delegate = SessionPromptDelegate(self)
        let w = WKWebView(frame: CGRect(x: -4, y: -4, width: 1, height: 1), configuration: cfg)
        w.uiDelegate = delegate
        w.isOpaque = false
        w.backgroundColor = .clear
        w.isUserInteractionEnabled = false
        w.allowsBackForwardNavigationGestures = false

        controller = ucc
        messageHandler = handler
        promptDelegate = delegate
        web = w

        attach(w)
        phase = .booting
        startBootWatchdog()
        w.load(URLRequest(url: url))
        return w
    }

    /// 把 1x1 隐形的 WebView 挂到窗口上：WebKit 对不在 window 里的 WebView 会节流定时器，
    /// 而且 JS 对话框（window.prompt）也需要视图在窗口层级里才稳。
    private func attach(_ w: WKWebView, attempt: Int = 0) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let win = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow })
            ?? scenes.first?.windows.first
        guard let root = win?.rootViewController else {
            // 冷启动早期还没有窗口：稍后重试（最多约 5 秒），之后不管了也能跑
            if attempt < 10 {
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let self = self, let cur = self.web, cur === w else { return }
                    self.attach(w, attempt: attempt + 1)
                }
            }
            return
        }
        w.alpha = 0.01
        w.frame = CGRect(x: -4, y: -4, width: 1, height: 1)
        root.view.addSubview(w)
    }

    private func startBootWatchdog() {
        bootWatchdog?.cancel()
        let limit = bootLimit
        bootWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            guard let self = self, !Task.isCancelled else { return }
            if self.phase == .booting {
                self.failBoot("加载超时（\(Int(limit))s），可能无法读取内置的 Pyodide 资源")
            }
        }
    }

    // MARK: 运行

    /// 跑一段代码，等它结束（或被 `stop()` 打断）。
    ///
    /// - Parameters:
    ///   - timeout: 秒；0 表示不限时（长驻脚本靠 `stop()` 打断）
    ///   - echoResult: 把最后一个表达式的值也当输出（REPL 用；跑文件时不开）
    /// - Returns: 本次运行的完整输出（含 traceback / 中断标记），出错时以 `error: ` 开头
    @discardableResult
    func run(code: String,
             name: String = "main.py",
             argv: [String] = [],
             timeout: Double = 0,
             echoResult: Bool = false) async -> String {
        if runCont != nil || phase.isBusy || starting {
            let who = scriptName.isEmpty ? "未命名脚本" : scriptName
            return "error: 已有脚本在运行（\(who)），先停止它"
        }
        guard let w = ensureWebView() else {
            return "error: \(phase.text)"
        }
        scriptName = name
        clearOutputSilently()
        starting = true

        // 等解释器就绪（会话已经 ready 时 waitReady 立刻返回）
        let ok = await waitReady()
        starting = false
        guard ok, let live = web, live === w else {
            return "error: \(phase.text)"
        }

        await syncWorkFiles()
        guard web === w else { return "error: 会话已中断" }
        // 等启动的这段时间里可能已经有别的调用抢先跑起来了
        if runCont != nil || phase.isBusy {
            let who = scriptName.isEmpty ? "未命名脚本" : scriptName
            return "error: 已有脚本在运行（\(who)），先停止它"
        }

        runID += 1
        let id = runID
        phase = .running
        let opts = "{\"name\":\(Self.jsLiteral(name)),\"echo\":\(echoResult ? "true" : "false")}"
        // 页面里没有 LumoSession（session.js 没加载成功）时直接抛错，
        // 不然 evaluateJavaScript 会静默成功、这个 run 就永远等不到 result。
        let js = "void (function(){ if (!window.LumoSession) { throw new Error('会话页面尚未就绪'); } "
            + "LumoSession.run(\(id), \(Self.jsLiteral(code)), "
            + "\(Self.jsLiteral(Self.jsonArray(argv))), \(Self.jsLiteral(opts))); })()"

        return await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            runCont = c
            w.evaluateJavaScript(js) { [weak self] _, error in
                guard let error = error else { return }
                // 交互式执行是异步的，结果走 postMessage；这里的回调只用来抓「根本没调起来」
                let msg = error.localizedDescription
                Task { @MainActor in
                    self?.failRun(id: id, message: "error: 无法启动脚本（\(msg)）")
                }
            }
            if timeout > 0 {
                runWatchdog?.cancel()
                runWatchdog = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    guard let self = self, !Task.isCancelled else { return }
                    if self.runID == id && self.runCont != nil {
                        self.stop(reason: "执行超过 \(Int(timeout))s，已强制中断（解释器已丢弃）")
                    }
                }
            }
        }
    }

    private func waitReady() async -> Bool {
        while true {
            switch phase {
            case .ready, .running, .waitingInput:
                return true
            case .failed, .stopped, .idle:
                return false
            case .booting:
                let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                    readyWaiters.append(c)
                }
                if !ok { return false }
            }
        }
    }

    private func flushReadyWaiters(_ ok: Bool) {
        let list = readyWaiters
        readyWaiters.removeAll()
        list.forEach { $0.resume(returning: ok) }
    }

    private func failBoot(_ message: String) {
        bootWatchdog?.cancel()
        bootWatchdog = nil
        starting = false
        let reply = pendingPrompt
        pendingPrompt = nil
        prompt = ""
        discardWebView()
        reply?(nil)
        appendOutput("error: " + message + "\n")
        publishNow()
        phase = .failed(message)
        flushReadyWaiters(false)
    }

    /// 运行过程中出的错（JS 调用失败、运行时加载失败）或加载失败
    private func failRun(id: Int, message: String) {
        runWatchdog?.cancel()
        runWatchdog = nil
        bootWatchdog?.cancel()
        bootWatchdog = nil
        let cont = runCont
        runCont = nil
        starting = false
        appendOutput(message + (message.hasSuffix("\n") ? "" : "\n"))
        publishNow()
        queue.removeAll()
        syncQueue()
        let reply = pendingPrompt
        pendingPrompt = nil
        prompt = ""
        discardWebView()
        reply?(nil)
        phase = cont == nil ? .failed(message.replacingOccurrences(of: "error: ", with: "")) : .stopped
        flushReadyWaiters(false)
        cont?.resume(returning: runOutput.isEmpty ? message : runOutput)
    }

    // MARK: 中断 / 重置

    /// 中断：丢弃整个 WebView，WebKit 自行回收 WebContent 进程。
    /// 普通 Python 循环会检查中断；原生扩展可能要到下一次返回 Python 才响应。代价是解释器状态没了。
    func stop(reason: String = "已中断（解释器已丢弃，下次运行会重新加载）") {
        runWatchdog?.cancel()
        runWatchdog = nil
        bootWatchdog?.cancel()
        bootWatchdog = nil
        let cont = runCont
        runCont = nil
        let active = (cont != nil) || phase.isBusy || phase == .booting || starting
        starting = false

        queue.removeAll()
        syncQueue()
        let reply = pendingPrompt
        pendingPrompt = nil
        prompt = ""
        // 先摘掉 handler / delegate 再回 prompt，避免 JS 被放行后的消息写进新状态
        discardWebView()
        reply?(nil)

        if active {
            let lead = runOutput.isEmpty || runOutput.hasSuffix("\n") ? "" : "\n"
            appendOutput(lead + "⏹ " + reason + "\n")
            publishNow()
        }
        phase = .stopped
        flushReadyWaiters(false)
        cont?.resume(returning: runOutput.isEmpty ? "⏹ \(reason)" : runOutput)
    }

    /// 清掉解释器（下次运行重新加载）；不写中断标记
    func reset() {
        if runCont != nil || phase.isBusy || phase == .booting || starting {
            stop(reason: "会话已重启（解释器已丢弃）")
            return
        }
        starting = false
        bootWatchdog?.cancel()
        bootWatchdog = nil
        let reply = pendingPrompt
        pendingPrompt = nil
        prompt = ""
        discardWebView()
        reply?(nil)
        queue.removeAll()
        syncQueue()
        phase = .idle
        flushReadyWaiters(false)
    }

    private func discardWebView() {
        guard let w = web else { return }
        web = nil
        w.stopLoading()
        w.uiDelegate = nil
        w.navigationDelegate = nil
        controller?.removeScriptMessageHandler(forName: "pySession")
        controller = nil
        messageHandler?.detach()
        messageHandler = nil
        promptDelegate?.detach()
        promptDelegate = nil
        w.removeFromSuperview()
    }

    // MARK: 交互输入

    /// 用户输入的一行：正在等就立刻喂给脚本，否则排到队尾（预先排队）
    func send(_ line: String) {
        if let reply = pendingPrompt {
            pendingPrompt = nil
            prompt = ""
            if phase == .waitingInput { phase = .running }
            reply(line)
        } else {
            queue.enqueue(line)
            syncQueue()
        }
    }

    /// 结束输入（终端 Ctrl-D）：正在等就回 nil（Python 得 EOFError / readline 返回空串），
    /// 否则排一个 EOF，等脚本下一次要输入时生效。
    func sendEOF() {
        if let reply = pendingPrompt {
            pendingPrompt = nil
            prompt = ""
            if phase == .waitingInput { phase = .running }
            reply(nil)
        } else {
            queue.enqueueEOF()
            syncQueue()
        }
    }

    /// 预先排队的多行文本（RunSheet / ScriptsView 里的「预设输入」）
    func enqueuePrefill(_ text: String) {
        queue.enqueueLines(text)
        syncQueue()
    }

    func clearQueue() {
        queue.removeAll()
        syncQueue()
    }

    private func syncQueue() {
        let lines = queue.queuedLines
        if queued != lines { queued = lines }
        let eof = queue.hasQueuedEOF
        if queuedEOF != eof { queuedEOF = eof }
    }

    /// 清空输出（不清队列、不打断脚本）
    func clearOutput() {
        clearOutputSilently()
        publish()
    }

    // MARK: 消息回调（来自 session.js）

    fileprivate func onMessage(_ body: Any) {
        guard let d = body as? [String: Any], let type = d["type"] as? String else { return }
        switch type {
        case "ready":
            bootWatchdog?.cancel()
            bootWatchdog = nil
            if phase == .booting || phase == .idle { phase = .ready }
            flushReadyWaiters(true)

        case "error":
            let msg = d["text"] as? String ?? "unknown"
            failRun(id: -1, message: "error: Python 运行时加载失败：\(msg)")

        case "output":
            if let t = d["text"] as? String { appendOutput(t) }

        case "stage":
            break

        case "started":
            if let id = d["id"] as? Int, id == runID, phase == .ready { phase = .running }

        case "result":
            let id = d["id"] as? Int ?? -1
            let text = d["text"] as? String ?? ""
            let status = d["status"] as? String ?? "ok"
            finishRun(id: id, ret: text, status: status)

        default:
            break
        }
    }

    private func finishRun(id: Int, ret: String, status: String) {
        runWatchdog?.cancel()
        runWatchdog = nil
        guard id == runID, let c = runCont else { return }
        runCont = nil
        starting = false
        if !ret.isEmpty {
            appendOutput(ret.hasSuffix("\n") ? ret : ret + "\n")
        }
        publishNow()
        if pendingPrompt != nil {
            // 脚本已经结束，不会有下一次 prompt 了；把挂起的回调放掉，别让 WebKit 干等
            let reply = pendingPrompt
            pendingPrompt = nil
            prompt = ""
            reply?(nil)
        }
        // 脚本结束了：没消费掉的排队输入作废，别泼到下一个脚本上
        queue.removeAll()
        syncQueue()
        phase = .ready
        let out = runOutput.isEmpty ? (status == "ok" ? "" : "error: 脚本执行失败") : runOutput
        c.resume(returning: out)
    }

    /// WKUIDelegate 转过来的 prompt：带前缀的是 input() 请求，其余当普通 prompt 也是等输入
    fileprivate func handlePrompt(_ raw: String, reply: @escaping (String?) -> Void) {
        if raw == "@@LUMO_POLL@@" { reply(web != nil && runCont != nil ? "run" : nil); return }
        let promptText: String
        if raw.hasPrefix(Self.inputMark) {
            promptText = String(raw.dropFirst(Self.inputMark.count))
        } else {
            promptText = raw
        }
        // 1) 有预排队的：直接喂，不打扰用户
        if let item = queue.dequeue() {
            syncQueue()
            switch item {
            case .line(let s): reply(s)
            case .eof: reply(nil)
            }
            return
        }
        // 2) 没有排队的：挂起等用户（JS 线程就停在 window.prompt 里）
        pendingPrompt = reply
        prompt = promptText
        phase = .waitingInput
    }

    fileprivate func handleAlert(_ message: String) {
        appendOutput("⚠️ alert: \(message)\n")
    }

    // MARK: 输出缓冲

    private func appendOutput(_ text: String) {
        guard !text.isEmpty else { return }
        runOutput += text
        if runOutput.count > fullLimit {
            // 只留尾部，并尽量切在行边界上
            let keep = String(runOutput.suffix(fullLimit))
            if let nl = keep.firstIndex(of: "\n") {
                runOutput = String(keep[keep.index(after: nl)...])
            } else {
                runOutput = keep
            }
            if !truncated { truncated = true }
        }
        schedulePublish()
    }

    private func clearOutputSilently() {
        runOutput = ""
        truncated = false
        if !tail.isEmpty { tail = "" }
    }

    /// 合并 80ms 内的输出刷新：死循环狂打印时也只按帧刷 UI
    private func schedulePublish() {
        if publishing { return }
        publishing = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self = self else { return }
            self.publishing = false
            self.publish()
        }
    }

    private func publishNow() {
        publishing = false
        publish()
    }

    private func publish() {
        var t = runOutput
        if t.count > tailLimit {
            let keep = String(t.suffix(tailLimit))
            if let nl = keep.firstIndex(of: "\n") {
                t = "…\n" + String(keep[keep.index(after: nl)...])
            } else {
                t = "…" + keep
            }
        }
        if tail != t { tail = t }
    }

    // MARK: 工作区文件 → /work

    /// 把 work/ 里的文本文件同步到 Pyodide 的 /work（白名单 / 大小限制和 PythonRunner 一致）
    private func syncWorkFiles() async {
        guard let w = web else { return }
        let fm = FileManager.default
        let dir = ToolRunnerWorkRoot.url
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        var arr: [[String: Any]] = []
        for n in names where arr.count < 200 {
            let ext = (n as NSString).pathExtension.lowercased()
            guard ["py", "txt", "json", "csv", "md"].contains(ext) else { continue }
            let p = dir.appendingPathComponent(n)
            if let d = try? Data(contentsOf: p), d.count < 200_000,
               let s = String(data: d, encoding: .utf8) {
                arr.append(["name": n, "content": s])
            }
        }
        guard let d = try? JSONSerialization.data(withJSONObject: arr),
              let js = String(data: d, encoding: .utf8) else { return }
        _ = try? await w.evaluateJavaScript("LumoSession.syncFiles(\(Self.jsLiteral(js)))")
    }

    // MARK: JSON 字面量

    /// 把 Swift 字符串转成可以直接嵌进 JS 源码的字符串字面量
    static func jsLiteral(_ s: String) -> String {
        if let d = try? JSONSerialization.data(withJSONObject: [s]),
           let a = String(data: d, encoding: .utf8) {
            return String(a.dropFirst().dropLast())
        }
        return "\"\""
    }

    static func jsonArray(_ arr: [String]) -> String {
        if let d = try? JSONSerialization.data(withJSONObject: arr),
           let s = String(data: d, encoding: .utf8) {
            return s
        }
        return "[]"
    }
}

/// WKUserContentController 会强引用 handler，所以这里弱持 session；丢弃 WebView 时 detach，
/// 之后即使还有迟到的消息也落不到状态上。
final class SessionMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: PythonSession?

    init(_ target: PythonSession) {
        self.target = target
        super.init()
    }

    func detach() { target = nil }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        let body = message.body
        Task { @MainActor in self.target?.onMessage(body) }
    }
}

/// 把 Python 里的 window.prompt()（也就是 input()）接到原生输入队列上。
/// 关键：不立刻调用 completionHandler，JS 线程就一直挂在 prompt 里 ——
/// 这正好就是「脚本暂停、等用户输入」，不需要轮询也不需要 worker。
@MainActor
final class SessionPromptDelegate: NSObject, WKUIDelegate {
    private weak var target: PythonSession?

    init(_ target: PythonSession) {
        self.target = target
        super.init()
    }

    func detach() { target = nil }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        guard let t = target else { completionHandler(nil); return }
        t.handlePrompt(prompt, reply: completionHandler)
    }

    // 没人实现 alert 时 WebKit 直接把消息吞掉，这里顺手记到输出里，免得脚本像卡住
    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        target?.handleAlert(message)
        completionHandler()
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        target?.handleAlert(message)
        completionHandler(false)
    }
}
