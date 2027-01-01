import SwiftUI
import WebKit

/// 常驻浏览器：模型操作与用户观看是同一个 WebView，实时同步
@MainActor
final class BrowserBus: NSObject, ObservableObject {
    static let shared = BrowserBus()

    let webView: WKWebView
    /// 浮窗展示状态：对外只允许「显示」。工具返回、sheet 收起等外部把 isOpen 写成 false 都会被忽略，
    /// 浮窗只由用户点 × / 关闭（`closeByUser()`）收起，不因 AI 工具结束自动关闭。
    @Published private var openState = false
    var isOpen: Bool {
        get { openState }
        set {
            if newValue { openState = true }
        }
    }
    /// AI 在后台准备好了页面但默认没有弹出浮窗；用户点击浏览器入口即可查看。
    @Published var hasUnseenPage = false
    /// 本机站点未能打开时的明确原因（例如端口被占用）。
    @Published var siteError: String?
    @Published var pageTitle = "浏览器"
    @Published var urlText = ""
    @Published var loading = false
    @Published var lastAction = ""
    /// 页面正文只由用户明确点击“把这一页交给 AI”时生成，不作为自动状态推送。
    /// 最近操作记录（给用户看 AI 在干什么）
    @Published var actions: [String] = []
    /// 单次工具忙碌与用户独占是两种状态。关闭、最小化、工具结束都不会交还控制权。
    @Published private(set) var isAIDriving = false
    @Published private(set) var isUserInControl = false
    private var generation: UInt64 = 0
    private var navigationID: UInt64 = 0
    private var currentNavigation: WKNavigation?
    private let retired = NSHashTable<WKNavigation>(options: [.weakMemory, .objectPointerPersonality])
    private let isolated: Bool

    static let pausedReceipt = "error: 用户已接管内置浏览器，自动化已停止。请等待用户手动交还，不要重试。"
    private var unavailable: String {
        if isUserInControl { return Self.pausedReceipt }
        return Task.isCancelled ? "error: 浏览器操作已取消" : "error: 浏览器正在执行其他操作"
    }

    func takeControl() {
        guard !isolated, !isUserInControl else { return }
        generation &+= 1
        isUserInControl = true
        isAIDriving = false
        retireNavigation()
        webView.stopLoading()
        loading = false
        urlText = webView.url?.absoluteString ?? urlText
        note("已停止浏览器自动化")
    }

    func handBack() {
        guard !isolated, isUserInControl else { return }
        isUserInControl = false
        note("已交还，等待新操作")
    }

    /// 仅可见浏览器串行执行工具。交还不复用旧代的结果或 defer。
    private var canAutomate: Bool {
        isolated || (!isUserInControl && !isAIDriving && !Task.isCancelled)
    }

    private func beginAutomation() -> UInt64? {
        guard canAutomate else { return nil }
        isAIDriving = true
        return generation
    }

    private func isCurrent(_ ticket: UInt64) -> Bool {
        isolated || (!isUserInControl && generation == ticket && !Task.isCancelled)
    }

    private func endAutomation(_ ticket: UInt64) {
        if generation == ticket { isAIDriving = false }
    }

    /// 每次新导航也使旧回环地址解析失效；弱引用不会保留已淘汰的 WebKit 对象。
    private func retireNavigation() {
        guard !isolated else { return }
        navigationID &+= 1
        if let currentNavigation { retired.add(currentNavigation) }
        currentNavigation = nil
    }

    private func track(_ navigation: WKNavigation?) {
        guard !isolated, let navigation, !retired.contains(navigation), navigation !== currentNavigation else { return }
        retireNavigation()
        currentNavigation = navigation
    }

    private func accepts(_ navigation: WKNavigation?) -> Bool {
        if isolated { return true }
        guard let navigation else { return false }
        return !retired.contains(navigation) && navigation === currentNavigation
    }

    /// 用户浏览器的视口脚本（隔离实例不持有）。换视口时只精确移除这一条，不动其它用户脚本。
    private var viewportUserScript: WKUserScript?
    override convenience init() { self.init(isolated: false) }

