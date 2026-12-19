import SwiftUI
import WebKit

/// DSH 页面类插件：在 WebView 里跑插件的 client.js
@MainActor
final class PluginPageSession: NSObject, ObservableObject {
    static let shared = PluginPageSession()

    @Published var ready = false
    @Published var currentName = ""
    @Published var lastResult = ""

    private var web: WKWebView?
    private var seq = 0

    func attach(_ w: WKWebView) { ready = false; lastResult = ""; web = w }

    fileprivate func onMessage(_ body: Any) {
        guard let d = body as? [String: Any],
              let type = d["type"] as? String else { return }
        if type == "ready" { ready = true }
        if type == "result" || type == "error", let t = d["text"] as? String { lastResult = t }
    }

    private func eval(_ js: String) async -> String {
        guard let web else { return "error: 无 webview" }
        return await withCheckedContinuation { c in
            web.evaluateJavaScript(js) { r, e in
                if let s = r as? String { c.resume(returning: s) }
                else { c.resume(returning: e?.localizedDescription ?? "") }
            }
        }
    }

    func fetchClient(_ name: String) async -> String? {
        let paths = ["lib/client.js", "client.js", "dist/client.js", "lib/index.js"]
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        for p in paths {
            guard let u = URL(string: "https://cdn.jsdelivr.net/npm/\(enc)/\(p)") else { continue }
            var req = URLRequest(url: u)
            req.timeoutInterval = 30
            if let (d, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let s = String(data: d, encoding: .utf8),
               s.contains("__ModuleLoader__") || s.contains("factory") {
                return s
            }
        }
        return nil
    }

    func load(name: String) async -> String {
        currentName = name
        guard let code = await fetchClient(name) else {
            lastResult = "找不到浏览器端代码（这个插件可能只有 Node 部分）"
            return lastResult
        }
        return await render(name: name, code: code)
    }

    func preview(_ plugin: DSHPluginStatus) async {
        let root = DSHBridge.shared.pluginsDir.resolvingSymlinksInPath().standardizedFileURL
        let folder = URL(fileURLWithPath: plugin.dir).resolvingSymlinksInPath().standardizedFileURL
        let url = folder.appendingPathComponent(plugin.clientEntry).resolvingSymlinksInPath().standardizedFileURL
        guard folder.path.hasPrefix(root.path + "/"), url.path.hasPrefix(folder.path + "/"),
              ["js", "mjs"].contains(url.pathExtension),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8_388_608,
              let code = try? String(contentsOf: url, encoding: .utf8) else {
            lastResult = "找不到本地客户端文件、路径无效或文件超过 8 MB"; return
        }
        _ = await render(name: plugin.packageName, code: code)
    }

    private func render(name: String, code: String) async -> String {
        currentName = name
        seq += 1

        guard let d = try? JSONSerialization.data(withJSONObject: [code]),
              let arr = String(data: d, encoding: .utf8) else {
            return "error: 编码失败"
        }
        let lit = String(arr.dropFirst().dropLast())

        let js = "window.DSH.load(\(jsLit(name)), \(lit))"
        let out = await eval(js)
        lastResult = out
        return out
    }

    private func jsLit(_ s: String) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data()
        let a = String(data: d, encoding: .utf8) ?? "[\"\"]"
        return String(a.dropFirst().dropLast())
    }
}

// MARK: - scheme

@MainActor
final class PluginPageScheme: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else {
            task.didFailWithError(NSError(domain: "pl", code: -1))
            return
        }
        var rel = url.path
        if rel.hasPrefix("/") { rel = String(rel.dropFirst()) }
        if rel.isEmpty { rel = "index.html" }

        guard let root = Bundle.main.url(forResource: "plugin-runtime", withExtension: nil) else {
            task.didFailWithError(NSError(domain: "pl", code: 404))
            return
        }
        let file = root.appendingPathComponent(rel)
        guard let data = try? Data(contentsOf: file) else {
            let r = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Type": "text/plain"])
            if let r {
                task.didReceive(r); task.didReceive(Data("404".utf8)); task.didFinish()
            }
            return
        }

        var mime = "text/plain; charset=utf-8"
        switch file.pathExtension.lowercased() {
        case "html": mime = "text/html; charset=utf-8"
        case "js": mime = "application/javascript; charset=utf-8"
        case "json": mime = "application/json; charset=utf-8"
        default: break
        }
        let headers = ["Content-Type": mime, "Content-Length": "\(data.count)",
                       "Cache-Control": "no-store", "Access-Control-Allow-Origin": "*"]
        if let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: headers) {
            task.didReceive(r); task.didReceive(data); task.didFinish()
        } else {
            task.didFailWithError(NSError(domain: "pl", code: 500))
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// MARK: - UI

struct PluginPageView: UIViewRepresentable {
    @ObservedObject private var s = PluginPageSession.shared

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(PluginPageScheme(), forURLScheme: "lumo-plugin-page")
        cfg.userContentController.add(PluginPageHandler { body in
            Task { @MainActor in PluginPageSession.shared.onMessage(body) }
        }, name: "dsh")

        let w = WKWebView(frame: .zero, configuration: cfg)
        w.isOpaque = false
        w.backgroundColor = .clear
        if let u = URL(string: "lumo-plugin-page://app/index.html") {
            w.load(URLRequest(url: u))
        }
        s.attach(w)
        return w
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private final class PluginPageHandler: NSObject, WKScriptMessageHandler {
    private let cb: (Any) -> Void
    init(_ cb: @escaping (Any) -> Void) { self.cb = cb }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        cb(m.body)
    }
}

/// 插件页面：输入 npm 包名 → 下载 client.js → 渲染
@MainActor
struct PluginPageScreen: View {
    @ObservedObject private var s = PluginPageSession.shared
    @State private var name = ""
    var installed: DSHPluginStatus? = nil

    var body: some View {
        VStack(spacing: 0) {
            if let installed {
                Button("预览本地页面 · " + installed.packageName) {
                    Task { await s.preview(installed) }
                }.disabled(!s.ready).padding(10)
            } else {
            HStack(spacing: 8) {
                TextField("npm 包名，如 dsh-plan-note", text: $name)
                    .font(.system(size: 13))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 8))

                Button("加载") {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty else { return }
                    Task { _ = await s.load(name: n) }
                }
                .font(.footnote.weight(.medium))
            }
            .padding(10)

            }
            if !s.lastResult.isEmpty {
                Text(String(s.lastResult.prefix(500))).font(.caption).textSelection(.enabled).padding(8)
            }
            Divider()
            PluginPageView()
        }
        .navigationTitle("插件页面")
        .navigationBarTitleDisplayMode(.inline)
    }
}
