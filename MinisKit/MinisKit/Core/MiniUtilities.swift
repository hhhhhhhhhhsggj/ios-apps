import Foundation

/// Small read-only operations for planning work, before executing any edits.
enum MiniUtilities {
    typealias Args = [String: Any]
    static let specs = [
        ToolSpec(name:"tool_list", description:"按名称或功能查找可用工具，查看说明和必填参数。", parameters:["query":["type":"string"]]),
        ToolSpec(name:"fs_stat", description:"查询文件或目录是否存在、文件大小和修改时间，不读取正文。", parameters:["path":["type":"string"]], required:["path"]),
        ToolSpec(name:"fs_read_many", description:"按输入顺序读取最多 6 个 UTF-8 文件，每个最多 6000 字。路径用换行分隔。", parameters:["paths":["type":"string"]], required:["paths"]),
        ToolSpec(name:"url_inspect", description:"离线拆分网页链接的域名、路径、参数名和锚点，不联网。", parameters:["url":["type":"string"]], required:["url"]),
        ToolSpec(name:"text_find_replace", description:"在给定文本内预览精确替换及匹配次数，不会写文件。", parameters:["text":["type":"string"],"old":["type":"string"],"new":["type":"string"]], required:["text","old","new"])
    ]
    static func run(_ name: String, _ args: Args) async -> String? {
        func str(_ key: String) -> String { args[key] as? String ?? "" }
        switch name {
        case "tool_list":
            let q = str("query")
            let list = ToolRunner.modelSpecs.filter { q.isEmpty || ($0.name + $0.description).localizedCaseInsensitiveContains(q) }
            guard !list.isEmpty else { return "未找到已启用的匹配工具" }
            return list.map { "\($0.name)(\($0.required.joined(separator: ","))) · \($0.description.prefix(70))" }.joined(separator:"\n")
        case "fs_stat":
            guard let u = ToolPath(str("path")).url else { return "error: 路径无效" }
            do {
                let values = try u.resourceValues(forKeys: [.fileSizeKey,.contentModificationDateKey,.isDirectoryKey])
                let stamp = values.contentModificationDate?.ISO8601Format() ?? "未知"
                return "\(values.isDirectory == true ? "目录" : "文件") \(u.lastPathComponent) · \(values.fileSize ?? 0) B · \(stamp)"
            } catch { return "error: \(error.localizedDescription)" }
        case "fs_read_many":
            let paths = str("paths").split(separator:"\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard (1...6).contains(paths.count) else { return "error: paths 需要 1–6 个路径，每行一个" }
            return paths.map { path -> String in
                let header = "--- \(path) ---\n"
                guard let url = ToolPath(path).url, let values = try? url.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey]), values.isRegularFile == true, let n = values.fileSize, n <= 2_000_000,
                      let text = try? String(contentsOf: url, encoding:.utf8) else { return header + "error: 文件无效、不是文本或超过 2 MB" }
                return header + String(text.prefix(6000)) + (text.count > 6000 ? "\n[截断，请用 fs_read 分段]" : "")
            }.joined(separator:"\n")
        case "url_inspect":
            guard let url = URLComponents(string:str("url")), let host = url.host, let scheme = url.scheme, ["http","https"].contains(scheme.lowercased()) else { return "error: 需要完整的 HTTP(S) 链接" }
            return "协议：\(scheme)\n主机：\(host)\n路径：\(url.path)\n参数名：\((url.queryItems ?? []).map { $0.name }.joined(separator:", "))\n锚点：\(url.fragment ?? "")"
        case "text_find_replace":
            let text = str("text"), old = str("old"), new = str("new")
            guard !old.isEmpty, text.utf8.count <= 200000, args["new"] is String else { return "error: old 不能为空，文本需在 200 KB 以内且提供 new" }
            let hits = text.components(separatedBy:old).count - 1
            guard new.utf8.count <= 200000 / max(1,hits) else { return "error: 替换结果过大，请分段处理" }
            let result = text.replacingOccurrences(of:old,with:new)
            return "匹配 \(hits) 处 · 未写入\n" + String(result.prefix(12000)) + (result.count > 12000 ? "\n[预览已截断]" : "")
        default: return nil
        }
    }
}
