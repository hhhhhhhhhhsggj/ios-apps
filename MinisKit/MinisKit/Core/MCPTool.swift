import Foundation
import CoreFoundation
import WebKit

enum MCPGrant: String, CaseIterable, Identifiable {
    case files = "工作区读取与搜索"
    case edit = "工作区写入与编辑"
    case guest = "GuestKit 虚拟机"
    case alpine = "iSH · Alpine"
    case python = "Python · Pyodide"
    case node = "Node.js · 本机 main.js"
    case web = "独立网页浏览器"
    case model = "本地 GGUF 推理"
    var id: String { rawValue }
    var names: [String] {
        switch self {
        case .files: return ["fs_list", "fs_read", "fs_search"]
        case .edit: return ["fs_write", "fs_edit"]
        case .guest: return ["guestkit_exec"]
        case .alpine: return ["linux_exec"]
        case .python: return ["python_exec"]
        case .node: return ["node_run_main"]
        case .web: return ["browser_navigate", "browser_text", "browser_scroll", "browser_click", "browser_type", "browser_back"]
        case .model: return ["local_generate"]
        }
    }
    var minimum: Int {
        switch self {
        case .files, .model: return 0
        case .edit, .web: return 1
        case .node, .python, .guest, .alpine: return 2
        }
    }
}

@MainActor struct MCPTool {
    typealias Object = MCPWire.Object
    let spec: ToolSpec
    let grant: MCPGrant?
    var name: String { spec.name }
    var needsApproval: Bool { grant != nil && grant != .files && grant != .model }
    var definition: Object {
        let schema: Object = ["type":"object", "properties":spec.parameters, "required":spec.required, "additionalProperties":false]
        return ["name":name, "description":spec.description + (needsApproval ? " 调用需在 Lumo 逐次确认。" : ""), "inputSchema":schema]
    }
    static func catalog(grants: Set<MCPGrant>, model: Bool) -> [Self] {
        var list = [Self]()
        if let spec = ToolRunner.builtInSpec(named: "linux_status") { list.append(Self(spec: spec, grant: nil)) }
        for g in MCPGrant.allCases where grants.contains(g) && ToolAccess.level >= g.minimum {
            if g == .guest && GuestKitEngineInfo.availability != .engineLinked { continue }
            if g == .model && !model { continue }
            for name in g.names where ToolAccess.level >= ToolAccess.minimum(name) || g == .model {
                var spec: ToolSpec
                switch g {
                case .node:
                    spec = ToolSpec(name:name, description:"在 NodeMobile 运行 Lumo 用户预设的 Documents/node/main.js，返回本次输出。不接收外部代码。", parameters:[:])
                case .model:
                    spec = ToolSpec(name:name, description:"向用户选定的本地 GGUF 模型发送纯文本，单轮、无工具、无云端转发。", parameters:["prompt":["type":"string"]], required:["prompt"])
                default:
                    guard let builtin = ToolRunner.builtInSpec(named: name) else { continue }
                    spec = builtin
                }
                if g == .files || g == .edit {
                    let labels = ["fs_list":"列目录", "fs_read":"按行读取文本", "fs_search":"搜索文本", "fs_write":"写入文本", "fs_edit":"精确替换文本"]
                    spec.description = (labels[name] ?? name) + "。仅 work/ 工作区相对路径，不能访问插件、隐藏文件、脚本区或链接。"
                }
                if g == .python {
                    spec.parameters.removeValue(forKey: "path")
                    spec.required = ["code"]
                    spec.description = "在 App 的 Pyodide 环境运行给定 Python 代码；不接受路径。"
                }
                if g == .web { spec.description = "在独立临时浏览器操作 HTTPS 网页，不共享用户登录状态。" + name }
                list.append(Self(spec:spec, grant:g))
            }
        }
        return list.filter { item in
            !LumoToolToggles.disabled.contains(item.name) && (!LumoAgentPolicy.localOnly || item.name == "linux_status" || item.name == "local_generate")
        }
    }

    /// Schema validation is enforced server-side, independent of client behavior.
    func validate(_ input: Object) -> Object? {
        var args = input
        guard spec.required.allSatisfy({ args[$0] != nil }) else { return nil }
        let ranges = ["timeout":1...300, "offset":1...10_000_000, "lines":1...1000, "max_hits":1...200, "limit":1...32_000, "dy":(-20_000)...20_000]
        for (key, value) in input {
            guard let rule = spec.parameters[key] as? Object, let type = rule["type"] as? String else { return nil }
            switch type {
            case "string":
                guard let s = value as? String, !s.utf8.contains(0) else { return nil }
                let cap = ["content":96_000,"new":40_000,"old":40_000,"code":32_000,"prompt":32_000,"path":1024,"cwd":1024][key] ?? 4096
                guard s.utf8.count <= cap, !s.isEmpty || ["new","text","stdin","args","content"].contains(key) else { return nil }
            case "integer":
                guard let n = MCPWire.integer(value), ranges[key]?.contains(n) == true else { return nil }
                args[key] = n
            case "boolean":
                guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
            default: return nil
            }
        }
        if grant == .files || grant == .edit {
            let raw = (args["path"] as? String) ?? "work/"
            guard (!raw.hasPrefix("/") || raw == "/"), !raw.contains("\\"), raw.rangeOfCharacter(from:.controlCharacters) == nil else { return nil }
            let path = ToolPath(raw)
            guard path.valid, path.area == "work", !path.parts.contains(where:{ $0.hasPrefix(".") }),
                  !["plugins", "dsh"].contains(path.parts.first?.lowercased() ?? ""), path.url != nil else { return nil }
            args["path"] = "work/" + path.parts.joined(separator:"/")
            if grant == .edit && !path.writable { return nil }
            if name == "fs_read" || grant == .edit {
                guard let url = path.url else { return nil }
                if FileManager.default.fileExists(atPath:url.path) {
                    guard let info = try? url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
                          info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= 4_194_304 else { return nil }
                } else if name != "fs_write" { return nil }
            }
        }
        if let cwd = args["cwd"] as? String, !LinuxToolInfo.validDirectory(cwd) { return nil }
        if let url = args["url"] as? String, !BrowserBus.allowsIsolated(URL(string:url)) { return nil }
        return args
    }
}