    /// 外部 Agent 不能读取 Lumo 内置浏览器的登录态、本地预览或历史记录。
    init(isolated: Bool) {
        self.isolated = isolated
        let cfg = WKWebViewConfiguration()
        if isolated { cfg.websiteDataStore = .nonPersistent() }
        cfg.allowsInlineMediaPlayback = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = !isolated
        webView = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        // 重启后读回用户保存的 UA / 视口偏好。隔离实例（MCP 等外部 Agent）不读也不套用。
        if !isolated { LumoBrowserPrefs.applyStored(to: self) }
    }

    // MARK: 用户浏览器外观（UA / 视口）
    //
    // 只作用于用户自己的浏览器页面（BrowserBus.shared）。`isolated` 实例（MCP 等外部 Agent）
    // 保持系统默认 UA 与视口，也不共享这个数据仓，清 Cookie 不会波及它。

    /// 套用 UA 与视口脚本：
    /// · UA 写入 `WKWebView.customUserAgent`，由下一次请求带上；已加载的页面靠重载一次生效；
    /// · 视口脚本登记为每次加载在文档结束时执行的用户脚本，并立即注入当前文档，所以当前页面马上按新视口排版；
    /// · 传 nil / 空表示恢复系统默认 UA、去掉视口脚本，此时重载一次让页面自己的 viewport 复原。
    func applyAppearance(userAgent: String?, viewportScript: String?, reload: Bool = true) {
        guard !isolated else { return }
        let trimmed = (userAgent ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let nextUA: String? = trimmed.isEmpty ? nil : trimmed
        let uaChanged = webView.customUserAgent != nextUA
        webView.customUserAgent = nextUA

        let controller = webView.configuration.userContentController
        let hadScript = viewportUserScript != nil
        if let old = viewportUserScript {
            let keep = controller.userScripts.filter { $0 !== old && $0.source != old.source }
            controller.removeAllUserScripts()
            for existing in keep { controller.addUserScript(existing) }
            viewportUserScript = nil
        }
        let source = viewportScript ?? ""
        if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let script = WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            controller.addUserScript(script)
            viewportUserScript = script
            // 已加载的文档不会重跑新的用户脚本，直接注入一次让改动立即可见。
            if webView.url != nil { webView.evaluateJavaScript(source, completionHandler: nil) }
        }
        // UA 改变、或从自定义视口切回默认（要还原页面自己的 viewport）时重载当前页；AI 操作中不打断。
        let needsReload = uaChanged || (hadScript && source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if reload, needsReload, !isAIDriving, webView.url != nil { webView.reload() }
    }

    // MARK: 打开/关闭

    /// 打开一个网址。
    /// · 回环地址（DevHTTPServer 提供的 work/Sites）：走持久回环服务加载，**不**自动弹出浮窗；用户点浏览器入口才查看；
    /// · 其它网址：调用方（open_url 的 show:true 分支）已明确要求展示，因此这里展示浮窗。
    func open(_ raw: String, title: String? = nil) {
        guard canAutomate, let u = Self.normalize(raw) else { return }
        if Self.isLoopbackOrigin(u) {
            openLocalSite(u, reveal: false)
            return
        }
        siteError = nil
        urlText = u.absoluteString
        reveal()
        track(webView.load(URLRequest(url: u)))
    }

    /// 打开工作区里的本地文件（html / svg / 图片）——这是本地预览本身，直接展示。
    func openFile(_ u: URL, reveal: Bool = true) {
        guard canAutomate else { return }
        siteError = nil
        urlText = u.absoluteString
        let dir = u.deletingLastPathComponent()
        if reveal { self.reveal() }
        track(webView.loadFileURL(u, allowingReadAccessTo: dir))
        note("打开本地文件")
    }

    /// 仅原生地址栏调用。人工指令不进入模型工具，不拼接回执，也不会解除接管。
    func browseByUser(_ raw: String) -> Bool {
        guard !isolated, !isAIDriving, let u = Self.normalize(raw),
              let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
              u.host != nil, u.user == nil, u.password == nil else { return false }
        siteError = nil
        hasUnseenPage = false
        urlText = u.absoluteString
        if Self.isLoopbackOrigin(u) {
            openLocalSite(u, reveal: false)
            hasUnseenPage = false
        } else {
            track(webView.load(URLRequest(url: u)))
        }
        return true
    }

    func backByUser() {
        guard !isolated, !isAIDriving, webView.canGoBack else { return }
        siteError = nil
        track(webView.goBack())
    }

    func forwardByUser() {
        guard !isolated, !isAIDriving, webView.canGoForward else { return }
        siteError = nil
        track(webView.goForward())
    }

    /// 展示浮窗（用户点击浏览器入口 / 调用方明确要求展示）。
    func reveal() {
        openState = true
        hasUnseenPage = false
    }

    /// 用户主动关闭浮窗（× / 「关闭」）。工具结束不会走到这里。
    func closeByUser() {
        openState = false
        hasUnseenPage = false
    }

    /// 兼容旧调用：只表示用户关闭。
    func close() { closeByUser() }

    // MARK: 本机回环站点（work/Sites）

    /// 是否为回环 http 地址（DevHTTPServer 的本地站点端口）。
    static func isLoopbackOrigin(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http", let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    /// 通过 DevHTTPServer 的持久回环端口加载 work/Sites 里的页面。
    /// 服务已在运行时复用当前端口；未运行则在默认端口启动并保持运行，直到用户在服务面板手动停止。
    /// 端口被占用等错误会写入 `siteError` 并显示错误页，明确告知用户，不伪装成已连接。
    private func openLocalSite(_ url: URL, reveal show: Bool) {
        retireNavigation()
        let request = navigationID
        let path = url.path.isEmpty ? "/" : url.path
        loading = true
        siteError = nil
        hasUnseenPage = !show
        Task { @MainActor [weak self] in
            guard self?.navigationID == request else { return }
            do {
                let target = try await Task.detached(priority: .userInitiated) {
                    try DevHTTPServer.shared.siteURL(relativePath: path)
                }.value
                guard let self, self.navigationID == request else { return }
                self.loading = false
                self.siteError = nil
                self.urlText = target.absoluteString
                if show { self.reveal() }
                self.track(self.webView.load(URLRequest(url: target)))
                self.note("打开本地站点")
            } catch {
                guard let self, self.navigationID == request else { return }
                let text = error.localizedDescription
                self.loading = false
                self.siteError = text
                self.pageTitle = "本机服务未就绪"
                self.urlText = "about:blank"
                self.note("本地站点未能打开")
                // 端口冲突必须让用户看到，所以这里主动展示错误页。
                self.reveal()
                self.track(self.webView.loadHTMLString(Self.siteErrorHTML(text), baseURL: nil))
            }
        }
    }

    private static func siteErrorHTML(_ message: String) -> String {
        let escaped = message
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>本机服务未就绪</title>
        <style>body{font:16px -apple-system,sans-serif;padding:28px;line-height:1.6;color:#111}h1{font-size:17px}p{color:#444;word-break:break-word}</style>
        </head><body><h1>本机开发服务没有就绪</h1><p>\(escaped)</p><p>请到「设置 → 后台保护 → 本机开发服务」查看端口占用，更换端口后重试。</p></body></html>
        """
    }

    private func note(_ text: String) {
        lastAction = text
        actions.append(text)
        if actions.count > 40 { actions.removeFirst(20) }
    }

    /// 单独的用户指令，不随交还触发；不附加地址、标题或输入内容。
    func handoffToAI(limit: Int = 3000) async -> String {
        let ticket = generation
        guard canAutomate else { return unavailable }
        let text = await readText(limit: limit)
        guard isCurrent(ticket) else { return Self.pausedReceipt }
        guard !text.hasPrefix("error:") else { return text }
        return "【当前页面】\n\n\(text)"
    }

    func prepareDraftByUser() {
        guard !isolated, canAutomate else { return }
        let ticket = generation
        Task { @MainActor [weak self] in
            guard let self, self.isCurrent(ticket) else { return }
            let page = await self.handoffToAI()
            guard self.isCurrent(ticket), page.hasPrefix("【当前页面】") else { return }
            ChatEngine.shared.draft = page
            self.closeByUser()
        }
    }

    static func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") {
            if s.contains(".") && !s.contains(" ") {
                s = "https://" + s
            } else {
                let q = s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                s = "https://www.bing.com/search?q=" + q
            }
        }
        return URL(string: s)
    }

    // MARK: 模型可调用的操作

    /// AI 发起的导航：默认**不**弹出浮窗（`reveal` 默认 false），只把页面准备在后台，用户点击浏览器入口即可查看。
    /// 浮窗不会因为工具返回而关闭，也不会因为工具结束被系统 sheet 收起（见 `isOpen` 的写入规则）。
    func navigate(_ raw: String, reveal show: Bool = false) async -> String {
        guard let ticket = beginAutomation() else { return unavailable }
        defer { endAutomation(ticket) }
        guard let u = Self.normalize(raw) else { return "error: url 无效" }
        let local = Self.isLoopbackOrigin(u)
        if local {
            openLocalSite(u, reveal: show)
        } else {
            siteError = nil
            urlText = u.absoluteString
            loading = true
            hasUnseenPage = !show
            track(webView.load(URLRequest(url: u)))
            if show { reveal() }
        }
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard isCurrent(ticket) else { return Self.pausedReceipt }
            if !loading { break }
        }
        try? await Task.sleep(nanoseconds: local ? 300_000_000 : 400_000_000)
        guard isCurrent(ticket) else { return Self.pausedReceipt }
        if local, let error = siteError {
            return "error: 本机站点未能打开：\(error)"
        }
        let t = webView.title ?? (local ? pageTitle : "(无标题)")
        pageTitle = t
        if local { return "已在本机回环端口打开" }
        note("打开网页")
        // 共享页的工具状态不包含可能由站点回显的标题。
        let title = isolated ? "：\(t)" : ""
        return "已打开网页\(title)（正文未读取；需要内容时再调用 browser_text；界面未自动弹出，点浏览器按钮可查看）"
    }

    /// 仅运行本类内的固定脚本。WebKit 已经收到的脚本无法撤回，先检查代际再解包结果。
    private func evaluate(_ js: String, ticket: UInt64) async -> String {
        guard isCurrent(ticket) else { return Self.pausedReceipt }
        return await withCheckedContinuation { c in
            webView.evaluateJavaScript(js) { [weak self] result, error in
                guard let self, self.isCurrent(ticket) else {
                    c.resume(returning: Self.pausedReceipt)
                    return
                }
                if let e = error {
                    c.resume(returning: self.isolated ? "error: \(e.localizedDescription)" : "error: 页面操作失败")
                } else if let r = result {
                    c.resume(returning: "\(r)")
                } else {
                    c.resume(returning: "(无返回值)")
                }
            }
        }
    }

    /// 仅取可见正文和链接，先跳过表单、编辑器和消息日志，再访问文本节点。
    private static func visibleTextScript(limit: Int) -> String {
        """
        (function(){
          const root = document.body;
          if (!root) return '';
          const limit = \(min(max(limit, 1), 30000));
          const skip = 'script,style,noscript,template,form,input,textarea,select,option,output,datalist,[contenteditable],[role=textbox],[role=searchbox],[role=combobox],[role=log],[aria-hidden=true],[hidden]';
          const visible = el => !el.closest(skip) && el.getClientRects().length && getComputedStyle(el).visibility === 'visible';
          const walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
          let text = '', node;
          const links = new Map();
          while (text.length < limit && (node = walk.nextNode())) {
            const el = node.parentElement;
            if (!el || !visible(el)) continue;
            const line = node.data.trim();
            if (!line) continue;
            text += line.slice(0, limit - text.length) + '\\n';
            const a = el.closest('a[href]');
            if (a && links.size < 30 && !links.has(a)) {
              try {
                const url = new URL(a.href);
                if (url.protocol === 'https:' || url.protocol === 'http:') {
                  links.set(a, '- ' + line.slice(0, 40) + ' → ' + (url.origin + url.pathname).slice(0, 300));
                }
              } catch (_) {}
            }
          }
          return text.slice(0, limit) + '\\n\\n[链接]\\n' + Array.from(links.values()).join('\\n');
        })()
        """
    }

    func readText(limit: Int = 6000) async -> String {
        guard let ticket = beginAutomation() else { return unavailable }
        defer { endAutomation(ticket) }
        let js = isolated ? """
        (function(){
          var t = document.body ? document.body.innerText : '';
          var links = Array.from(document.querySelectorAll('a[href]'))
              .slice(0, 30)
              .map(function(a){ return '- ' + a.innerText.trim().slice(0,40)
                   + ' → ' + a.getAttribute('href'); })
              .join('\\n');
          return (t || '').slice(0, \(limit)) + '\\n\\n[链接]\\n' + links;
        })()
        """ : Self.visibleTextScript(limit: limit)
        let r = await evaluate(js, ticket: ticket)
        guard isCurrent(ticket) else { return Self.pausedReceipt }
        note("读取正文")
        return r
    }

    func click(_ selector: String) async -> String {
        guard let ticket = beginAutomation() else { return unavailable }
        defer { endAutomation(ticket) }
        let js = isolated ? """
        (function(){
          var sel = \(Self.jsString(selector));
          var el = document.querySelector(sel);
          if (!el) {
            el = Array.from(document.querySelectorAll('a,button,[role=button],input[type=submit]'))
                 .find(function(e){ return (e.innerText||e.value||'').trim().indexOf(sel) >= 0; });
          }
          if (!el) return 'not found: ' + sel;
          el.scrollIntoView({block:'center'});
          el.click();
          return 'clicked: ' + ((el.innerText||el.value||el.tagName) + '').trim().slice(0,40);
        })()
        """ : """
        (function(){
          const sel = \(Self.jsString(selector));
          let el;
          try { el = document.querySelector(sel); } catch (_) {}
          if (!el && sel) {
            el = Array.from(document.querySelectorAll('a,button,[role=button]')).find(e =>
              !e.closest('[contenteditable],[role=textbox]') && !e.querySelector('input,textarea,select,[contenteditable]') && (e.innerText || '').trim().includes(sel));
          }
          if (!el) return 'not found';
          el.scrollIntoView({block:'center'});
          el.click();
          return 'clicked';
        })()
        """
        let r = await evaluate(js, ticket: ticket)
        guard isCurrent(ticket) else { return Self.pausedReceipt }
        try? await Task.sleep(nanoseconds: 700_000_000)
        guard isCurrent(ticket) else { return Self.pausedReceipt }
        note("点击")
        return r
    }

    func typeText(_ selector: String, _ value: String) async -> String {
        guard let ticket = beginAutomation() else { return unavailable }
        defer { endAutomation(ticket) }
        let js = """
        (function(){
          var sel = \(Self.jsString(selector));
          var val = \(Self.jsString(value));
          var el = document.querySelector(sel);
          const isolated = \(isolated ? "true" : "false");
          if (!el) return isolated ? 'not found: ' + sel : 'not found';
          if (!isolated && el.matches('input[type=password],input[type=hidden],input[type=file],[autocomplete*=password],[autocomplete=one-time-code]')) return 'error: 此处需要手动输入';
          el.focus();
          el.value = val;
          el.dispatchEvent(new Event('input', {bubbles:true}));
          el.dispatchEvent(new Event('change', {bubbles:true}));
          return isolated ? 'typed into ' + sel : 'typed';
        })()
        """
        let r = await evaluate(js, ticket: ticket)
        guard isCurrent(ticket) else { return Self.pausedReceipt }
        note("输入")
        return r
    }

    func scroll(_ dy: Int) async -> String {
        guard let ticket = beginAutomation() else { return unavailable }
        defer { endAutomation(ticket) }
        let r = await evaluate("window.scrollBy(0, \(dy)); String(window.scrollY)", ticket: ticket)
        guard isCurrent(ticket) else { return Self.pausedReceipt }
        note("滚动 \(dy)")
        return "scrollY = \(r)"
    }

    func goBack() async -> String {
        guard canAutomate else { return unavailable }
        if webView.canGoBack { track(webView.goBack()); return "已后退" }
        return "没有上一页"
    }

    /// 原生刷新按钮和浏览器偏好页的重载；不是模型工具。
    func reload() {
        guard !isAIDriving else { return }
        siteError = nil
        track(webView.reload())
    }

    static func jsString(_ s: String) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data()
        let a = String(data: d, encoding: .utf8) ?? "[\"\"]"
        return String(a.dropFirst().dropLast())
    }
}

// MARK: - 导航代理

extension BrowserBus: WKNavigationDelegate {
    /// 同时约束重定向与脚本导航，不调起外部 App。
    static func allowsIsolated(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, host.contains("."), !host.hasSuffix("."),
              !host.contains(":"), !host.hasSuffix(".localhost"), !host.hasSuffix(".local"),
              let last = host.utf8.last, (97...122).contains(last) else { return false }
        return true
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = !isolated || Self.allowsIsolated(navigationAction.request.url)
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // 站内链接和手势也会产生新导航；只拒绝已经失效的导航对象。
        track(navigation)
        guard accepts(navigation) else { return }
        loading = true
        urlText = webView.url?.absoluteString ?? urlText
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard accepts(navigation) else { return }
        loading = false
        pageTitle = webView.title ?? "网页"
        urlText = webView.url?.absoluteString ?? urlText
        retireNavigation()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard accepts(navigation) else { return }
        loading = false
        retireNavigation()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        guard accepts(navigation) else { return }
        loading = false
        retireNavigation()
    }
}

// MARK: - 面板

struct BrowserPanel: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// 两个浏览器入口共享控制栏。交还需单独确认，避免连点把刚停止的自动化重新放行。
@MainActor
struct BrowserControlBar: View {
    @ObservedObject private var bus = BrowserBus.shared
    @State private var confirmReturn = false

    var body: some View {
        HStack(spacing: 6) {
            Label(bus.isUserInControl ? "你在控制" : (bus.isAIDriving ? "AI 正在操作" : "AI 待命"),
                  systemImage: bus.isUserInControl ? "hand.raised.fill" : "sparkles")
                .lineLimit(1)
            Spacer(minLength: 0)
            if bus.isUserInControl {
                Button("交还给 AI") { confirmReturn = true }
                    .confirmationDialog("允许 AI 再次操作、读取这个页面？", isPresented: $confirmReturn, titleVisibility: .visible) {
                        Button("交还给 AI") { bus.handBack() }
                        Button("继续手动浏览", role: .cancel) {}
                    } message: {
                        Text("请先离开含私人消息的页面。交还不会发送页面，也不会重放已停止的操作。")
                    }
            } else {
                Button(role: .destructive) { bus.takeControl() } label: {
                    Label("停止并接管", systemImage: "stop.circle.fill")
                }
                .accessibilityHint("停止自动化，禁止 AI 操作和读取这个浏览器，直到手动交还")
            }
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.bordered)
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
        .background(Color(.secondarySystemBackground))
    }
}

@MainActor
struct BrowserHistoryControls: View {
    @ObservedObject private var bus = BrowserBus.shared

    var body: some View {
        HStack(spacing: 0) {
            Button { bus.backByUser() } label: {
                Image(systemName: "chevron.backward").frame(width: 34, height: 40)
            }
            .disabled(!bus.webView.canGoBack)
            .accessibilityLabel("后退")
            Button { bus.forwardByUser() } label: {
                Image(systemName: "chevron.forward").frame(width: 34, height: 40)
            }
            .disabled(!bus.webView.canGoForward)
            .accessibilityLabel("前进")
            Button { bus.reload() } label: {
                Image(systemName: "arrow.clockwise").frame(width: 34, height: 40)
            }
            .accessibilityLabel("重新载入")
        }
        .disabled(bus.isAIDriving)
    }
}

@MainActor
struct WebSheet: View {
    @ObservedObject private var bus = BrowserBus.shared
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @FocusState private var editing: Bool
    @State private var invalidAddress = false
    private let floating: Bool

    init(floating: Bool = false) {
        self.floating = floating
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                BrowserControlBar()
                HStack(spacing: 6) {
                    BrowserHistoryControls()
                    TextField("网址", text: $address)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .font(.system(size: 13))
                        .textFieldStyle(.roundedBorder)
                        .focused($editing)
                        .disabled(bus.isAIDriving)
                        .onSubmit {
                            invalidAddress = !bus.browseByUser(address)
                            if !invalidAddress { editing = false }
                        }
                }
                .padding(.horizontal, 10)
                if invalidAddress {
                    Text("请输入有效的 http 或 https 地址").font(.caption).foregroundStyle(.red)
                } else if !bus.lastAction.isEmpty && !bus.isUserInControl && !floating {
                    Text(bus.lastAction).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }

                ZStack(alignment: .top) {
                    BrowserPanel(webView: bus.webView)
                        .allowsHitTesting(!bus.isAIDriving)
                        .accessibilityHidden(bus.isAIDriving)
                    if bus.loading {
                        ProgressView().padding(.top, 8).allowsHitTesting(false)
                    }
                }

                if !bus.isUserInControl {
                    Button { bus.prepareDraftByUser() } label: {
                        Label("把这一页交给 AI", systemImage: "wand.and.stars")
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial)
                    }
                    .buttonStyle(.plain)
                    .disabled(bus.isAIDriving || bus.loading || bus.urlText.isEmpty)
                }
            }
            .navigationTitle(bus.pageTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        bus.closeByUser()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        bus.closeByUser()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 19))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .toolbar(floating ? .hidden : .visible, for: .navigationBar)
            .interactiveDismissDisabled(false)
            .onAppear { address = bus.urlText }
            .onChange(of: bus.urlText) { _, v in
                if !editing && !v.isEmpty { address = v; invalidAddress = false }
            }
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// 浮动浏览器小窗：可拖动、缩放、最小化；× 只关闭窗口不停止 AI 操作
@MainActor
struct FloatingBrowser: View {
    @ObservedObject private var bus = BrowserBus.shared
    @State private var offset: CGSize = .zero
    @State private var base: CGSize?
    @State private var size: CGSize = .zero
    @State private var sizeBase: CGSize?
    @State private var minimized = false
    @State private var maximized = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let bounds = geo.size
            let maxW = max(1, bounds.width - 12)
            let maxH = max(1, bounds.height - 12)
            let w = minimized ? min(184, maxW) : (maximized ? maxW : min(size.width > 0 ? size.width : 510, maxW))
            let h = minimized ? min(44, maxH) : (maximized ? maxH : min(size.height > 0 ? size.height : 375, maxH))
            let dx = max(0,(maxW - w)/2)
            let dy = max(0,(maxH - h)/2)
            let clipped = CGSize(width:min(dx,max(-dx,offset.width)),height:min(dy,max(-dy,offset.height)))
            let cx = bounds.width/2 + clipped.width
            let cy = bounds.height/2 + clipped.height

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if minimized {
                        Text(bus.isUserInControl ? "你在控制" : (bus.isAIDriving ? "AI 操作中" : "AI 待命"))
                            .font(.caption.weight(.semibold)).lineLimit(1)
                        if !bus.isUserInControl {
                            Button(role: .destructive) { bus.takeControl() } label: {
                                Image(systemName: "stop.circle.fill").frame(width: 28, height: 28)
                            }
                            .accessibilityLabel("停止并接管")
                        }
                    } else {
                        Image(systemName: "safari.fill").font(.system(size: 12)).foregroundStyle(.tint)
                        Text(bus.pageTitle).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            .onTapGesture(count: 2) { minimized = true }
                        if bus.loading { ProgressView().scaleEffect(0.6) }
                    }
                    Spacer(minLength: 0)
                    if !minimized {
                        Button { maximized.toggle() } label: {
                            Image(systemName:maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .frame(width:26,height:28)
                        }.accessibilityLabel(maximized ? "恢复窗口" : "最大化")
                    }
                    Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        if !minimized { offset = CGSize(width: max(0,bounds.width/2-100),height:max(0,bounds.height/2-100)) }
                        minimized.toggle()
                    } } label: {
                        Image(systemName: minimized ? "plus.rectangle" : "minus.circle").font(.system(size: 14))
                    }
                    Button { bus.closeByUser() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("关闭浮窗")
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color(uiColor:.secondarySystemBackground))
                .contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace:.global).onChanged { v in
                    if base == nil { base = clipped }
                    let b = base ?? .zero
                    offset = CGSize(width:min(dx,max(-dx,b.width + v.translation.width)), height:min(dy,max(-dy,b.height + v.translation.height)))
                }.onEnded { _ in base = nil })

                if !minimized {
                    Divider()
                    if let siteError = bus.siteError, !siteError.isEmpty {
                        Text(siteError)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.08))
                    }
                    WebSheet(floating: true)
                }
            }
            .frame(width: w, height: h)
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
            .overlay(alignment: .bottomTrailing) {
                if !minimized && !maximized {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 22).contentShape(Rectangle())
                        .gesture(DragGesture().onChanged { v in
                            if sizeBase == nil { sizeBase = CGSize(width: w, height: h) }
                            let b = sizeBase ?? CGSize(width: w, height: h)
                            size = CGSize(width: min(maxW,max(280, b.width + v.translation.width)),
                                          height: min(maxH,max(200, b.height + v.translation.height)))
                        }.onEnded { _ in sizeBase = nil })
                }
            }
            .position(x: cx, y: cy)
            .onChange(of:bus.urlText) { _,_ in if minimized { minimized = false } }
            .onChange(of:bounds) { _,_ in base = nil; sizeBase = nil }
        }
    }
}
