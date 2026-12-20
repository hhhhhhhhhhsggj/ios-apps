import Foundation
import WebKit
import SwiftUI

// MARK: - 自定义 scheme（让 module 导入与 fetch 都能工作）

@MainActor
final class DSHScheme: NSObject, WKURLSchemeHandler {
    private let root: URL?

    init(root: URL?) { self.root = root; super.init() }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let root else {
            task.didFailWithError(NSError(domain: "dsh", code: -1))
            return
        }
        var rel = url.path
        if rel.hasPrefix("/") { rel = String(rel.dropFirst()) }
        if rel.isEmpty { rel = "index.html" }

        let file = root.appendingPathComponent(rel)
        guard let data = try? Data(contentsOf: file) else {
            let resp = HTTPURLResponse(url: url, statusCode: 404,
                                       httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/plain"])
            if let r = resp {
                task.didReceive(r)
                task.didReceive(Data("404".utf8))
                task.didFinish()
            } else {
                task.didFailWithError(NSError(domain: "dsh", code: 404))
            }
            return
        }

        let headers = [
            "Content-Type": mime(for: file.pathExtension),
            "Content-Length": "\(data.count)",
            "Access-Control-Allow-Origin": "*"
        ]
        if let r = HTTPURLResponse(url: url, statusCode: 200,
                                   httpVersion: "HTTP/1.1", headerFields: headers) {
            task.didReceive(r)
            task.didReceive(data)
            task.didFinish()
        } else {
            task.didFailWithError(NSError(domain: "dsh", code: 500))
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func mime(for ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js":   return "application/javascript; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "css":  return "text/css; charset=utf-8"
        default:     return "application/octet-stream"
        }
    }
}

// MARK: - 运行时

@MainActor
final class Runtime: NSObject, ObservableObject {
    static let shared = Runtime()

    @Published var ready = false
    @Published var lines: [String] = []
    @Published var busy = false

    private var web: WKWebView?

    func attach(_ w: WKWebView) {
        self.web = w
    }

    func note(_ s: String) {
        lines.append(s)
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
    }

    fileprivate func handle(_ body: Any) {
        guard let d = body as? [String: Any],
              let type = d["type"] as? String else { return }
        if type == "ready" {
            ready = true
            note("运行时已就绪")
        } else if type == "error" {
            note("运行时错误：" + ((d["text"] as? String) ?? ""))
        }
    }

    /// 把插件源码交给运行时执行，返回 JSON 字符串
    func load(id: String, code: String) async -> String {
        guard let web else { return #"{"ok":false,"error":"引擎未启动"}"# }
        let js = "window.DSH.load(\(json(id)), \(json(code)))"
        return await withCheckedContinuation { c in
            web.evaluateJavaScript(js) { r, e in
                if let s = r as? String {
                    c.resume(returning: s)
                } else {
                    c.resume(returning: #"{"ok":false,"error":"\#(e?.localizedDescription ?? "调用失败")"}"#)
                }
            }
        }
    }

    func clear() {
        web?.evaluateJavaScript("window.DSH.clear()", completionHandler: nil)
        lines.removeAll()
    }

    private func json(_ s: String) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data()
        let a = String(data: d, encoding: .utf8) ?? "[\"\"]"
        return String(a.dropFirst().dropLast())
    }
}

// MARK: - WebView 包装

struct RuntimeWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.setURLSchemeHandler(
            DSHScheme(root: Bundle.main.url(forResource: "runtime", withExtension: nil)),
            forURLScheme: "dsh")

        let handler = Bridge { body in
            Task { @MainActor in Runtime.shared.handle(body) }
        }
        cfg.userContentController.add(handler, name: "dsh")

        let w = WKWebView(frame: .zero, configuration: cfg)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.scrollView.keyboardDismissMode = .interactive

        if let u = URL(string: "dsh://app/index.html") {
            w.load(URLRequest(url: u))
        }
        Runtime.shared.attach(w)
        return w
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private final class Bridge: NSObject, WKScriptMessageHandler {
    private let cb: (Any) -> Void
    init(_ cb: @escaping (Any) -> Void) { self.cb = cb }
    func userContentController(_ c: WKUserContentController,
                               didReceive m: WKScriptMessage) {
        cb(m.body)
    }
}
