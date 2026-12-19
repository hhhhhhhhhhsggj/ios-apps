import Foundation
import JavaScriptCore

/// 「脚本」共享文件夹：Documents/scripts/，支持 .py / .js / .sh / .html / .css
///
/// 运行时不假装成功：
/// - `.py`  → `PythonSession` 持续会话（实时输出 / 随时输入 / 可中断），argv 走 `sys.argv`
/// - `.js`  → `JavaScriptCore`，每次新建 JSContext，注入 argv / stdin / readline / console
/// - `.sh`  → 内置 bash (washm)，脚本写进内存文件系统后用 `set -- 参数; . 脚本 < stdin文件` 执行
/// - `.html` / `.css` → 不执行，交给 WebKit 真实渲染预览（见 `previewSource`）
@MainActor
final class ScriptStore: ObservableObject {
    static let shared = ScriptStore()
    @Published var scripts: [String] = []

    private static let knownExts: Set<String> = ["py", "js", "mjs", "sh", "bash", "html", "htm", "css"]

    var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("scripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    init() { seed(); reload() }

    func seed() {
        let samples: [(String, String)] = [
            ("hello.py",
             "import sys\n"
             + "print('你好，Lumo 脚本')\n"
             + "name = input('你的名字？') if sys.stdin is not None else '世界'\n"
             + "print('参数:', sys.argv[1:])\n"
             + "print(f'你好，{name}')\n"),
            ("args.js",
             "console.log('脚本名:', argv[0]);\n"
             + "console.log('参数个数:', args.length, '内容:', JSON.stringify(args));\n"
             + "if (typeof readline === 'function') {\n"
             + "  var line = readline();\n"
             + "  if (line !== null) console.log('读到第一行:', line);\n"
             + "} else {\n"
             + "  console.log('（旧上下文）没有 readline');\n"
             + "}\n"),
            ("hello.js", "console.log('你好，Lumo JS 脚本');\nconsole.log('argv =', JSON.stringify(argv));\n"),
            ("hello.sh",
             "echo \"你好，Lumo bash 脚本\"\n"
             + "echo \"参数: $*\"\n"
             + "echo \"第一个参数: ${1:-（无）}\"\n"
             + "if read -r line; then echo \"标准输入第一行: $line\"; else echo \"标准输入: （空）\"; fi\n"
             + "echo \"算术: $((1 + 2))\"\n"),
            ("hello.html",
             "<!doctype html>\n<html><head><meta charset='utf-8'><link rel='stylesheet' href='style.css'></head>\n<body><h1>你好，Lumo 网页脚本</h1><p>「预览」会打开这个页面（相对路径的 style.css 会被加载）</p></body></html>\n"),
            ("style.css",
             "body { font-family: -apple-system, sans-serif; padding: 32px; background: linear-gradient(#eef, #fff); color: #223; }\n"
             + "h1 { color: #5b4bff; }\n"
             + "button { background: #5b4bff; color: #fff; border: 0; border-radius: 8px; padding: 6px 14px; }\n"
             + ".card { border: 1px solid #ccd; border-radius: 12px; padding: 12px; }\n")
        ]
        for (name, body) in samples {
            let u = dir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: u.path) {
                try? body.write(to: u, atomically: true, encoding: .utf8)
            }
        }
    }

    func reload() {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        scripts = all.filter {
            Self.knownExts.contains(($0 as NSString).pathExtension.lowercased())
        }.sorted()
    }

