import SwiftUI
import WebKit

/// 常驻浏览器：模型操作与用户观看是同一个 WebView，实时同步
@MainActor
final class BrowserBus: NSObject, ObservableObject {
    static let shared = BrowserBus()

    let webView: WKWebView
    @Published var isOpen = false
    @Published var pageTitle = "浏览器"
    @Published var urlText = ""
    @Published var loading = false
    @Published var lastAction = ""
    /// 用户手动操作后，把页面内容交给对话
    @Published var handoff: String?
    /// 最近操作记录（给用户看 AI 在干什么）
    @Published var actions: [String] = []
    /// AI 正在操作：锁定界面，防止误触打断
    @Published var isAIDriving = false

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        webView = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
    }

    // MARK: 打开/关闭

    func open(_ raw: String, title: String? = nil) {
        isOpen = true
        guard let u = Self.normalize(raw) else { return }
        urlText = u.absoluteString
        webView.load(URLRequest(url: u))
    }

    /// 打开工作区里的本地文件（html / svg / 图片）
    func openFile(_ u: URL) {
        isOpen = true
        urlText = u.absoluteString
        let dir = u.deletingLastPathComponent()
        webView.loadFileURL(u, allowingReadAccessTo: dir)
        note("打开本地文件 \(u.lastPathComponent)")
    }

    func close() { isOpen = false }

    private func note(_ text: String) {
        lastAction = text
        actions.append(text)
        if actions.count > 40 { actions.removeFirst(20) }
    }

    /// 把当前页面内容交给对话输入框
    func handoffToAI(limit: Int = 3000) async {
        let text = await readText(limit: limit)
        let title = pageTitle
        let url = urlText
        handoff = "【当前页面】\(title)\n\(url)\n\n\(text)"
        isOpen = false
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

    func navigate(_ raw: String) async -> String {
        isAIDriving = true
        defer { isAIDriving = false }
        guard let u = Self.normalize(raw) else { return "error: url 无效" }
        isOpen = true
        urlText = u.absoluteString
        loading = true
        webView.load(URLRequest(url: u))
        // 等页面基本就绪
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !loading { break }
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        let t = webView.title ?? "(无标题)"
        pageTitle = t
        note("打开 \(u.host ?? "")")
        return "已打开：\(u.absoluteString)\n标题：\(t)"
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
                            _ = Task { await bus.navigate(address) }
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
                    Task { await bus.handoffToAI() }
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
                        bus.close()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        bus.close()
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
                    Button { bus.isOpen = false } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.secondary)
                    }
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
