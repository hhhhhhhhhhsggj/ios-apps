import Foundation

/// 单独提供只读索引，不把整个 Documents 暴露给通用的写、复制、删除工具。
enum PluginSourceIndex {
    static func search(path: String, keyword: String, limit: Int) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.starts(with: ["dsh", "plugins"]) || parts.first == "plugins" else { return nil }
        guard ToolAccess.level == 2 else { return "error: 搜索插件源码需要完全权限" }
        guard !parts.contains(where: { $0.hasPrefix(".") || $0.utf8.contains(0) }) else { return "error: 插件路径无效" }
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var root = docs
        for part in parts {
            root = root.appendingPathComponent(part)
            if (try? fm.destinationOfSymbolicLink(atPath: root.path)) != nil { return "error: 不支持链接路径" }
        }
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &directory) else { return "error: 不存在该插件路径：\(path)" }
        let maxHits = min(100, max(1, limit))
        var output: [String] = [], scanned = 0, bytes = 0
        func check(_ u: URL) {
            guard (try? fm.destinationOfSymbolicLink(atPath: u.path)) == nil else { return }
            let name = u.lastPathComponent.lowercased()
            guard ["js", "mjs", "cjs", "ts", "md", "css", "html"].contains(u.pathExtension.lowercased()) || name == "package.json" || (parts.first == "plugins" && u.pathExtension == "json") else { return }
            guard !["config", "secret", "credential", "token"].contains(where: { name.contains($0) }),
                  let size = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 2_000_000,
                  let text = try? String(contentsOf: u, encoding: .utf8) else { return }
            scanned += 1; bytes += size
            let rel = u.path.dropFirst(docs.path.count + 1)
            for (i, line) in text.components(separatedBy: "\n").enumerated() {
                guard let r = line.range(of: keyword, options: .caseInsensitive) else { continue }
                let part = String(line[..<r.lowerBound].suffix(55)) + String(line[r.lowerBound...].prefix(115))
                output.append("\(rel):\(i + 1): \(part)")
                if output.count >= maxHits { break }
            }
        }
        if directory.boolValue {
            guard let it = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return "error: 无法列出目录" }
            for case let file as URL in it {
                if Task.isCancelled { return "error: 搜索已取消" }
                if file.lastPathComponent == "node_modules" || (try? fm.destinationOfSymbolicLink(atPath: file.path)) != nil { it.skipDescendants(); continue }
                check(file)
                if output.count >= maxHits || bytes >= 16_000_000 || scanned >= 800 { output.append("[已达搜索上限，请缩小目录]"); break }
            }
        } else { check(root) }
        return "已检查 \(scanned) 个插件源码文件。\n" + (output.isEmpty ? "无匹配，未检查私有配置、隐藏文件或超大文件。" : output.joined(separator: "\n"))
    }
}
