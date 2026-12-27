import Foundation
import JavaScriptCore

// MARK: - 插件模型

struct PluginTool: Codable, Identifiable {
    var id: String { name }
    var name: String
    var description: String = ""
    /// 简化参数表：{"city": "string: 城市名", "days": "integer: 天数"}
    var params: [String: String] = [:]
    var required: [String] = []
    /// JavaScript 代码，可用 args / httpGet / httpPost / toBase64 / fromBase64 / console.log
    var script: String

    /// 转成 JSON Schema
    var schema: [String: Any] {
        var props: [String: Any] = [:]
        for (k, v) in params {
            let parts = v.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            let type = parts.first?.lowercased() ?? "string"
            let desc = parts.count > 1 ? parts[1] : ""
            props[k] = ["type": type, "description": desc]
        }
        return props
    }
}

enum LumoPluginUIKind: String, Codable, CaseIterable {
    case promptPreset
    case shortcutAction
    case informationCard
}

struct LumoPluginUIItem: Codable, Identifiable, Equatable {
    var id: String
    var kind: LumoPluginUIKind
    var title: String
    var subtitle: String = ""
    var payload: String = ""
    var symbol: String = "puzzlepiece.extension"
}

struct Plugin: Codable, Identifiable {
    var id = UUID()
    var name: String
    var version: String = "1.0"
    var author: String = ""
    var summary: String = ""
    var enabled: Bool = true
    var tools: [PluginTool] = []
    /// 声明式 Lumo 原生 UI；只允许 promptPreset / shortcutAction / informationCard 白名单。
    var lumoUI: [LumoPluginUIItem] = []
    /// 来源文件名，便于删除
    var fileName: String = ""

    enum CodingKeys: String, CodingKey {
        case id, name, version, author, enabled, tools, fileName, lumoUI
        case summary = "description"
    }
}

// MARK: - 工具注册表（线程安全缓存）

final class PluginRegistry {
    private static let lock = NSLock()
    private static var _specs: [ToolSpec] = []
    private static var _tools: [String: PluginTool] = [:]
    /// 工具名 → 它属于哪个插件文件（失败计数 / 暂停都要按插件+工具定位，不能只看工具名）
    private static var _owners: [String: String] = [:]
    /// 注册表里被同名工具挤掉的记录（隔离说明用）
    private static var _dropped: [String] = []

    static var specs: [ToolSpec] {
        lock.lock(); defer { lock.unlock() }
        return _specs
    }

    static func tool(named name: String) -> PluginTool? {
        lock.lock(); defer { lock.unlock() }
        return _tools[name]
    }

    static func owner(of name: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return _owners[name]
    }

    /// 同名工具里被跳过的（插件之间重名时只保留先来的那个）
    static var droppedDuplicates: [String] {
        lock.lock(); defer { lock.unlock() }
        return _dropped
    }

    /// 同步启用插件的工具。`owners` 的 key 是工具名，value 是插件文件名。
    /// 单个插件里的坏数据不会影响别的插件：这里逐条检查，坏工具跳过并记下原因。
    static func update(tools: [PluginTool], owners: [String: String] = [:]) {
        var specs: [ToolSpec] = []
        var map: [String: PluginTool] = [:]
        var own: [String: String] = [:]
        var dropped: [String] = []
        lock.lock(); defer { lock.unlock() }
        for t in tools {
            // 同名工具：先注册的留下，后来的记进 dropped（隔离，不覆盖）
            if map[t.name] != nil {
                let o = owners[t.name] ?? own[t.name] ?? "?"
                dropped.append("\(o)/\(t.name)")
                continue
            }
            specs.append(ToolSpec(name: t.name,
                                  description: t.description,
                                  parameters: t.schema,
                                  required: t.required))
            map[t.name] = t
            if let o = owners[t.name] { own[t.name] = o }
        }
        _specs = specs
        _tools = map
        _owners = own
        _dropped = dropped
    }
}

// MARK: - 执行器

