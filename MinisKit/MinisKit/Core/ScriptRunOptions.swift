import Foundation
import JavaScriptCore

// MARK: - 参数解析
//
// 「运行设置」里的参数是一行文本，但用户要能传带空格、引号的参数，
// 所以这里做 POSIX 风格的切词，而不是 `split(separator: " ")`。
//
// 规则：
// - 空白分隔参数；单引号 `'...'` 内全部按字面量（不能嵌套单引号）；
// - 双引号 `"..."` 内支持转义，`\"` `\\` `\n` `\t` 生效；
// - 引号外反斜杠转义下一个字符（`\ ` 得到空格），`\n` `\t` 同样生效；
// - 相邻的引号/普通字符拼接成同一个参数（`ab"c d"e` → `abc de`）；
// - 引号没闭合直接报错，不猜。

enum ScriptArgError: LocalizedError, Equatable {
    case unterminatedSingle
    case unterminatedDouble

    var errorDescription: String? {
        switch self {
        case .unterminatedSingle: return "参数里有未闭合的单引号 '"
        case .unterminatedDouble: return "参数里有未闭合的双引号 \""
        }
    }
}

enum ScriptArgs {
    /// 把一行参数文本切成 argv 数组
    static func tokenize(_ raw: String) throws -> [String] {
        var out: [String] = []
        var cur = ""
        var hasToken = false
        var quote: Character? = nil
        let chars = Array(raw)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            i += 1
            if let q = quote {
                if ch == q {
                    quote = nil
                    continue
                }
                if ch == "\\" {
                    if i < chars.count {
                        cur.append(unescape(chars[i]))
                        i += 1
                    } else {
                        cur.append("\\")
                    }
                    continue
                }
                cur.append(ch)
                continue
            }
            if ch == "'" || ch == "\"" {
                quote = ch
                hasToken = true
                continue
            }
            if ch == "\\" {
                if i < chars.count {
                    cur.append(unescape(chars[i]))
                    i += 1
                } else {
                    cur.append("\\")
                }
                hasToken = true
                continue
            }
            if ch.isWhitespace {
                if hasToken {
                    out.append(cur)
                    cur = ""
                    hasToken = false
                }
                continue
            }
            cur.append(ch)
            hasToken = true
        }

