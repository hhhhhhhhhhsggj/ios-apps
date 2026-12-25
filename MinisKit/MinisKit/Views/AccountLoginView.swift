import SwiftUI
import WebKit

// 反代账号绑定：在 App 内打开目标服务的登录页，登录完成后把该站点的 Cookie 绑定到目标。
// 只保存 Cookie 供反代转发使用；Cookie 原文写入 Documents/DevProxy/cookies-<id>.txt（文件保护 complete）。

struct LoginWebView: UIViewRepresentable {
    let url: URL
    let onFinish: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        wv.load(URLRequest(url: url))
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onFinish: (String) -> Void
        init(onFinish: @escaping (String) -> Void) { self.onFinish = onFinish }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onFinish(webView.url?.absoluteString ?? "")
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onFinish("加载失败：\(error.localizedDescription)")
        }
    }
}

@MainActor
struct AccountLoginView: View {
    let target: ReverseTarget
    /// OAuth 设备授权模式：非空时点「完成绑定」用 state 换取 Token（WorkBuddy）
    var oauthState: String? = nil
    var initialURL: URL? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = ReverseProxyStore.shared

    @State private var urlText: String = ""
    @State private var status = "在页面上完成登录后，点右上角「完成绑定」。"
    @State private var loading = false
    @State private var reloadToken = 0
    @State private var loginURL: URL?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("登录页 URL，例如 https://www.trae.ai/", text: $urlText)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Button("打开") {
                        if let u = normalizedURL { loginURL = u; reloadToken += 1 }
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .font(.footnote)
                    .disabled(normalizedURL == nil)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)

                if let u = loginURL {
                    LoginWebView(url: u, onFinish: { _ in })
                        .id(reloadToken)
                } else {
                    ContentUnavailableView("还没有登录页地址",
                                           systemImage: "person.crop.circle.badge.questionmark",
                                           description: Text("在上面填 \(target.name) 的登录页 URL，再点「打开」。"))
                }
            }
            .navigationTitle("登录并绑定 · \(target.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if loading {
                        ProgressView()
                    } else {
                        Button("完成绑定") { captureCookies() }
                            .font(.footnote.weight(.semibold))
                    }
                }
            }
            .onAppear {
                if let initial = initialURL {
                    urlText = initial.absoluteString
                    loginURL = initial
                } else {
                    urlText = target.loginURL ?? ""
                    if loginURL == nil, let u = normalizedURL { loginURL = u }
                }
            }
        }
    }

    private var normalizedURL: URL? {
        var s = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), let host = u.host, host.contains(".") else { return nil }
        return u
    }

    private func captureCookies() {
        guard !loading else { return }
        if let state = oauthState {
            loading = true
            status = "正在用 state 换取 Token…"
            Task { @MainActor in
                let r = await store.completeWorkBuddyLogin(state: state)
                loading = false
                switch r {
                case .success(let acc):
                    status = "已绑定 WorkBuddy（\(acc.nickname ?? acc.uid ?? "账号")）"
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    dismiss()
                case .failure(let msg):
                    status = msg.message
                }
            }
            return
        }
        loading = true
        status = "正在读取站点 Cookie…"
        let host = loginURL?.host ?? normalizedURL?.host ?? ""
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            Task { @MainActor in
                loading = false
                if let acc = store.bindAccount(targetID: target.id, cookies: cookies, host: host) {
                    status = "已绑定 \(acc.domain) · \(acc.cookieCount) 个 Cookie"
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    dismiss()
                } else {
                    status = "没有拿到 Cookie：请确认已在页面上登录成功，再点一次「完成绑定」。"
                }
            }
        }
    }
}
