import Foundation
import UIKit

/// 扩展工具集（参考 open-webui / mcp 常用工具）：网页转 Markdown、文件操作、CSV、文本处理等
extension ToolRunner {

    static let extraSpecs: [ToolSpec] = [
        ToolSpec(name: "web_to_markdown",
                 description: "打开一个网页并把正文转成干净的 Markdown（去掉脚本/样式/导航），适合读文章、文档、维基。",
                 parameters: ["url": ["type": "string"],
                              "limit": ["type": "integer", "description": "最多返回多少字，默认 6000"]],
                 required: ["url"]),

        ToolSpec(name: "fs_mkdir",
                 description: "新建文件夹（工作区 work/ 下）。",
                 parameters: ["path": ["type": "string"]],
                 required: ["path"]),

        ToolSpec(name: "fs_move",
                 description: "移动或重命名工作区里的文件/文件夹。",
                 parameters: ["from": ["type": "string"], "to": ["type": "string"]],
                 required: ["from", "to"]),

        ToolSpec(name: "fs_copy",
                 description: "复制工作区里的文件/文件夹。",
                 parameters: ["from": ["type": "string"], "to": ["type": "string"]],
                 required: ["from", "to"]),

        ToolSpec(name: "fs_delete",
                 description: "删除工作区里的文件或文件夹（不可恢复，谨慎使用）。",
                 parameters: ["path": ["type": "string"]],
                 required: ["path"]),

        ToolSpec(name: "fs_tree",
                 description: "树状查看工作区目录结构（最多 3 层），快速了解项目布局。",
                 parameters: ["path": ["type": "string", "description": "默认根目录"]],
                 required: []),

        ToolSpec(name: "csv_preview",
                 description: "读取 CSV/TSV 文件：返回列名、行数、前几行（可当 JSON 数组返回）。支持指定筛选关键词。",
                 parameters: ["path": ["type": "string"],
                              "rows": ["type": "integer", "description": "返回前几行，默认 10"],
                              "filter": ["type": "string", "description": "包含该关键词的行"],
                              "as_json": ["type": "boolean", "description": "true 则返回 JSON 数组"]],
                 required: ["path"]),

        ToolSpec(name: "text_transform",
                 description: "对文本做行处理：sort 排序 / uniq 去重 / reverse 倒序 / upper 大写 / lower 小写 / trim 去空行 / numbered 加行号 / shuffle 打乱。",
                 parameters: ["op": ["type": "string"],
                              "text": ["type": "string"]],
                 required: ["op", "text"]),

        ToolSpec(name: "image_info",
                 description: "读取图片信息：宽高、格式、文件大小（工作区里的图片）。",
                 parameters: ["path": ["type": "string"]],
                 required: ["path"]),

        ToolSpec(name: "random_pick",
                 description: "随机数/随机抽取：min/max 取随机整数，或 items 逗号分隔里随机抽 count 个。",
                 parameters: ["min": ["type": "integer"],
                              "max": ["type": "integer"],
                              "items": ["type": "string", "description": "候选列表，逗号分隔"],
                              "count": ["type": "integer", "description": "抽几个，默认 1"]],
                 required: [])
    ]

    func runExtra(_ name: String, _ args: [String: Any]) async -> String? {
        switch name {
        case "web_to_markdown": return await webToMarkdown(args)
        case "fs_mkdir":  return fsMkdir(args)
        case "fs_move":   return fsMoveCopy(args, copy: false)
        case "fs_copy":   return fsMoveCopy(args, copy: true)
        case "fs_delete": return fsDelete(args)
        case "fs_tree":   return fsTree(args)
        case "csv_preview": return csvPreview(args)
        case "text_transform": return textTransform(args)
        case "image_info": return imageInfo(args)
        case "random_pick": return randomPick(args)
        default: return nil
        }
    }

    // MARK: 实现

