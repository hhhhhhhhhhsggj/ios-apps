import Foundation

/// UI、对话与子任务共用同一套检查。这里的权限只影响工具调用，不改变 iOS 沙盒权限。
enum ToolAccess {
    static let labels = ["只读", "标准", "完全"]
    static var level: Int {
        let n = UserDefaults.standard.object(forKey: "pref.permLevel") as? Int ?? 1
        return labels.indices.contains(n) ? n : 0
    }
    static let mutations: Set<String> = ["fs_write", "fs_edit", "fs_mkdir", "fs_move", "fs_copy", "fs_delete", "download_file"]
    static func minimum(_ name: String, _ args: [String: Any] = [:]) -> Int {
        if name == "linux_exec" || name == "guestkit_exec" || name == "install_app" || name == "script_run" { return 2 }
        if name == "ios_project" || name.hasPrefix("remote_mcp_") {return 2}
        if AppleAgentTools.readOnly.contains(name) {return 0}
        if mutations.contains(name) {
            let paths = ["path", "from", "to"].compactMap { args[$0] as? String }.map { ToolPath($0) }
            if paths.contains(where: { $0.area == "scripts" }) { return 2 }
            if paths.contains(where: { $0.area == "creative" }) {
                if ["fs_edit", "fs_write"].contains(name) { return 1 }
                return 2
            }
            return 1
        }
        if name == "clipboard" { return args["action"] as? String == "write" ? 1 : 0 }
        if name == "http_request" { return ["GET", "HEAD"].contains((args["method"] as? String ?? "GET").uppercased()) ? 0 : 1 }
        switch name {
        case "linux_status", "github_search", "github_file", "github_project", "dsh_web_list", "dsh_web_status", "fs_list", "fs_read", "fs_search", "fs_tree", "fs_stat", "fs_read_many", "url_inspect", "text_find_replace", "tool_list", "browser_text", "device_info", "web_search", "web_read", "web_to_markdown", "weather", "location", "ocr", "image_info", "csv_preview", "subagent_list", "subagent_wait", "plugin_list", "skill_read", "skill_list", "memory_get", "memo_find", "todo_list", "calendar_list", "reminder_list", "deepseek_balance", "date_calc", "currency", "password_gen", "unit_convert", "split_bill", "text_stats", "json_tool", "hash_text", "base64_tool", "regex_find", "diff_text", "timestamp_tool", "random_pick", "text_transform", "ask_user": return 0
        default: return 1 // 插件和新工具默认不可在只读模式下执行
        }
    }
}

struct ToolPath {
    let area: String
    let parts: [String]
    let valid: Bool
    init(_ path: String) {
        var p = path.split(separator: "/").map(String.init).filter { $0 != "." }
        valid = !p.contains("..") && !path.utf8.contains(0)
        if let first = p.first, ["creative", "scripts", "work"].contains(first) {
            area = p.removeFirst()
        } else { area = "work" }
        parts = p
    }
    var isEntry: Bool { area == "creative" && parts.map { $0.lowercased() } == ["index.html"] }
    var url: URL? {
        guard valid else { return nil }
        let fm = FileManager.default
        var u = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for component in [area] + parts {
            u = u.appendingPathComponent(component)
            if (try? fm.destinationOfSymbolicLink(atPath: u.path)) != nil { return nil }
        }
        return u
    }
    var writable: Bool {
        guard let first = parts.first, url != nil else { return false }
        return area != "creative" || !["backup", ".version"].contains(first.lowercased())
    }
}

extension ToolRunner {
    func resolve(_ path: String) -> URL? { ToolPath(path).url }

    func prepareChange(_ name: String, _ args: [String: Any]) throws -> String? {
        let key = (name == "fs_copy" || name == "fs_move") ? "to" : "path"
        let destination = ToolPath(args[key] as? String ?? "")
        guard destination.writable else { return "error: 不能修改根目录、备份、版本文件或无效路径" }
        if name == "fs_move" {
            let source = ToolPath(args["from"] as? String ?? "")
            guard source.writable, !source.isEntry else { return "error: 不能移动根目录、备份或创造页入口" }
        }
        if destination.isEntry {
            guard name == "fs_write" || name == "fs_edit" else { return "error: 请用 fs_write 或 fs_edit 修改创造页入口，原文件会自动备份" }
            let fm = FileManager.default
            if let u = destination.url, fm.fileExists(atPath: u.path) {
                guard let backup = resolve("creative/backup") else { return "error: 备份目录不可用" }
                try fm.createDirectory(at: backup, withIntermediateDirectories: true)
                try fm.copyItem(at: u, to: backup.appendingPathComponent("index-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).html"))
            }
        }
        return nil
    }
}