/// 在 JavaScriptCore 里跑插件脚本。
/// 只注入 args / httpGet / httpPost / toBase64 / fromBase64 / console.log，
/// 不注入文件系统、剪贴板、定位或任意系统调用。
///
/// 失败隔离：
///   - 每个工具一次调用新建一个 JSContext，异常与全局变量不会串到别的工具；
///   - 调用在后台队列上执行，超过 `timeoutSeconds` 立刻返回超时错误，对话和其它插件不被拖住；
///   - 本机没有可用的 JS 中止接口，被丢下的脚本线程要跑完自己才退（见 `canAbortScript`，审计里如实写明）；
///   - 连续失败达到阈值由 PluginStore 在本次运行内暂停该工具（文件不动，用户可恢复）。
enum PluginRunner {

    /// 单次调用最多等多久（要比一次 httpGet 的 30 秒等待长，正常联网别被误判超时）
    static let timeoutSeconds: Double = 45
    /// httpGet / httpPost 各自再等多少秒
    static let requestTimeoutSeconds: Double = 30
    /// 返回值上限（超出截断，避免一次调用撑爆上下文）
    static let maxOutputCharacters = 20_000

    /// 能不能真的中止一个死循环脚本。JavaScriptCore 公开 API 没有这个能力，
    /// 只有私有 C 接口 JSContextGroupSetExecutionTimeLimit，这里不用它，所以如实写 false。
    static let canAbortScript = false

    static var watchdogNote: String {
        canAbortScript ? "已启用：单次执行超过 \(Int(timeoutSeconds)) 秒由 JavaScriptCore 中止。"
                       : "调用方超时：超过 \(Int(timeoutSeconds)) 秒这次调用立刻返回超时错误；但被丢下的脚本线程要等它自己跑完（死循环会占着一个后台线程直到 App 退出）。"
    }

    static let sandboxNote = "脚本跑在 JavaScriptCore（JSContext）里，注入的只有 args / httpGet / httpPost / toBase64 / fromBase64 / console.log；没有文件、剪贴板、定位、通知或系统 API。"

    // MARK: 调用入口

    static func run(_ tool: PluginTool, arguments: String) async -> String {
        let owner = PluginRegistry.owner(of: tool.name) ?? "?"
        let out = await runIsolated(tool, arguments: arguments)
        let ok = !out.hasPrefix("error:")
        await MainActor.run {
            PluginStore.shared.recordRun(owner: owner, tool: tool.name, ok: ok, message: out)
        }
        return out
    }

    /// 一次调用只允许给等待方交一次结果（JS 线程与超时看门狗会同时抢）
    private final class OnceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        private let cont: CheckedContinuation<String, Never>

        init(_ cont: CheckedContinuation<String, Never>) { self.cont = cont }