    private func webToMarkdown(_ args: [String: Any]) async -> String {
        guard let raw = args["url"] as? String, let url = URL(string: raw) else { return "error: url 无效" }
        do {
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
            let (data, _) = try await URLSession.shared.data(for: req)
            var html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            for tag in ["script", "style", "noscript", "svg", "nav", "header", "footer"] {
                html = html.replacingOccurrences(of: "(?is)<\(tag)[^>]*>.*?</\(tag)>", with: "", options: .regularExpression)
            }
            // 标题
            for i in 1...6 {
                html = html.replacingOccurrences(of: "(?is)<h\(i)[^>]*>(.*?)</h\(i)>", with: "\n\n" + String(repeating: "#", count: i) + " $1\n\n", options: .regularExpression)
            }
            html = html.replacingOccurrences(of: "(?is)<li[^>]*>(.*?)</li>", with: "- $1\n", options: .regularExpression)
            html = html.replacingOccurrences(of: "(?is)<a [^>]*href=\"([^\"]+)\"[^>]*>(.*?)</a>", with: "[$2]($1)", options: .regularExpression)
            html = html.replacingOccurrences(of: "(?is)<(br|/p|/div|/tr|/li)[^>]*>", with: "\n", options: .regularExpression)
            html = html.replacingOccurrences(of: "(?is)<[^>]+>", with: "", options: .regularExpression)
            html = html.replacingOccurrences(of: "&nbsp;", with: " ")
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
            let lines = html.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            let clean = lines.filter { !$0.isEmpty }.joined(separator: "\n")
            let limit = max(500, args["limit"] as? Int ?? 6000)
            return String(clean.prefix(limit))
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    private func fsMkdir(_ args: [String: Any]) -> String {
        guard let u = resolve(args["path"] as? String ?? "") else { return "error: 无效路径或符号链接" }
        do { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return "已创建 \(u.lastPathComponent)" }
        catch { return "error: \(error.localizedDescription)" }
    }

    private func fsMoveCopy(_ args: [String: Any], copy: Bool) -> String {
        guard let a = resolve(args["from"] as? String ?? "") else { return "error: 无效路径或符号链接" }
        guard let b = resolve(args["to"] as? String ?? "") else { return "error: 无效路径或符号链接" }
        let fm = FileManager.default
        guard !ToolPath(args["from"] as? String ?? "").parts.isEmpty else { return "error: 不能复制或移动根目录" }
        guard fm.fileExists(atPath: a.path) else { return "error: 源不存在" }
        do {
            guard !fm.fileExists(atPath: b.path), !b.path.hasPrefix(a.path + "/") else { return "error: 目标已存在或位于源目录内，请换一个位置" }
            try fm.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: true)
            if copy { try fm.copyItem(at: a, to: b) } else { try fm.moveItem(at: a, to: b) }
            return "已\(copy ? "复制" : "移动")到 \(b.lastPathComponent)"
        } catch { return "error: \(error.localizedDescription)" }
    }

    private func fsDelete(_ args: [String: Any]) -> String {
        guard let u = resolve(args["path"] as? String ?? "") else { return "error: 无效路径或符号链接" }
        do { try FileManager.default.removeItem(at: u); return "已删除 \(u.lastPathComponent)" }
        catch { return "error: \(error.localizedDescription)" }
    }

    private func fsTree(_ args: [String: Any]) -> String {
        guard let root = resolve(args["path"] as? String ?? "") else { return "error: 无效路径或符号链接" }
        var out: [String] = []
        func walk(_ u: URL, _ depth: Int, _ prefix: String) {
            guard depth <= 3, out.count < 300 else { return }
            let items = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for i in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if out.count >= 300 { break }
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: i.path)) != nil { continue }
                let isDir = (try? i.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                out.append(prefix + (isDir ? "📁 " : "📄 ") + i.lastPathComponent)
                if isDir { walk(i, depth + 1, prefix + "  ") }
            }
        }
        walk(root, 0, "")
        return out.isEmpty ? "（空目录）" : out.prefix(300).joined(separator: "\n")
    }

    private func csvPreview(_ args: [String: Any]) -> String {
        guard let u = resolve(args["path"] as? String ?? "") else { return "error: 无效路径或符号链接" }
        guard let raw = try? String(contentsOf: u, encoding: .utf8) else { return "error: 读不到文件" }
        let lines = raw.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard let head = lines.first else { return "error: 空文件" }
        let sep: Character = head.contains("\t") ? "\t" : ","
        func split(_ l: String) -> [String] {
            l.split(separator: sep, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        let cols = split(head)
        var rows = lines.dropFirst().map(split)
        if let f = args["filter"] as? String, !f.isEmpty { rows = rows.filter { $0.joined(separator: " ").localizedCaseInsensitiveContains(f) } }
        let n = max(1, args["rows"] as? Int ?? 10)
        if args["as_json"] as? Bool == true {
            let arr: [[String: String]] = rows.prefix(n).map { r in
                var d: [String: String] = [:]
                for (i, c) in cols.enumerated() where i < r.count { d[c] = r[i] }
                return d
            }
            if let d = try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted, .fragmentsAllowed]),
               let s = String(data: d, encoding: .utf8) { return s }
        }
        var out = "列（\(cols.count)）：" + cols.joined(separator: " | ") + "\n共 \(rows.count) 行，前 \(min(n, rows.count)) 行：\n"
        for r in rows.prefix(n) { out += r.joined(separator: " | ") + "\n" }
        return out
    }

    private func textTransform(_ args: [String: Any]) -> String {
        let op = (args["op"] as? String ?? "").lowercased()
        let text = args["text"] as? String ?? ""
        var lines = text.components(separatedBy: "\n")
        switch op {
        case "sort": lines.sort()
        case "uniq": var seen = Set<String>(); lines = lines.filter { seen.insert($0).inserted }
        case "reverse": lines.reverse()
        case "upper": return text.uppercased()
        case "lower": return text.lowercased()
        case "trim": lines = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        case "numbered": return lines.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n")
        case "shuffle": lines.shuffle()
        default: return "error: 不支持的 op，可用 sort/uniq/reverse/upper/lower/trim/numbered/shuffle"
        }
        return lines.joined(separator: "\n")
    }

    private func imageInfo(_ args: [String: Any]) -> String {
        guard let u = resolve(args["path"] as? String ?? "") else { return "error: 无效路径或符号链接" }
        guard let img = UIImage(contentsOfFile: u.path), let data = try? Data(contentsOf: u) else { return "error: 不是图片或读不到" }
        let fmt: String
        switch u.pathExtension.lowercased() {
        case "png": fmt = "PNG"; case "jpg", "jpeg": fmt = "JPEG"; case "gif": fmt = "GIF"; case "webp": fmt = "WebP"; case "heic": fmt = "HEIC"; default: fmt = u.pathExtension.uppercased()
        }
        let dim = img.size
        let px = Int(dim.width * img.scale)
        return "\(u.lastPathComponent)\n格式: \(fmt)\n尺寸: \(px) × \(Int(dim.height * img.scale))\n大小: \(data.count) 字节"
    }

    private func randomPick(_ args: [String: Any]) -> String {
        if let items = args["items"] as? String, !items.isEmpty {
            let arr = items.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let n = max(1, min(arr.count, args["count"] as? Int ?? 1))
            return arr.shuffled().prefix(n).joined(separator: "\n")
        }
        let lo = args["min"] as? Int ?? 0
        let hi = args["max"] as? Int ?? 100
        return String(Int.random(in: min(lo, hi)...max(lo, hi)))
    }
}
