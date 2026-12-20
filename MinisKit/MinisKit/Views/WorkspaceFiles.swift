import SwiftUI
import Foundation

// MARK: - 工作区文件模型与工具
//
// 工作区页面（EditorView）和文件选择器（WorkFilePicker）共用同一份扫描、
// 排序与外观规则，保证两处看到的是同一批文件、同一种排序和同一套图标。

// MARK: 排序维度

enum WorkspaceSort: String, CaseIterable, Identifiable {
    case name
    case modified
    case size

    var id: String { rawValue }

    var label: String {
        switch self {
        case .name:     return "名称"
        case .modified: return "修改时间"
        case .size:     return "大小"
        }
    }

    var symbol: String {
        switch self {
        case .name:     return "textformat.abc"
        case .modified: return "clock"
        case .size:     return "arrow.up.arrow.down"
        }
    }
}

// MARK: 条目

struct WorkspaceItem: Identifiable, Hashable {
    let url: URL
    /// 相对 work/ 的路径，如 "assets/app.css"
    let rel: String
    let isDir: Bool
    let size: Int
    let modified: Date

    var id: String { rel }
    var name: String { url.lastPathComponent }
    var ext: String { url.pathExtension.lowercased() }

    /// 所在目录（相对 work/，根目录为空串）
    var directory: String {
        let parts = rel.split(separator: "/").map(String.init)
        guard parts.count > 1 else { return "" }
        return parts.dropLast().joined(separator: "/")
    }

    /// "work/" 或 "work/assets"
    var displayDirectory: String {
        directory.isEmpty ? "work/" : "work/" + directory
    }
}

// MARK: 文件操作

enum WorkspaceFiles {

    static var root: URL { ToolRunnerWorkRoot.url }

    /// 相对 work/ 的路径
    static func relativePath(_ url: URL) -> String {
        let base = root.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        guard p.hasPrefix(base) else { return url.lastPathComponent }
        var s = String(p.dropFirst(base.count))
        if s.hasPrefix("/") { s.removeFirst() }
        return s
    }

    static func url(for rel: String) -> URL {
        var clean = rel
        while clean.hasPrefix("/") { clean.removeFirst() }
        return root.appendingPathComponent(clean)
    }

