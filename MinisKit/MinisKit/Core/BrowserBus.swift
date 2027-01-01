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
    /// AI 正在操作：锁定界面，防止误触打断
    @Published var isAIDriving = false

    private let isolated: Bool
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
        guard let u = Self.normalize(raw) else { return }
        if Self.isLoopbackOrigin(u) {
            openLocalSite(u, reveal: false)
            return
        }
        siteError = nil
        urlText = u.absoluteString
        reveal()
        webView.load(URLRequest(url: u))
    }

    /// 打开工作区里的本地文件（html / svg / 图片）——这是本地预览本身，直接展示。
    func openFile(_ u: URL, reveal: Bool = true) {
        siteError = nil
        urlText = u.absoluteString
        let dir = u.deletingLastPathComponent()
        if reveal { self.reveal() }
        webView.loadFileURL(u, allowingReadAccessTo: dir)
        note("打开本地文件 \(u.lastPathComponent)")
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
        let path = url.path.isEmpty ? "/" : url.path
        loading = true
        siteError = nil
        hasUnseenPage = !show
        Task { @MainActor [weak self] in
            do {
                let target = try await Task.detached(priority: .userInitiated) {
                    try DevHTTPServer.shared.siteURL(relativePath: path)
                }.value
                guard let self else { return }
                self.loading = false
                self.siteError = nil
                self.urlText = target.absoluteString
                if show { self.reveal() }
                self.webView.load(URLRequest(url: target))
                self.note("打开本地站点 \(path)")
            } catch {
                guard let self else { return }
                let text = error.localizedDescription
                self.loading = false
                self.siteError = text
                self.pageTitle = "本机服务未就绪"
                self.urlText = "about:blank"
                self.note("本地站点未能打开：\(text)")
                // 端口冲突必须让用户看到，所以这里主动展示错误页。
                self.reveal()
                self.webView.loadHTMLString(Self.siteErrorHTML(text), baseURL: nil)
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

    /// 仅在用户明确点击按钮后读取并返回页面内容；不修改 ChatEngine.draft。
    func handoffToAI(limit: Int = 3000) async -> String {
        let text = await readText(limit: limit)
        let title = pageTitle
        let url = urlText
        closeByUser()
        return "【当前页面】\(title)\n\(url)\n\n\(text)"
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
        isAIDriving = true
        defer { isAIDriving = false }
        guard let u = Self.normalize(raw) else { return "error: url 无效" }
        if Self.isLoopbackOrigin(u) {
            openLocalSite(u, reveal: show)
            for _ in 0..<12 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if !loading { break }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            if let error = siteError {
                return "error: 本机站点未能打开：\(error)"
            }
            let siteTitle = webView.title ?? pageTitle
            pageTitle = siteTitle
            return "已在本机回环端口打开：\(urlText)（\(siteTitle)）"
        }
        siteError = nil
        urlText = u.absoluteString
        loading = true
        hasUnseenPage = !show
        webView.load(URLRequest(url: u))
        if show { reveal() }
        // 等页面基本就绪
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !loading { break }
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        let t = webView.title ?? "(无标题)"
        pageTitle = t
        note("打开 \(u.host ?? "")")
        // 导航只返回状态；正文必须由 browser_text/browser_* 明确请求，避免污染聊天框。
        return "已打开网页：\(t)（正文未读取；需要内容时再调用 browser_text；界面未自动弹出，点浏览器按钮可查看）"
    }

    func evaluate(_ js: String) async -> String {
        await withCheckedContinuation { c in
            webView.evaluateJavaScript(js) { result, error in
                if let e = error {
                    c.resume(returning: "error: \(e.localizedDescription)")
                } else if let r = result {
                    c.resume(returning: "\(r)")
                } else {
                    c.resume(returning: "(无返回值)")
                }
            }
        }
    }

    /// 取正文（含可见链接）
    func readText(limit: Int = 6000) async -> String {
        let js = """
        (function(){
          var t = document.body ? document.body.innerText : '';
          var links = Array.from(document.querySelectorAll('a[href]'))
              .slice(0, 30)
              .map(function(a){ return '- ' + a.innerText.trim().slice(0,40)
                   + ' → ' + a.getAttribute('href'); })
              .join('\\n');
          return (t || '').slice(0, \(limit)) + '\\n\\n[链接]\\n' + links;
        })()
        """
        isAIDriving = true
        defer { isAIDriving = false }
        let r = await evaluate(js)
        note("读取正文")
        return r
    }

    func click(_ selector: String) async -> String {
        let js = """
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
        """
        isAIDriving = true
        defer { isAIDriving = false }
        let r = await evaluate(js)
        try? await Task.sleep(nanoseconds: 700_000_000)
        note("点击 \(selector)")
        return r
    }

    func typeText(_ selector: String, _ value: String) async -> String {
        let js = """
        (function(){
          var sel = \(Self.jsString(selector));
          var val = \(Self.jsString(value));
          var el = document.querySelector(sel);
          if (!el) return 'not found: ' + sel;
          el.focus();
          el.value = val;
          el.dispatchEvent(new Event('input', {bubbles:true}));
          el.dispatchEvent(new Event('change', {bubbles:true}));
          return 'typed into ' + sel;
        })()
        """
        isAIDriving = true
        defer { isAIDriving = false }
        let r = await evaluate(js)
        note("输入 \(selector)")
        return r
    }

    func scroll(_ dy: Int) async -> String {
        isAIDriving = true
        defer { isAIDriving = false }
        let r = await evaluate("window.scrollBy(0, \(dy)); String(window.scrollY)")
        note("滚动 \(dy)")
        return "scrollY = \(r)"
    }

    func goBack() async -> String {
        if webView.canGoBack { webView.goBack(); return "已后退" }
        return "没有上一页"
    }

    func reload() { webView.reload() }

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

    nonisolated func webView(_ webView: WKWebView,
                             didStartProvisionalNavigation navigation: WKNavigation!) {
        Task { @MainActor in
            self.loading = true
            self.urlText = webView.url?.absoluteString ?? self.urlText
        }
    }

    nonisolated func webView(_ webView: WKWebView,
                             didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.loading = false
            self.pageTitle = webView.title ?? "网页"
            self.urlText = webView.url?.absoluteString ?? self.urlText
        }
    }

    nonisolated func webView(_ webView: WKWebView,
                             didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.loading = false }
    }

    nonisolated func webView(_ webView: WKWebView,
                             didFailProvisionalNavigation navigation: WKNavigation!,
                             withError error: Error) {
        Task { @MainActor in self.loading = false }
    }
}

