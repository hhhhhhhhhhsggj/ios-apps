import Foundation

/// Only gates agent runs. Explicitly opened sites and the user's system-level networking
/// are outside this policy. Unknown extensions are denied in local mode.
enum LumoAgentPolicy {
    static let offlineKey = "lumo.agent.localOnly.v1"
    static let protectKey = "lumo.agent.protectEffects.v1"
    static var localOnly: Bool { UserDefaults.standard.bool(forKey: offlineKey) }
    static var protectEffects: Bool { UserDefaults.standard.object(forKey: protectKey) as? Bool ?? true }
    static let offlineMessage = "已开启本机 Agent 模式。请先选择已安装的 GGUF 模型，或在工作台关闭该模式。不会回退到云端。"
    static let localTools: Set<String> = [
        "fs_list", "fs_read", "fs_search", "fs_tree", "fs_stat", "fs_read_many",
        "date_calc", "timestamp_tool", "unit_convert", "json_tool", "text_stats",
        "hash_text", "base64_tool", "diff_text", "text_transform", "device_info",
        "linux_status", "skill_list", "skill_read", "memory_get", "ask_user", "ocr",
        "pdf_text", "barcode_scan", "image_palette", "image_similarity", "zip_list", "dir_compare"
    ]
    static func permit(_ name: String) -> Bool { !localOnly || localTools.contains(name) }
    static func requireNetwork() throws {
        if localOnly { throw LLMError.decode(offlineMessage) }
    }
    enum Risk: String {
        case delete = "删除文件", replace = "移动或覆盖文件", send = "向外发送", open = "交给其他 App", personal = "更改个人数据", browser = "操作网页", extensions = "修改扩展"
    }
    static func risk(_ name: String, _ args: [String: Any]) -> Risk? {
        switch name {
        case "fs_delete": return .delete
        case "fs_move", "fs_edit": return .replace
        case "fs_copy", "fs_write", "download_file":
            let raw = args[name == "fs_copy" ? "to" : "path"] as? String ?? ""
            guard let url = ToolPath(raw).url else { return .replace }
            return FileManager.default.fileExists(atPath:url.path) ? .replace : nil
        case "http_request":
            let method = (args["method"] as? String ?? "GET").trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
            return ["GET","HEAD"].contains(method) && args["body"] == nil ? nil : .send
        case "share_file": return .send
        case "open_url":
            let url = args["url"] as? String ?? ""
            if url.hasPrefix("work/"), let file = ToolPath(url).url, FileManager.default.fileExists(atPath:file.path) { return nil }
            return .open
        case "browser_click", "browser_type": return .browser
        case "calendar_add", "reminder_add", "notify": return .personal
        case "clipboard": return (args["action"] as? String)?.lowercased() == "write" ? .personal : nil
        case "plugin_write", "skill_write": return .extensions
        default: return nil
        }
    }
    static func question(_ risk: Risk, _ name: String, _ args: [String:Any]) -> String {
        func field(_ key:String) -> String {
            let value = String((args[key] as? String ?? "").prefix(240))
            return TerminalTrace.redact(value).components(separatedBy:.controlCharacters).joined(separator:" ")
        }
        let target: String
        switch risk {
        case .delete: target = field("path") + "（目录会包含全部子项）"
        case .replace: target = name == "fs_move" || name == "fs_copy" ? field("from") + " → " + field("to") : field("path")
        case .send, .open:
            let url = URL(string:args["url"] as? String ?? "")
            target = name == "share_file" ? field("path") : (url?.host ?? url?.scheme ?? "地址不可用")
        case .browser: target = "页面元素：" + field("selector") + "。请先核对页面，支付、提交等操作应由你本人完成。"
        case .personal: target = field("title")
        case .extensions: target = field("name")
        }
        return "\(risk.rawValue) · \(name)\n\(target)\n仅批准当前一次操作，取消后不执行。"
    }
}