        func finish(_ text: String) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            done = true
            cont.resume(returning: text)
        }
    }

    /// 带超时的调用：JS 在后台队列跑，谁先回来用谁的结果（只 resume 一次）。
    private static func runIsolated(_ tool: PluginTool, arguments: String) async -> String {
        let script = tool.script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !script.isEmpty else {
            return "error: 工具「\(tool.name)」的 script 是空的，不能执行"
        }

        return await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            let box = OnceBox(cont)
            DispatchQueue.global(qos: .userInitiated).async {
                box.finish(evaluate(tool, script: script, arguments: arguments))
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                box.finish("error: 插件脚本超时（超过 \(Int(timeoutSeconds)) 秒未返回），本次调用已丢弃；" +
                           (canAbortScript ? "脚本已被中止。" : "本机没有可用的 JS 中止接口，那个后台线程要等脚本自己跑完。"))
            }
        }
    }

    // MARK: 同步求值（只在后台线程上跑）

    private static func evaluate(_ tool: PluginTool, script: String, arguments: String) -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8)))
            as? [String: Any] ?? [:]

        guard let ctx = JSContext() else { return "error: 无法创建 JS 环境" }
        var errText: String?
        ctx.exceptionHandler = { _, ex in
            errText = ex?.toString() ?? "unknown"
        }

        let argsJSON = (try? JSONSerialization.data(withJSONObject: args))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        _ = ctx.evaluateScript("var args = \(argsJSON);")
        errText = nil

        // 只允许 http/https：file://、data: 之类直接拒绝，返回空串
        func allowed(_ urlStr: String) -> URL? {
            guard let u = URL(string: urlStr), let scheme = u.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", let host = u.host, !host.isEmpty
            else { return nil }
            return u
        }

        // httpGet（同步等待，带超时）
        let httpGet: @convention(block) (String) -> String = { urlStr in
            guard let u = allowed(urlStr) else { return "" }
            var out = ""
            let sem = DispatchSemaphore(value: 0)
            var req = URLRequest(url: u)
            req.timeoutInterval = 25
            req.setValue("Lumo-Plugin/1.0", forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: req) { d, _, _ in
                if let d = d { out = String(data: d, encoding: .utf8) ?? "" }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + requestTimeoutSeconds)
            return out
        }
        ctx.setObject(httpGet, forKeyedSubscript: "httpGet" as NSString)

        // httpPost
        let httpPost: @convention(block) (String, String, String) -> String =
        { urlStr, body, contentType in
            guard let u = allowed(urlStr) else { return "" }
            var out = ""
            let sem = DispatchSemaphore(value: 0)
            var req = URLRequest(url: u)
            req.httpMethod = "POST"
            req.timeoutInterval = 25
            req.setValue(contentType.isEmpty ? "application/json" : contentType,
                         forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(body.utf8)
            URLSession.shared.dataTask(with: req) { d, _, _ in
                if let d = d { out = String(data: d, encoding: .utf8) ?? "" }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + requestTimeoutSeconds)
            return out
        }
        ctx.setObject(httpPost, forKeyedSubscript: "httpPost" as NSString)

        // b64 编解码
        let toB64: @convention(block) (String) -> String = { s in
            Data(s.utf8).base64EncodedString()
        }
        let fromB64: @convention(block) (String) -> String = { s in
            Data(base64Encoded: s).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        ctx.setObject(toB64, forKeyedSubscript: "toBase64" as NSString)
        ctx.setObject(fromB64, forKeyedSubscript: "fromBase64" as NSString)

        // log
        let logBlock: @convention(block) (String) -> Void = { s in
            Task { @MainActor in Console.shared.append(.output, "[plugin] \(s)") }
        }
        let console = JSValue(newObjectIn: ctx)
        console?.setObject(logBlock, forKeyedSubscript: "log" as NSString)
        ctx.setObject(console, forKeyedSubscript: "console" as NSString)

        // 包装成函数，支持 return
        let wrapped = """
        (function(args){
          try {
            \(script)
          } catch (e) {
            return "error: " + (e && e.message ? e.message : String(e));
          }
        })(args)
        """

        let result = ctx.evaluateScript(wrapped)
        if let e = errText, !e.isEmpty {
            return "error: \(e)"
        }
        if let r = result, !r.isUndefined, !r.isNull {
            if let s = r.toString() { return clip(s) }
        }
        return "(插件没有返回值)"
    }

    /// 截断超长返回值；截断时明确写出来，不假装是完整结果。
    private static func clip(_ s: String) -> String {
        guard s.count > maxOutputCharacters else { return s }
        return String(s.prefix(maxOutputCharacters))
            + "\n…（已截断：返回 \(s.count) 字符，只保留前 \(maxOutputCharacters) 字符）"
    }
}

// MARK: - 容错解码（JSON 里缺字段也能读）

extension PluginTool {
    enum CodingKeys: String, CodingKey {
        case name, description, params, required, script
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "unnamed"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        params = try c.decodeIfPresent([String: String].self, forKey: .params) ?? [:]
        required = try c.decodeIfPresent([String].self, forKey: .required) ?? []
        script = try c.decodeIfPresent(String.self, forKey: .script) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(description, forKey: .description)
        try c.encode(params, forKey: .params)
        try c.encode(required, forKey: .required)
        try c.encode(script, forKey: .script)
    }
}

extension Plugin {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名插件"
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0"
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        tools = try c.decodeIfPresent([PluginTool].self, forKey: .tools) ?? []
        lumoUI = Array((try c.decodeIfPresent([LumoPluginUIItem].self, forKey: .lumoUI) ?? []).prefix(12))
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(version, forKey: .version)
        try c.encode(author, forKey: .author)
        try c.encode(summary, forKey: .summary)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(tools, forKey: .tools)
        try c.encode(lumoUI, forKey: .lumoUI)
    }
}