    /// 递归扫描 work/（跳过隐藏文件），返回扁平条目
    static func scan(includeDirs: Bool = false, limit: Int = 2000) -> [WorkspaceItem] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey,
                                         .contentModificationDateKey]
        guard let en = fm.enumerator(at: root,
                                     includingPropertiesForKeys: Array(keys),
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }

        var out: [WorkspaceItem] = []
        for case let u as URL in en {
            if (try? fm.destinationOfSymbolicLink(atPath: u.path)) != nil { en.skipDescendants(); continue }
            guard let v = try? u.resourceValues(forKeys: keys) else { continue }
            let isDir = v.isDirectory ?? false
            if isDir && !includeDirs { continue }
            out.append(WorkspaceItem(url: u,
                                     rel: relativePath(u),
                                     isDir: isDir,
                                     size: v.fileSize ?? 0,
                                     modified: v.contentModificationDate ?? .distantPast))
            if out.count >= limit { break }
        }
        return out
    }

    /// 按维度排序，ascending 为 false 时倒序
    static func sort(_ items: [WorkspaceItem], by key: WorkspaceSort,
                     ascending: Bool) -> [WorkspaceItem] {
        var sorted: [WorkspaceItem]
        switch key {
        case .name:
            sorted = items.sorted {
                let r = $0.rel.localizedStandardCompare($1.rel)
                if r == .orderedSame { return $0.rel < $1.rel }
                return r == .orderedAscending
            }
        case .modified:
            sorted = items.sorted {
                if $0.modified == $1.modified { return $0.rel < $1.rel }
                return $0.modified < $1.modified
            }
        case .size:
            sorted = items.sorted {
                if $0.size == $1.size { return $0.rel < $1.rel }
                return $0.size < $1.size
            }
        }
        if ascending { return sorted }
        return Array(sorted.reversed())
    }

    // MARK: 文本化

    static func sizeText(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        return String(format: "%.1f MB", kb / 1024)
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    static func timeText(_ date: Date) -> String {
        guard date > Date(timeIntervalSince1970: 0) else { return "—" }
        if Calendar.current.isDateInToday(date) {
            return "今天 " + clockFormatter.string(from: date)
        }
        return dateFormatter.string(from: date)
    }

    // MARK: 类型判断

    private static let runnableExts: Set<String> = ["py", "sh", "js"]
    private static let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp",
                                                 "heic", "svg", "bmp", "ico"]
    private static let previewExts: Set<String> = ["html", "htm", "md", "markdown", "json",
                                                   "css", "js", "ts", "py", "sh", "xml",
                                                   "yml", "yaml", "txt", "svg", "pdf"]
    private static let binaryExts: Set<String> = ["ipa", "zip", "gz", "tar", "mp3", "mp4",
                                                  "mov", "m4a", "wav", "ttf", "otf", "woff",
                                                  "woff2", "sqlite", "db", "wasm", "dylib"]

    static func isRunnable(_ ext: String) -> Bool { runnableExts.contains(ext) }
    static func isImage(_ ext: String) -> Bool { imageExts.contains(ext) }

    static func isPreviewable(_ ext: String) -> Bool {
        previewExts.contains(ext) || imageExts.contains(ext)
    }

    /// 二进制 / 媒体文件：不进文本编辑器
    static func isBinary(_ ext: String) -> Bool {
        binaryExts.contains(ext) || imageExts.contains(ext)
    }

    // MARK: 外观

    static func symbol(for ext: String) -> String {
        switch ext {
        case "html", "htm":          return "chevron.left.forwardslash.chevron.right"
        case "css":                  return "paintbrush.fill"
        case "js", "ts":             return "curlybraces"
        case "json":                 return "curlybraces.square"
        case "md", "markdown":       return "doc.text.fill"
        case "txt":                  return "doc.plaintext.fill"
        case "py":                   return "terminal.fill"
        case "sh":                   return "chevron.right.square.fill"
        case "png", "jpg", "jpeg",
             "gif", "webp", "heic":  return "photo.fill"
        case "svg":                  return "scribble.variable"
        case "pdf":                  return "doc.richtext.fill"
        case "ipa":                  return "shippingbox.fill"
        case "mp3", "wav", "m4a":    return "waveform"
        case "mp4", "mov":           return "film.fill"
        default:                     return "doc.fill"
        }
    }

    static func colors(for ext: String) -> [Color] {
        switch ext {
        case "html", "htm":
            return [Color(red: 0.98, green: 0.55, blue: 0.30), LumoTheme.violet]
        case "css":
            return [LumoTheme.cyan, LumoTheme.blue]
        case "js", "ts":
            return [Color(red: 0.96, green: 0.78, blue: 0.26), Color(red: 0.98, green: 0.55, blue: 0.30)]
        case "json":
            return [LumoTheme.indigo, LumoTheme.violet]
        case "md", "markdown", "txt":
            return [LumoTheme.blue, LumoTheme.indigo]
        case "py":
            return [LumoTheme.blue, LumoTheme.cyan]
        case "sh":
            return [Color(white: 0.36), Color(white: 0.20)]
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg":
            return [Color(red: 0.93, green: 0.36, blue: 0.72), LumoTheme.violet]
        case "pdf":
            return [Color(red: 0.94, green: 0.33, blue: 0.36), Color(red: 0.98, green: 0.55, blue: 0.30)]
        default:
            return [Color(white: 0.55), Color(white: 0.38)]
        }
    }

    static func kindLabel(_ ext: String) -> String {
        switch ext {
        case "":            return "文件"
        case "html", "htm": return "HTML 页面"
        case "css":         return "CSS 样式"
        case "js":          return "JavaScript"
        case "ts":          return "TypeScript"
        case "json":        return "JSON"
        case "md", "markdown": return "Markdown"
        case "txt":         return "纯文本"
        case "py":          return "Python 脚本"
        case "sh":          return "Shell 脚本"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg": return "图片"
        case "pdf":         return "PDF 文档"
        case "ipa":         return "iOS 安装包"
        case "mp3", "wav", "m4a": return "音频"
        case "mp4", "mov":  return "视频"
        default:            return ext.uppercased() + " 文件"
        }
    }

    // MARK: 预览源

    /// 图片 / PDF 直接交给 WebView 打开本地文件，其余走 PreviewKit 渲染
    static func source(for rel: String, text: String, url: URL) -> WebView.Source {
        let ext = (rel as NSString).pathExtension.lowercased()
        if isImage(ext) || ext == "pdf" { return .file(url) }
        return PreviewKit.source(for: rel, text: text)
    }

    // MARK: 新建模板

    static func template(for ext: String, name: String) -> String {
        switch ext {
        case "html", "htm":
            return """
            <!DOCTYPE html>
            <html lang="zh-CN">
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width, initial-scale=1">
              <title>\(name)</title>
              <style>
                body { margin: 24px; font-family: -apple-system, system-ui, sans-serif; }
                h1 { font-size: 24px; }
              </style>
            </head>
            <body>
              <h1>Hello Lumo</h1>
              <p>在右侧编辑，保存后点预览即可看到效果。</p>
            </body>
            </html>

            """
        case "md", "markdown":
            return "# \(name)\n\n"
        case "json":
            return "{\n  \n}\n"
        case "css":
            return ":root {\n  \n}\n"
        case "js":
            return "// \(name)\nconsole.log('hello');\n"
        case "py":
            return "# \(name)\nprint('hello')\n"
        case "sh":
            return "#!/bin/sh\necho hello\n"
        default:
            return ""
        }
    }
}

// MARK: - 排序菜单

/// 工作区共用排序菜单：把选择写进 AppStorage，工作区和文件选择器同步
struct WorkspaceSortMenu: View {
    @AppStorage("pref.workSortKey") private var sortRaw = WorkspaceSort.name.rawValue
    @AppStorage("pref.workSortAsc") private var ascending = true

    private var current: WorkspaceSort {
        WorkspaceSort(rawValue: sortRaw) ?? .name
    }

    var body: some View {
        Menu {
            Picker("排序方式", selection: $sortRaw) {
                ForEach(WorkspaceSort.allCases) { s in
                    Label(s.label, systemImage: s.symbol).tag(s.rawValue)
                }
            }
            Button {
                ascending.toggle()
            } label: {
                Label(ascending ? "改为倒序" : "改为正序",
                      systemImage: ascending ? "arrow.down" : "arrow.up")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: current.symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(current.label)
                    .font(.caption.weight(.medium))
                Image(systemName: ascending ? "arrow.up" : "arrow.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(LumoTheme.violet)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(LumoTheme.violet.opacity(0.10), in: Capsule())
            .overlay {
                Capsule().strokeBorder(LumoTheme.violet.opacity(0.20), lineWidth: 0.6)
            }
        }
        .accessibilityLabel("排序：\(current.label)")
    }
}