        if let q = quote {
            throw q == "'" ? ScriptArgError.unterminatedSingle : ScriptArgError.unterminatedDouble
        }
        if hasToken { out.append(cur) }
        return out
    }

    private static func unescape(_ c: Character) -> Character {
        switch c {
        case "n": return "\n"
        case "t": return "\t"
        case "r": return "\r"
        case "0": return "\0"
        default: return c
        }
    }

    /// 单引号包裹的 shell 字面量（内含单引号时用 '\'' 接起来），保证不会注入命令
    static func posixQuote(_ s: String) -> String {
        if s.isEmpty { return "''" }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

// MARK: - 运行时的能力矩阵

/// 脚本类型 → 实际接入的运行时 + 明确的支持情况（UI 照这个显示，不装样子）
enum ScriptRuntimeKind: String {
    case python
    case javascript
    case shell
    case html
    case css
    case markdown
    case unknown

    init(fileName: String) {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "py": self = .python
        case "js", "mjs": self = .javascript
        case "sh", "bash": self = .shell
        case "html", "htm": self = .html
        case "css": self = .css
        case "md", "markdown": self = .markdown
        default: self = .unknown
        }
    }

    var label: String {
        switch self {
        case .python: return "Python"
        case .javascript: return "JavaScript"
        case .shell: return "Shell"
        case .html: return "HTML"
        case .css: return "CSS"
        case .markdown: return "Markdown"
        case .unknown: return "未知类型"
        }
    }

    var runtimeName: String {
        switch self {
        case .python: return "CPython 3 (Pyodide) · 持续会话"
        case .javascript: return "JavaScriptCore · 每次新建 JSContext"
        case .shell: return "内置 bash (washm)"
        case .html, .css, .markdown: return "WebKit 预览"
        case .unknown: return "—"
        }
    }

    /// 能否「运行」
    var isRunnable: Bool {
        switch self {
        case .python, .javascript, .shell: return true
        default: return false
        }
    }

    /// 能否真实预览（HTML 走 WebView 打开文件，CSS 渲染示例页套用这份样式）
    var isPreviewable: Bool {
        switch self {
        case .html, .css, .markdown: return true
        default: return false
        }
    }

    var supportsArgs: Bool { isRunnable }
    var supportsStdin: Bool { isRunnable }
    /// 只有 PythonSession 能真正打断
    var supportsInterrupt: Bool { self == .python }
    /// 只有 Python 是流式输出
    var supportsLiveOutput: Bool { self == .python }

    var argsDetail: String {
        switch self {
        case .python: return "已接入：sys.argv = [脚本名] + 参数"
        case .javascript: return "已接入：全局 argv / args（argv[0] 是脚本名）"
        case .shell: return "已接入：$1…$n、$@（安全单引号转义后传入）"
        default: return "不适用：这类文件不是脚本"
        }
    }

    var stdinDetail: String {
        switch self {
        case .python: return "已接入：按行排进 input() / sys.stdin 队列，仅本次运行有效"
        case .javascript: return "已接入：全局 stdin 字符串 + readline() / read()"
        case .shell: return "已接入：重定向为脚本的标准输入（read / cat 可读）"
        default: return "不适用：这类文件不是脚本"
        }
    }

    var limits: [String] {
        switch self {
        case .python:
            return [
                "可实时看输出、可随时点停止（丢弃解释器）",
                "排队输入只喂给当前脚本，脚本结束后剩余输入会被丢弃"
            ]
        case .javascript:
            return [
                "不支持中断：JSContext 同步执行，死循环只能退出页面/重装",
                "不支持流式输出：运行结束后一次性返回全部输出",
                "每次运行都是新上下文，不保留上次的全局变量"
            ]
        case .shell:
            return [
                "不支持中断：washm 没有对外暴露 kill 接口",
                "不支持流式输出与交互输入：stdin 只能来自运行设置里的整段文本",
                "每次命令重新实例化 wasm，内存文件系统不保留脚本里的 cd 结果"
            ]
        case .html:
            return ["不是脚本，不能「运行」；用「预览」打开真实页面（相对路径资源可用）"]
        case .css:
            return ["不是脚本；用「预览」看真实渲染效果（套用在示例页面上）"]
        case .markdown:
            return ["不是脚本；用「预览」渲染 Markdown"]
        case .unknown:
            return ["不支持的类型，既不运行也不预览"]
        }
    }
}

// MARK: - 按文件保存的运行设置

struct ScriptRunOptions: Codable, Equatable {
    var argsText: String = ""
    var stdin: String = ""
    var isDefault: Bool { argsText.isEmpty && stdin.isEmpty }
}

/// 每个文件（脚本名 / 工作区相对路径）各自存参数与 stdin，切换文件不会串。
@MainActor
final class ScriptRunOptionsStore: ObservableObject {
    static let shared = ScriptRunOptionsStore()
    private let key = "lumo.scriptRunOptions.v1"
    private let d = UserDefaults.standard

    @Published private(set) var map: [String: ScriptRunOptions] = [:]

    init() {
        if let data = d.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: ScriptRunOptions].self, from: data) {
            map = decoded
        }
    }

    func options(for fileKey: String) -> ScriptRunOptions {
        map[fileKey] ?? ScriptRunOptions()
    }

    func setArgsText(_ text: String, for fileKey: String) {
        var o = options(for: fileKey)
        guard o.argsText != text else { return }
        o.argsText = text
        store(o, for: fileKey)
    }

    func setStdin(_ text: String, for fileKey: String) {
        var o = options(for: fileKey)
        guard o.stdin != text else { return }
        o.stdin = text
        store(o, for: fileKey)
    }

    func reset(for fileKey: String) {
        map.removeValue(forKey: fileKey)
        persist()
    }

    private func store(_ o: ScriptRunOptions, for fileKey: String) {
        if o.isDefault { map.removeValue(forKey: fileKey) } else { map[fileKey] = o }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(map) { d.set(data, forKey: key) }
    }
}

// MARK: - 排队输入隔离
//
// PythonSession 的预排队输入是全局的；脚本 A 排进去、没被读完，
// 或者 A 提前报错没跑起来，剩下的行就会被 B 的 input() 吃掉。
// 这里给队列记一个「归属」，换脚本 / 运行结束时把残留清掉。

