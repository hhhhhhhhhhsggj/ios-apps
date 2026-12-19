import Foundation
import JavaScriptCore

/// 「脚本」共享文件夹：Documents/scripts/，支持 .py / .js / .sh / .html
@MainActor
final class ScriptStore: ObservableObject {
    static let shared = ScriptStore()
    @Published var scripts: [String] = []

    var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("scripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    init() { seed(); reload() }

    func seed() {
        let samples: [(String, String)] = [
            ("hello.py", "print('你好，Lumo 脚本')\nimport sys\nprint('参数:', sys.argv)\n"),
            ("hello.js", "console.log('你好，Lumo JS 脚本');\n"),
            ("hello.sh", "echo \"你好，Lumo bash 脚本\"\necho \"当前时间: $(date)\"\n"),
            ("hello.html", "<!doctype html>\n<html><head><meta charset='utf-8'><link rel='stylesheet' href='style.css'></head>\n<body><h1>你好，Lumo 网页脚本</h1><p>运行即可打开预览</p></body></html>\n"),
            ("style.css", "body { font-family: -apple-system, sans-serif; padding: 32px; background: linear-gradient(#eef, #fff); color: #223; }\nh1 { color: #5b4bff; }\n")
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
        scripts = all.filter { ["py", "js", "sh", "html", "css"].contains(($0 as NSString).pathExtension.lowercased()) }.sorted()
    }

    func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

    func read(_ name: String) -> String {
        (try? String(contentsOf: url(name), encoding: .utf8)) ?? ""
    }

    func write(_ name: String, _ content: String) {
        try? content.write(to: url(name), atomically: true, encoding: .utf8)
        reload()
    }

    /// 运行脚本：按扩展名选择运行时
    func run(_ name: String, args: [String] = [], stdin: String = "") async -> String {
        reload()
        guard scripts.contains(name) else { return "error: 找不到脚本 \(name)" }
        let content = read(name)
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "py":
            return await PythonRunner.shared.run(content, argv: [name] + args, stdin: stdin)
        case "sh":
            return await BashKernel.shared.run(content)
        case "js":
            return runJS(content, name: name)
        case "html":
            BrowserBus.shared.open(url(name).path, title: name)
            return "已打开网页脚本 \(name)"
        default:
            return "error: 不支持的脚本类型 .\(ext)"
        }
    }

    private func runJS(_ code: String, name: String) -> String {
        guard let ctx = JSContext() else { return "error: JS 上下文创建失败" }
        var lines: [String] = []
        let log: @convention(block) (String) -> Void = { lines.append($0) }
        ctx.setObject(unsafeBitCast(log, to: AnyObject.self), forKeyedSubscript: "print" as NSString)
        ctx.evaluateScript("var console = { log: function(){ var a=[]; for (var i=0;i<arguments.length;i++) a.push(String(arguments[i])); print(a.join(' ')); } };")
        let r = ctx.evaluateScript(code)
        if let ex = ctx.exception {
            return lines.joined(separator: "\n") + "\nerror: " + (ex.toString() ?? "")
        }
        if let r = r, !r.isUndefined, !r.isNull {
            let s = r.toString() ?? ""
            if !s.isEmpty { lines.append(s) }
        }
        return lines.isEmpty ? "（无输出）" : lines.joined(separator: "\n")
    }
}