    func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url(name).path)
    }

    func read(_ name: String) -> String {
        (try? String(contentsOf: url(name), encoding: .utf8)) ?? ""
    }

    func write(_ name: String, _ content: String) {
        try? content.write(to: url(name), atomically: true, encoding: .utf8)
        reload()
    }

    func runtime(for name: String) -> ScriptRuntimeKind { ScriptRuntimeKind(fileName: name) }

    // MARK: 预览（HTML / CSS 真实渲染）

    /// HTML 直接打开文件（相对路径资源可加载）；CSS 套到示例页上渲染；其它返回 nil
    func previewSource(for name: String) -> WebView.Source? {
        guard exists(name) else { return nil }
        switch runtime(for: name) {
        case .html:
            return .file(url(name))
        case .css:
            return .html(ScriptPreviewHTML.cssDemo(css: read(name), name: name))
        default:
            return nil
        }
    }

    // MARK: 运行

    /// 运行脚本：按扩展名选择运行时。
    /// - Parameters:
    ///   - args: 已经切好的 argv（不含脚本名）
    ///   - stdin: 预设标准输入（只作用于这一次运行）
    func run(_ name: String, args: [String] = [], stdin: String = "") async -> String {
        reload()
        guard scripts.contains(name) else { return "error: 找不到脚本 \(name)（scripts/ 里没有这个文件）" }
        guard exists(name) else { return "error: 脚本文件不存在：\(name)" }

        let kind = runtime(for: name)
        switch kind {
        case .python:
            // 直接调用时也用会话跑；和 UI 一样走排队输入隔离，避免串到别的脚本
            let key = "script:\(name)"
            ScriptInputBroker.shared.prepare(owner: key, stdin: stdin)
            let res = await PythonSession.shared.run(code: read(name),
                                                     name: name,
                                                     argv: [name] + args,
                                                     timeout: 0)
            ScriptInputBroker.shared.finish(owner: key)
            return res

        case .javascript:
            let code = read(name)
            return await runJS(code: code, name: name, args: args, stdin: stdin)

        case .shell:
            let code = read(name)
            return await runShell(code: code, name: name, args: args, stdin: stdin)

        case .html:
            // 不是脚本：在内置浏览器里真实打开本地页面，不再谎报「已运行」
            guard FileManager.default.fileExists(atPath: url(name).path) else {
                return "error: 找不到 \(name)"
            }
            BrowserBus.shared.openFile(url(name))
            return "\(name) 是网页而不是脚本：已在内置浏览器打开真实预览（未执行任何代码）"

        case .css:
            return "error: .css 不能运行；请用「预览」查看这份样式在示例页上的实际效果"

        case .markdown:
            return "error: .md 不能运行；请用「预览」渲染"

        case .unknown:
            let ext = (name as NSString).pathExtension
            return "error: 不支持的脚本类型 .\(ext)（支持 .py / .js / .sh，.html / .css 用预览）"
        }
    }

    /// JavaScriptCore：argv / stdin 注入在 `ScriptJSBridge.bootstrap` 里
    func runJS(code: String, name: String, args: [String], stdin: String) async -> String {
        await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            ScriptJSBridge.queue.async {
                let out = ScriptJSBridge.evaluate(code: code,
                                                  name: name,
                                                  args: args,
                                                  stdin: stdin)
                cont.resume(returning: out)
            }
        }
    }

    /// 内置 bash：把脚本写进内存文件系统再 source，
    /// 参数用单引号转义后经 `set --` 传成位置参数，stdin 写成文件重定向进脚本。
    /// 不使用字符串拼接执行用户输入，参数里的空格/引号/分号/反引号都只是字面量。
    func runShell(code: String, name: String, args: [String], stdin: String) async -> String {
        let kernel = BashKernel.shared
        if !kernel.ready {
            _ = await kernel.run(":")
            if !kernel.ready {
                return "error: 内置 bash 未就绪，无法运行 \(name)（可到「设置 → 控制台」看启动状态）"
            }
        }

        let token = "lumo_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))"
        let scriptPath = "/tmp/\(token).sh"
        kernel.putFile(path: scriptPath, text: code)

        var cmd = "set --"
        for a in args { cmd += " " + ScriptArgs.posixQuote(a) }

        if stdin.isEmpty {
            cmd += "; . \(scriptPath)"
        } else {
            let stdinPath = "/tmp/\(token).stdin"
            let body = stdin.hasSuffix("\n") ? stdin : stdin + "\n"
            kernel.putFile(path: stdinPath, text: body)
            cmd += "; . \(scriptPath) < \(stdinPath)"
        }

        let out = await kernel.run(cmd)
        // 清掉本次临时文件，避免内存文件系统越堆越多
        _ = await kernel.run("rm -f \(scriptPath) /tmp/\(token).stdin")
        if out.isEmpty { return "（无输出）" }
        if out.hasPrefix("error: ") { return out }
        return out
    }
}