@MainActor
final class ScriptInputBroker {
    static let shared = ScriptInputBroker()
    private var owner: String?

    /// 运行前调用：清掉别的脚本残留的队列，再把这次脚本的预排队输入排进去。
    /// 返回被丢弃的行数（调用方可用来提示）。
    @discardableResult
    func prepare(owner fileKey: String, stdin: String) -> Int {
        let session = PythonSession.shared
        // 有脚本在跑：不碰它的队列（run() 会直接返回「已有脚本在运行」）
        guard !session.isActive else { return 0 }
        var dropped = 0
        if !session.queued.isEmpty {
            // 上一个脚本结束后残留（正常结束时 finish 会清，这里兜底）
            dropped = session.queued.count
            session.clearQueue()
        }
        owner = fileKey
        if !stdin.isEmpty { session.enqueuePrefill(stdin) }
        return dropped
    }

    /// 运行结束后调用（成功、失败、被中断都算）：丢掉没被读掉的输入，绝不带给下一个脚本。
    @discardableResult
    func finish(owner fileKey: String) -> Int {
        let session = PythonSession.shared
        defer { if owner == fileKey { owner = nil } }
        guard owner == fileKey else { return 0 }
        guard !session.isActive else { return 0 }
        let leftover = session.queued.count
        if leftover > 0 { session.clearQueue() }
        return leftover
    }
}

// MARK: - JS 桥
//
// 用 JavaScriptCore 真跑用户代码：注入 argv / args / stdin / readline / read /
// print / console / process.argv，输出走回调收集，异常连行列一起报。

enum ScriptJSBridge {
    /// JS 互不并发：串行队列，一次跑一个，避免多个 JSContext 同时抢主线程
    static let queue = DispatchQueue(label: "com.lumo.script.js", qos: .userInitiated)

    static let outputLimit = 200_000

    /// 注入到用户代码之前的引导脚本（Tests/Node/script-bridge.test.mjs 直接测这段文本）
    static let bootstrap = """
    (function (g) {
      'use strict';
      var rawArgs = g.__lumoArgs;
      var args = [];
      if (rawArgs) { for (var i = 0; i < rawArgs.length; i++) args.push(String(rawArgs[i])); }
      var name = g.__lumoName == null ? 'main.js' : String(g.__lumoName);
      var stdin = g.__lumoStdin == null ? '' : String(g.__lumoStdin);
      var argv = [name].concat(args);
      var lines = stdin.length
        ? stdin.replace(/\\r\\n/g, '\\n').replace(/\\r/g, '\\n').split('\\n')
        : [];
      if (lines.length && lines[lines.length - 1] === '') lines.pop();
      var cursor = 0;
      function fmt(v) {
        if (typeof v === 'string') return v;
        if (v === undefined) return 'undefined';
        if (v === null) return 'null';
        if (typeof v === 'object') {
          try { return JSON.stringify(v); } catch (e) { return String(v); }
        }
        return String(v);
      }
      g.__lumoFormat = fmt;
      g.argv = argv;
      g.args = args;
      g.stdin = stdin;
      g.readline = function () { return cursor < lines.length ? lines[cursor++] : null; };
      g.readLine = g.readline;
      g.read = function () {
        if (cursor >= lines.length) return '';
        var rest = lines.slice(cursor).join('\\n');
        cursor = lines.length;
        return rest;
      };
      g.readAll = g.read;
      g.print = function () {
        var parts = [];
        for (var i = 0; i < arguments.length; i++) parts.push(fmt(arguments[i]));
        g.__lumoEmit(parts.join(' ') + '\\n');
      };
      g.console = { log: g.print, info: g.print, warn: g.print, error: g.print, debug: g.print };
      g.process = {
        argv: argv,
        env: { LUMO: '1' },
        stdout: { write: function (s) { g.__lumoEmit(String(s)); return true; } },
        stderr: { write: function (s) { g.__lumoEmit(String(s)); return true; } },
        exit: function () {}
      };
    })(this);
    """

