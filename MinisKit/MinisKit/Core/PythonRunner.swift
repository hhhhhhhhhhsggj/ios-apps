import Foundation
import WebKit
import UIKit

/// Python 运行时：CPython 编译成 wasm（Pyodide），跑在 WKWebView 里。
/// 首次使用按需下载，不占安装包体积。支持纯 Python + 标准库，
/// 需要第三方包时用 micropip.install()。
@MainActor
final class PythonRunner: NSObject, ObservableObject {
    fileprivate let promptDelegate = JSPromptDelegate()
    static let shared = PythonRunner()

    enum State: Equatable {
        case idle, loading, ready, failed(String)

        var text: String {
            switch self {
            case .idle:    return "未启动"
            case .loading: return "正在加载 CPython…"
            case .ready:   return "就绪"
            case .failed(let s): return "失败: \(s)"
            }
        }
    }

    @Published var state: State = .idle

    private var web: WKWebView?
    private var seq = 0
    private var peekKeys: [Int:String] = [:]
    private var waits: [Int: CheckedContinuation<String, Never>] = [:]
    private var bootWaiters: [CheckedContinuation<Bool, Never>] = []

    private let cdn = "https://cdn.jsdelivr.net/pyodide/v0.26.4/full"

    // MARK: 启动

    func ensure() async -> Bool {
        if case .ready = state { return true }
        if case .loading = state {
            return await withCheckedContinuation { c in bootWaiters.append(c) }
        }

        state = .loading
        // 超时保护：90 秒还没就绪就明确失败，避免界面卡死
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            Task { @MainActor in
                guard let self = self else { return }
                if case .loading = self.state {
                    self.state = .failed("加载超时（90s），可能无法访问 CDN")
                    self.flushBoot(false)
                }
            }
        }

