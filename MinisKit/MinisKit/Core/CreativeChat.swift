import SwiftUI
import WebKit
import Combine

/// 创造模式：对话界面由 Documents/creative 里的 HTML/CSS/JS 完全决定
@MainActor
final class CreativeSession: NSObject, ObservableObject {
    static let shared = CreativeSession()

    @Published var ready = false
    @Published var version = 0

    private var web: WKWebView?
    private var bag = Set<AnyCancellable>()
    private var lastSig = ""

    var dir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("creative", isDirectory: true)
    }

    private var didAutoBackup = false

    /// 每次打开 App 时自动备份一份 index.html 到 backup/
    func autoBackup() {
        guard !didAutoBackup else { return }
        didAutoBackup = true
        let fm = FileManager.default
        let src = dir.appendingPathComponent("index.html")
        guard fm.fileExists(atPath: src.path) else { return }
        let bdir = dir.appendingPathComponent("backup", isDirectory: true)
        try? fm.createDirectory(at: bdir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let dst = bdir.appendingPathComponent("index-\(f.string(from: Date())).html")
        try? fm.copyItem(at: src, to: dst)
    }

    private let tplVersion = "2"

    /// 启动时检查内置模板版本；不一致就把旧页面备份到 backup/ 再用新模板替换
    func installTemplateIfNeeded() {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("index.html")
        let verFile = dir.appendingPathComponent(".version")
        let cur = (try? String(contentsOf: verFile, encoding: .utf8)) ?? ""
        let bdir = Bundle.main.url(forResource: "creative", withExtension: nil)

        if cur == tplVersion && fm.fileExists(atPath: target.path) { return }

        // 旧版备份到 backup/
        if fm.fileExists(atPath: target.path) {
            let backup = dir.appendingPathComponent("backup", isDirectory: true)
            try? fm.createDirectory(at: backup, withIntermediateDirectories: true)
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let dst = backup.appendingPathComponent("index-\(f.string(from: Date())).html")
            try? fm.copyItem(at: target, to: dst)
        }

        if let src = bdir?.appendingPathComponent("cyber.html"),
           fm.fileExists(atPath: src.path) {
            try? fm.removeItem(at: target)
            try? fm.copyItem(at: src, to: target)
        } else if let src = bdir?.appendingPathComponent("index.html"),
                  !fm.fileExists(atPath: target.path) {
            try? fm.copyItem(at: src, to: target)
        }
        try? tplVersion.write(to: verFile, atomically: true, encoding: .utf8)
    }

    func attach(_ w: WKWebView) {
        web = w
        observeStore()
    }

    private func observeStore() {
        guard bag.isEmpty else { return }
        let st = AppState.shared
        st.$messages
            .throttle(for: .milliseconds(120), scheduler: RunLoop.main, latest: true)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.push() }
            .store(in: &bag)
        st.$busy
            .removeDuplicates()
            .sink { [weak self] b in
                self?.web?.evaluateJavaScript("window.setBusy(\(b))", completionHandler: nil)
            }
            .store(in: &bag)
    }

    func push() {
        guard let web else { return }
        let st = AppState.shared
        var arr: [[String: Any]] = []
        for m in st.messages {
            let role: String
            switch m.role {
            case .user: role = "user"
            case .assistant: role = "ai"
            case .tool: role = "tool"
            case .system: role = "system"
            }
            arr.append(["role": role, "text": m.text])
        }
        guard let d = try? JSONSerialization.data(withJSONObject: arr),
              let json = String(data: d, encoding: .utf8) else { return }
        let lit = json.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "")
        web.evaluateJavaScript("window.renderMessages('\(lit)')", completionHandler: nil)
    }

    func reload() { web?.reload() }

    fileprivate func onMessage(_ body: Any) {
        guard let d = body as? [String: Any],
              let type = d["type"] as? String else { return }

        if type == "ready" {
            ready = true
            push()
            return
        }
        if type == "send", let text = d["text"] as? String, !text.isEmpty {
            let st = AppState.shared
            if st.current != nil {
                ChatEngine.shared.draft = text
                ChatEngine.shared.send(st)
            }
        }
    }

    /// 检查 Documents/creative 是否被改过
    func checkFiles() {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        var parts: [String] = []
        for n in names {
            let u = dir.appendingPathComponent(n)
            let m = (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
            parts.append("\(n):\(m?.timeIntervalSince1970 ?? 0)")
        }
        let sig = parts.joined(separator: "|")
        if sig != lastSig {
            lastSig = sig
            version += 1
        }
    }
}

// MARK: - 自定义 scheme

@MainActor
final class CreativeScheme: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else {
            task.didFailWithError(NSError(domain: "creative", code: -1))
            return
        }
        var rel = url.path
        if rel.hasPrefix("/") { rel = String(rel.dropFirst()) }
        if rel.isEmpty { rel = "index.html" }

        let file = CreativeSession.shared.dir.appendingPathComponent(rel)
        guard let data = try? Data(contentsOf: file) else {
            let resp = HTTPURLResponse(url: url, statusCode: 404,
                                       httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/plain"])
            if let r = resp {
                task.didReceive(r)
                task.didReceive(Data("404".utf8))
                task.didFinish()
            } else {
                task.didFailWithError(NSError(domain: "creative", code: 404))
            }
            return
        }

        var mime = "text/plain; charset=utf-8"
        switch file.pathExtension.lowercased() {
        case "html": mime = "text/html; charset=utf-8"
        case "css":  mime = "text/css; charset=utf-8"
        case "js":   mime = "application/javascript; charset=utf-8"
        case "json": mime = "application/json; charset=utf-8"
        default: break
        }

        let headers = [
            "Content-Type": mime,
            "Content-Length": "\(data.count)",
            "Cache-Control": "no-store",
            "Access-Control-Allow-Origin": "*"
        ]
        if let r = HTTPURLResponse(url: url, statusCode: 200,
                                   httpVersion: "HTTP/1.1", headerFields: headers) {
            task.didReceive(r)
            task.didReceive(data)
            task.didFinish()
        } else {
            task.didFailWithError(NSError(domain: "creative", code: 500))
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// MARK: - SwiftUI 包装

struct CreativeChatView: UIViewRepresentable {
    @ObservedObject private var session = CreativeSession.shared

    func makeUIView(context: Context) -> WKWebView {
        session.installTemplateIfNeeded()

        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(CreativeScheme(), forURLScheme: "lumo-creative")

        let handler = CreativeHandler { body in
            Task { @MainActor in CreativeSession.shared.onMessage(body) }
        }
        cfg.userContentController.add(handler, name: "creative")

        let w = WKWebView(frame: .zero, configuration: cfg)
        w.isOpaque = false
        w.backgroundColor = .clear

        if let u = URL(string: "lumo-creative://app/index.html") {
            w.load(URLRequest(url: u))
        }
        session.attach(w)
        return w
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastVersion != session.version {
            context.coordinator.lastVersion = session.version
            uiView.reload()
        }
    }

    func makeCoordinator() -> Coord { Coord() }

    final class Coord {
        var lastVersion = 0
    }
}

private final class CreativeHandler: NSObject, WKScriptMessageHandler {
    private let cb: (Any) -> Void
    init(_ cb: @escaping (Any) -> Void) { self.cb = cb }
    func userContentController(_ c: WKUserContentController,
                               didReceive m: WKScriptMessage) {
        cb(m.body)
    }
}