// MARK: - 面板

struct BrowserPanel: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
struct WebSheet: View {
    @ObservedObject private var bus = BrowserBus.shared
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""

    // MARK: 状态栏

    @ViewBuilder
    private var statusBar: some View {
        if bus.isAIDriving || !bus.actions.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                if bus.isAIDriving {
                    HStack(spacing: 5) {
                        Circle().fill(Color.green).frame(width: 5, height: 5)
                        Text("AI 正在操作")
                            .font(.system(size: 10, weight: .medium))
                        Spacer()
                        Text("界面已锁定")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                }
                ForEach(Array(bus.actions.suffix(2)), id: \.self) { a in
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 8))
                        Text(a).font(.system(size: 10)).lineLimit(1)
                        Spacer()
                    }
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color(.secondarySystemBackground).opacity(0.6))
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 地址栏
                HStack(spacing: 6) {
                    Button {
                        Task { _ = await bus.goBack() }
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .disabled(!bus.webView.canGoBack)

                    Button {
                        bus.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }

                    TextField("网址", text: $address)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .font(.system(size: 13))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(.secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .onSubmit {
                            // 用户在界面上主动输入地址：属于用户操作，直接展示当前浮窗。
                            bus.reveal()
                            _ = Task { await bus.navigate(address, reveal: true) }
                        }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

                statusBar

                ZStack(alignment: .top) {
                    BrowserPanel(webView: bus.webView)

                    // AI 操控期间拦截点击，避免误触打断
                    if bus.isAIDriving {
                        Color.black.opacity(0.04)
                            .contentShape(Rectangle())
                            .onTapGesture { }
                            .overlay(alignment: .bottom) {
                                HStack(spacing: 6) {
                                    ProgressView().scaleEffect(0.7)
                                    Text("AI 正在操作，请勿打扰")
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(.bottom, 16)
                            }
                    }

                    if bus.loading {
                        ProgressView()
                            .padding(16)
                            .background(.ultraThinMaterial,
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .padding(.top, 40)
                    }
                }

                Button {
                    Task {
                        let page = await bus.handoffToAI()
                        ChatEngine.shared.draft = page
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                        Text("把这一页交给 AI")
                    }
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial)
                }
                .buttonStyle(.plain)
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
            .interactiveDismissDisabled(false)
            .onAppear { address = bus.urlText }
            .onChange(of: bus.urlText) { _, v in
                if !v.isEmpty { address = v }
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
                    Image(systemName: "safari.fill").font(.system(size: 12)).foregroundStyle(.tint)
                    Text(bus.pageTitle).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    if bus.loading { ProgressView().scaleEffect(0.6) }
                    Spacer()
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
                .simultaneousGesture(TapGesture(count: 2).onEnded { minimized.toggle() })

                if !minimized {
                    Divider()
                    if let siteError = bus.siteError, !siteError.isEmpty {
                        Text(siteError)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.08))
                    }
                    WebSheet()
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