    nonisolated static func evaluate(code: String, name: String, args: [String], stdin: String) -> String {
        guard let ctx = JSContext() else { return "error: JSContext 创建失败" }

        var lines: [String] = []
        var total = 0
        var truncated = false
        let emit: @convention(block) (String) -> Void = { chunk in
            guard total < outputLimit else { truncated = true; return }
            var text = chunk
            if total + text.count > outputLimit {
                text = String(text.prefix(max(0, outputLimit - total)))
                truncated = true
            }
            total += text.count
            lines.append(text)
        }
        ctx.setObject(unsafeBitCast(emit, to: AnyObject.self), forKeyedSubscript: "__lumoEmit" as NSString)
        ctx.setObject(name, forKeyedSubscript: "__lumoName" as NSString)
        ctx.setObject(stdin, forKeyedSubscript: "__lumoStdin" as NSString)
        if let arr = JSValue(newArrayIn: ctx) {
            for (i, a) in args.enumerated() { arr.setObject(a, atIndexedSubscript: i) }
            ctx.setObject(arr, forKeyedSubscript: "__lumoArgs" as NSString)
        }
        // 先跑引导脚本，确保 argv / stdin / console 在用户代码之前就位
        ctx.evaluateScript(bootstrap, withSourceURL: URL(string: "lumo://bootstrap.js"))
        if let bootEx = ctx.exception {
            return "error: JS 运行环境初始化失败：\(bootEx.toString() ?? "未知错误")"
        }

        let result = ctx.evaluateScript(code, withSourceURL: URL(string: "lumo://\(name)"))
        var body = lines.joined()
        if let ex = ctx.exception {
            var msg = ex.toString() ?? "未知错误"
            let line = ex.objectForKeyedSubscript("line")?.toInt32() ?? -1
            if line > 0 { msg += "（第 \(line) 行）" }
            if let stack = ex.objectForKeyedSubscript("stack")?.toString(), !stack.isEmpty {
                msg += "\n" + stack
            }
            if !body.isEmpty && !body.hasSuffix("\n") { body += "\n" }
            return body + "error: " + msg
        }
        if let result = result, !result.isUndefined, !result.isNull {
            let s = result.toString() ?? ""
            if !s.isEmpty {
                if !body.isEmpty && !body.hasSuffix("\n") { body += "\n" }
                body += s
            }
        }
        if truncated { body += "\n… 输出过长，已截断" }
        return body.isEmpty ? "（无输出）" : body
    }
}

// MARK: - CSS 预览页
//
// CSS 不是脚本，但可以真的看效果：把这支样式套到一页示例元素上，
// 用 WebView 渲染。样式写在 <style> 里（对 `</style` 做转义，用户 CSS 里的字符串不会截断标签）。

enum ScriptPreviewHTML {
    static func cssDemo(css: String, name: String) -> String {
        let safeCSS = css.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
        let safeName = escape(name)
        return """
        <!doctype html>
        <html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <title>\(safeName) 预览</title>
        <style>\(safeCSS)</style>
        <style>
        /* 仅示例页自身的最小样式，写在用户样式之后，用户样式优先级更高时可覆盖本块的声明 */
        html { -webkit-text-size-adjust: 100%; }
        .lumo-demo-note { position: sticky; top: 0; font: 12px -apple-system, sans-serif;
          padding: 6px 12px; background: rgba(120,120,130,0.16); color: #555; z-index: 9; }
        </style>
        </head><body>
        <div class="lumo-demo-note">\(safeName) · 示例页面（套用了这份 CSS）</div>
        <h1>标题 H1</h1>
        <h2>副标题 H2</h2>
        <p>这是一段正文，用来检查字体、行高与颜色。<a href="#">一个链接</a>。</p>
        <p><button>按钮</button> <button disabled>禁用</button> <input placeholder="输入框" value="文本"> <input type="checkbox" checked> <select><option>选项一</option><option>选项二</option></select></p>
        <ul><li>列表项一</li><li>列表项二</li><li>列表项三</li></ul>
        <blockquote>引用块：看看左边框与斜体是否按样式生效。</blockquote>
        <table><thead><tr><th>名称</th><th>数值</th></tr></thead>
        <tbody><tr><td>甲</td><td>1</td></tr><tr><td>乙</td><td>2</td></tr></tbody></table>
        <pre><code>.class { color: #5b4bff; }</code></pre>
        <p class="card primary btn">带 class 的元素：.card .primary .btn</p>
        <p style="padding:8px 0"><span class="badge">.badge</span> <strong>strong</strong> <em>em</em> <small>small</small></p>
        </body></html>
        """
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