        let cfg = WKWebViewConfiguration()
        // 注册自定义协议，让 fetch 能读到 bundle 里的 wasm
        if let dir = Bundle.main.url(forResource: "pyodide", withExtension: nil) {
            let h = BundleSchemeHandler(rootDir: dir, scheme: "lumo-bundle")
            cfg.setURLSchemeHandler(h, forURLScheme: "lumo-bundle")
        }
        cfg.allowsInlineMediaPlayback = true
        let handler = WeakHandler(self)
        cfg.userContentController.add(handler, name: "py")

        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1),
                          configuration: cfg)
        w.isHidden = true
        w.uiDelegate = promptDelegate
        web = w
        attachToWindow(w)

        // 用自定义 scheme 加载内置 Pyodide：file:// 无法 fetch wasm，会报 CORS
        if let dir = Bundle.main.url(forResource: "pyodide", withExtension: nil) {
            let idx = dir.appendingPathComponent("index.html")
            if FileManager.default.fileExists(atPath: idx.path) {
                if let u = URL(string: "lumo-bundle://app/index.html") {
                    w.load(URLRequest(url: u))
                    return await withCheckedContinuation { c in bootWaiters.append(c) }
                }
            }
        }

        // 回退：从 CDN 加载
        w.loadHTMLString(html, baseURL: nil)

        return await withCheckedContinuation { c in bootWaiters.append(c) }
    }

    private func attachToWindow(_ w: WKWebView) {
        let scenes = UIApplication.shared.connectedScenes.compactMap {
            $0 as? UIWindowScene
        }
        guard let win = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow })
                ?? scenes.first?.windows.first,
              let vc = win.rootViewController else { return }
        w.alpha = 0.01
        w.frame = CGRect(x: -2, y: -2, width: 1, height: 1)
        vc.view.addSubview(w)
    }

    // MARK: 执行

    func run(_ code: String,
             timeout: Double = 300,
             argv: [String] = [],
             stdin: String = "") async -> String {
        guard await ensure(), let w = web else {
            return "error: Python 运行时不可用（\(state.text)）"
        }
        await syncWorkFiles()
        seq += 1
        let id = seq
        let payload = jsonString(code)
        let argvJSON = jsonString(
            (try? JSONSerialization.data(withJSONObject: argv))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[]")
        let stdinJSON = jsonString(stdin)

        return await withCheckedContinuation { c in
            waits[id] = c
            peekKeys[id] = LiveTraceScope.key
            // runCode 是 async，返回 Promise；WKWebView 无法序列化会报
            // "type not supported"。结果实际走 postMessage 回传，
            // 所以这里不读返回值，也不把错误当失败。
            let js = "void runCode(\(id), \(payload), \(argvJSON), \(stdinJSON))"
            w.evaluateJavaScript(js, completionHandler: nil)
            // 超时保护
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self = self, !Task.isCancelled else { return }
                if let cont = self.waits.removeValue(forKey: id) {
                    // 超时说明页面里的 JS 线程很可能卡在死循环里：这条 result 回不来，
                    // 后面所有调用也会被一起堵死。直接换掉 WebView，下次 ensure() 重新加载。
                    self.recycle("执行超时 \(Int(timeout))s")
                    cont.resume(returning: "error: 执行超时 \(Int(timeout))s")
                }
            }
        }
    }

    /// 给独立会话（PythonSession）让内存：AI 这边的运行器空闲时先把它释放掉，
    /// 免得两个 Pyodide 实例同时驻留。下次 run/ensure 会按需重新加载，接口不变。
    func releaseIfIdle() {
        guard waits.isEmpty else { return }
        guard case .ready = state else { return }
        recycle("为会话让出内存")
    }

    /// 丢弃当前 WebView，WebKit 自行回收 WebContent 进程，把还在排队的调用一起放掉，
    /// 下次 ensure() 会重新加载。用在超时之后：Python 在页面里同步执行，
    /// 不换掉 WebView 的话后续调用会被一个死循环永远堵住。
    private func recycle(_ reason: String) {
        let pending = waits
        waits.removeAll()
        peekKeys.removeAll()
        pending.values.forEach { $0.resume(returning: "error: 运行器已重置（\(reason)）") }
        flushBoot(false)
        if let w = web {
            w.stopLoading()
            w.uiDelegate = nil
            w.configuration.userContentController.removeScriptMessageHandler(forName: "py")
            w.removeFromSuperview()
        }
        web = nil
        state = .idle
    }

    /// 把 work/ 里的文本文件同步到 Pyodide 的 /work
    private func syncWorkFiles() async {
        guard let w = web else { return }
        let fm = FileManager.default
        let dir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("work")
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        var arr: [[String: Any]] = []
        for n in names {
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
        _ = try? await w.evaluateJavaScript("syncFiles(\(js))")
    }

    // MARK: 消息回调

    fileprivate func onMessage(_ body: Any) {
        guard let d = body as? [String: Any],
              let type = d["type"] as? String else { return }

        switch type {
        case "ready":
            state = .ready
            flushBoot(true)

        case "error":
            let msg = d["text"] as? String ?? "unknown"
            state = .failed(msg)
            flushBoot(false)

        case "trace":
            if let id = d["id"] as? Int, let key = peekKeys[id], let text = d["text"] as? String {
                TerminalFeed.shared.receive(key, text)
            }
        case "result":
            let id = d["id"] as? Int ?? -1
            peekKeys[id] = nil
            let text = d["text"] as? String ?? ""
            if let cont = waits.removeValue(forKey: id) {
                cont.resume(returning: text)
            }

        case "log":
            break

        default:
            break
        }
    }

    private func flushBoot(_ ok: Bool) {
        let list = bootWaiters
        bootWaiters.removeAll()
        list.forEach { $0.resume(returning: ok) }
    }

    private func jsonString(_ s: String) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data()
        let a = String(data: d, encoding: .utf8) ?? "[\"\"]"
        return String(a.dropFirst().dropLast())
    }

    // MARK: 引导页

    private var html: String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        </head><body><script>
        let py = null;
        let buf = [];
        let cdnBase = null;

        function post(o){ window.webkit.messageHandlers.py.postMessage(o); }

        function loadScript(src){
          return new Promise(function(res, rej){
            var el = document.createElement('script');
            el.src = src;
            el.onload = function(){ res(); };
            el.onerror = function(){ rej(new Error('load fail')); };
            document.head.appendChild(el);
          });
        }

        const SOURCES = [
          "https://fastly.jsdelivr.net/pyodide/v0.26.4/full/",
          "https://gcore.jsdelivr.net/pyodide/v0.26.4/full/",
          "https://cdn.jsdelivr.net/pyodide/v0.26.4/full/",
          "https://unpkg.com/pyodide@0.26.4/",
          "https://cdn.statically.io/gh/pyodide/pyodide/v0.26.4/full/"
        ];

        (async function boot(){
          for (var i = 0; i < SOURCES.length; i++) {
            const base = SOURCES[i];
            try {
              await loadScript(base + "pyodide.js");
              py = await loadPyodide({ indexURL: base });
              cdnBase = base;
              py.setStdout({ batched: function(s){ buf.push(s); } });
              py.setStderr({ batched: function(s){ buf.push(s); } });
              post({type:"ready"});
              return;
            } catch (e) {
              // 换下一个源
            }
          }
          post({type:"error", text:"所有 CDN 都无法下载 Python 运行时。请开代理后重试。"});
        })();

        async function runCode(id, code, argvJson, stdinText){
          buf = [];
          let ret = "";
          if (!py) {
            post({type:"result", id:id, text:"error: Python 运行时未就绪"});
            return;
          }
          try {
            var argv = [];
            try { argv = JSON.parse(argvJson || "[]"); } catch (e) { argv = []; }
            // 注入 sys.argv 和 sys.stdin，让 input() / argparse 能用
            py.globals.set("__lumo_argv", argv);
            py.globals.set("__lumo_stdin", stdinText || "");
            await py.runPythonAsync(
              "import sys, io\n" +
              "sys.argv = ['main.py'] + [str(x) for x in __lumo_argv]\n" +
              "sys.stdin = io.StringIO(__lumo_stdin)\n");
            try {
              if (!py._lumoPromptHooked) {
                py._lumoPromptHooked = true;
                py.registerJsModule("lumo_ui", { prompt: function(p){ return window.prompt(String(p || "")); } });
                await py.runPythonAsync("import builtins, lumo_ui\ndef _lumo_input(prompt=''):\n    r = lumo_ui.prompt(str(prompt))\n    if r is None: raise EOFError('用户取消了输入')\n    return r\nbuiltins.input = _lumo_input\n");
              }
            } catch (e) {}

            const r = await py.runPythonAsync(code);
            if (r !== undefined && r !== null) ret = String(r);
          } catch (e) {
            buf.push("Traceback:\n" + String(e));
          }
          const out = buf.join("\n");
          post({type:"result", id:id, text:(out ? out + "\n" : "") + ret});
        }
        </script></body></html>
        """
    }
}

/// 避免 WKUserContentController 强引用造成循环
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: PythonRunner?
    init(_ t: PythonRunner) { target = t }
    func userContentController(_ c: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        Task { @MainActor in target?.onMessage(message.body) }
    }
}


/// 处理 Pyodide 里的 window.prompt()：给 Python 的 input() 提供实时交互输入
@MainActor
final class JSPromptDelegate: NSObject, WKUIDelegate {
    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow })?.rootViewController else {
            completionHandler(nil); return
        }
        var top = root
        while let p = top.presentedViewController { top = p }
        let alert = UIAlertController(title: "Python input()", message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = defaultText ?? ""; $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text ?? "")
        })
        top.present(alert, animated: true)
    }
}
