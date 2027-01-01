import Foundation
import CryptoKit

// MARK: - Lumo 存储：共享文件夹 / 外部挂载 / 受限 iCloud 同步（纯逻辑层）
//
// 设计边界（与 Views/LumoFoldersView.swift 一致）：
// 1. 只操作 work/Shared（所有会话共用的交换区）与用户显式选择的文件夹；
//    AI 的 fs_* 工具走 ToolPath，只能管理 work 下的副本，碰不到外部挂载与云端目录。
// 2. 挂载与 iCloud 都只保存「用户亲自在系统文件选择器里选中」的 security-scoped 书签，
//    每次使用当场开启 scope、用完立刻关闭；不后台扫描、不自动运行。
// 3. 没有任何网络代码：iCloud 一栏走系统「文件」提供者，不读写 App 私有的 iCloud 容器，
//    也不把「没配置 entitlement」说成「云容器同步」。
// 4. 双向同步只发生在 work/Shared 与专用文件夹 LumoShared 之间：拒绝符号链接、
//    拒绝路径越界、跳过隐藏文件与凭据类文件、跳过超限文件；从不删除任何一侧的文件。
// 5. 每次同步都先出「预览」，用户勾选并显式确认后才写入。

// MARK: - 模式

/// 存储页的三个入口：共享文件夹 / 挂载外部文件夹 / iCloud 同步。
enum LumoFolderMode: String, CaseIterable, Identifiable, Hashable {
    case shared
    case mounts
    case cloud

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shared: return "共享文件夹"
        case .mounts: return "挂载外部文件夹"
        case .cloud: return "iCloud 同步"
        }
    }

    var symbol: String {
        switch self {
        case .shared: return "folder.fill"
        case .mounts: return "externaldrive.fill"
        case .cloud: return "icloud.fill"
        }
    }

    var tagline: String {
        switch self {
        case .shared:
            return "work/Shared 是所有会话共用的交换区，用系统「文件」选择器导入导出；AI 只能管理 work 下的这些副本。"
        case .mounts:
            return "把「文件」里的外部文件夹挂进来只读浏览：授权书签持久保存，失效时可重新选择，随时可以移除。"
        case .cloud:
            return "只和你明确选中的 iCloud 云盘专用文件夹 LumoShared 做受限双向同步：先预览，再逐次确认。"
        }
    }
}

// MARK: - 错误

enum LumoFolderError: LocalizedError {
    case accessDenied
    case unsafePath
    case tooLarge(String)
    case unsupportedName(String)
    case notDedicatedFolder
    case insideSandbox
    case notDownloaded
    case unavailable

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "系统未授予该文件夹的访问权限，请重新选择并在提示中允许"
        case .unsafePath:
            return "路径不安全（符号链接或目录越界），已拒绝"
        case .tooLarge(let name):
            return "\(name) 超过大小限制，已跳过"
        case .unsupportedName(let name):
            return "\(name) 不符合规则，已跳过"
        case .notDedicatedFolder:
            return "只能选择名为「\(LumoFolderGuard.cloudFolderName)」的专用文件夹"
        case .insideSandbox:
            return "不能选择 Minis 自己的目录"
        case .notDownloaded:
            return "等待 iCloud 把这个文件下载到本机后再试"
        case .unavailable:
            return "目录暂不可用"
        }
    }
}

// MARK: - 限制

enum LumoFolderLimits {
    /// 双向同步：单侧最多检查的文件数、单文件与累计体积、子目录层数
    static let maxFiles = 200
    static let maxFileSize = 16 * 1024 * 1024
    static let maxTotalSize = 128 * 1024 * 1024
    static let maxDepth = 4
    /// 共享文件夹一次导入的批量上限
    static let maxImportFiles = 32
    static let maxImportFileSize = 64 * 1024 * 1024
    static let maxImportTotal = 256 * 1024 * 1024
    /// 列表页最多展示的条目数
    static let maxListEntries = 300
}

// MARK: - 守卫：路径、扩展名、凭据

enum LumoFolderGuard {
    /// iCloud 一栏只接受这个名字的专用文件夹（大小写不敏感）
    static let cloudFolderName = "LumoShared"
    /// 写进专用文件夹的标记文件（隐藏文件，不参与同步）
    static let markerName = ".lumo-sync.json"

    /// 允许参与双向同步的扩展名：常见文档 / 图像 / 音视频 / 源码
    static let allowedExtensions: Set<String> = [
        "txt", "md", "markdown", "rtf", "json", "csv", "tsv", "xml", "yaml", "yml", "log", "sql",
        "pdf", "png", "jpg", "jpeg", "heic", "webp", "gif", "svg",
        "mp3", "m4a", "wav", "mp4", "mov",
        "swift", "py", "js", "mjs", "ts", "tsx", "jsx", "html", "css", "scss", "sh"
    ]

    /// 凭据 / 密钥类扩展名：任何情况下都不进入双向同步
    static let sensitiveExtensions: Set<String> = [
        "pem", "key", "p12", "pfx", "cer", "crt", "der", "mobileprovision",
        "provisionprofile", "keystore", "jks", "asc", "gpg", "env"
    ]

    /// 文件名里出现这些词的也不参与同步（凭据不上传、不下载）
    static let sensitiveWords: [String] = [
        "token", "secret", "credential", "password", "passwd", "apikey",
        "api_key", "api-key", "cookie", "keychain", "privatekey", "private_key",
        "id_rsa", ".env"
    ]

    static func isSensitive(_ name: String) -> Bool {
        let lower = name.lowercased()
        if sensitiveExtensions.contains((name as NSString).pathExtension.lowercased()) { return true }
        return sensitiveWords.contains { lower.contains($0) }
    }

    /// 双向同步的准入判断：返回 nil 表示可以同步，否则返回拒绝原因
    static func cloudRejection(for name: String) -> String? {
        if name.hasPrefix(".") { return "隐藏文件不参与同步" }
        if isSensitive(name) { return "疑似凭据 / 密钥文件，不参与同步" }
        let ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty || !allowedExtensions.contains(ext) { return "扩展名不在同步范围内" }
        return nil
    }

    /// 相对路径必须是干净的、只向下的路径（不含 ..、绝对路径、控制字符等）
    static func isSafeRelativePath(_ path: String) -> Bool {
        if path.isEmpty || path.hasPrefix("/") || path.hasSuffix("/") { return false }
        if path.utf8.contains(0) { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.isEmpty { return false }
        for part in parts {
            if part.isEmpty || part == "." || part == ".." { return false }
            if part.contains("\\") || part.contains(":") { return false }
            if part.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return false }
        }
        return true
    }

    /// child 是否落在 root 之内（含 root 本身）；两边都先标准化并解析符号链接
    static func isInside(_ child: URL, root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let childPath = child.standardizedFileURL.resolvingSymlinksInPath().path
        if childPath == rootPath { return true }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return childPath.hasPrefix(prefix)
    }
}

// MARK: - 文件读写小工具

enum LumoFolderIO {
    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    static func stamp(_ date: Date) -> String { stampFormatter.string(from: date) }

    static func isSymlink(_ url: URL) -> Bool {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil { return true }
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        return values?.isSymbolicLink == true
    }

    static func read(_ url: URL) throws -> Data {
        try Data(contentsOf: url, options: .mappedIfSafe)
    }

    static func writeAtomic(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func humanSize(_ bytes: Int) -> String {
        if bytes <= 0 { return "0 B" }
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024)
    }

    /// root 内相对 url 的路径；不在 root 内返回 nil，等于 root 返回空串
    static func relativePath(of url: URL, root: URL) -> String? {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        if target == rootPath { return "" }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard target.hasPrefix(prefix) else { return nil }
        return String(target.dropFirst(prefix.count))
    }

    /// 把相对路径拼成 root 下的真实 URL；任何一段是符号链接、或结果越界都返回 nil
    static func safeURL(root: URL, relativePath: String) -> URL? {
        guard LumoFolderGuard.isSafeRelativePath(relativePath) else { return nil }
        let fm = FileManager.default
        var url = root
        for part in relativePath.split(separator: "/").map(String.init) {
            url = url.appendingPathComponent(part)
            if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil { return nil }
        }
        guard LumoFolderGuard.isInside(url, root: root) else { return nil }
        return url
    }

    /// 在 root 内部逐级创建目标文件的父目录；每一步都确认没有符号链接、没有越界
    static func ensureParent(of url: URL, inside root: URL) throws {
        guard LumoFolderGuard.isInside(url, root: root) else { throw LumoFolderError.unsafePath }
        let parent = url.deletingLastPathComponent()
        guard let rel = relativePath(of: parent, root: root) else { throw LumoFolderError.unsafePath }
        if rel.isEmpty { return }
        let fm = FileManager.default
        var cursor = root
        for part in rel.split(separator: "/").map(String.init) {
            guard LumoFolderGuard.isSafeRelativePath(part) else { throw LumoFolderError.unsafePath }
            cursor = cursor.appendingPathComponent(part)
            if (try? fm.destinationOfSymbolicLink(atPath: cursor.path)) != nil { throw LumoFolderError.unsafePath }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: cursor.path, isDirectory: &isDir) {
                if !isDir.boolValue { throw LumoFolderError.unsafePath }
            } else {
                try fm.createDirectory(at: cursor, withIntermediateDirectories: false)
            }
        }
    }

    /// 解析书签；解析失败时 stale 为 false（调用方据此判定需要重新选择）
    static func resolve(bookmark: Data) -> (url: URL?, stale: Bool) {
        var stale = false
        do {
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            return (url, stale)
        } catch {
            return (nil, false)
        }
    }

    /// 系统文件提供者（iCloud 云盘等）上的协作读：避免和 Files 的写入撞车
    static func coordinatedRead(_ url: URL) throws -> Data {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordError: NSError?
        var data: Data?
        var readError: Error?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { target in
            do { data = try Data(contentsOf: target, options: .mappedIfSafe) } catch { readError = error }
        }
        if let coordError { throw coordError }
        if let readError { throw readError }
        guard let data else { throw LumoFolderError.unavailable }
        return data
    }

    static func coordinatedWrite(_ data: Data, to url: URL) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordError: NSError?
        var writeError: Error?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { target in
            do { try data.write(to: target, options: .atomic) } catch { writeError = error }
        }
        if let coordError { throw coordError }
        if let writeError { throw writeError }
    }

    /// 清理文件名：只接受单段、非隐藏、无控制字符的名字
    static func sanitizedFileName(_ raw: String) -> String? {
        if raw.isEmpty || raw == "." || raw == ".." { return nil }
        if raw.hasPrefix(".") { return nil }
        if raw.contains("/") || raw.contains("\\") || raw.contains(":") { return nil }
        if raw.utf8.contains(0) { return nil }
        if raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return nil }
        if raw.count > 120 { return nil }
        return raw
    }

    /// 目录内不重名的目标 URL：重名时「名称 2.ext」「名称 3.ext」……
    static func uniqueURL(in directory: URL, fileName: String) -> URL {
        let fm = FileManager.default
        let ns = fileName as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        var index = 2
        while index < 1000 {
            let candidate = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            let url = directory.appendingPathComponent(candidate)
            if !fm.fileExists(atPath: url.path) { return url }
            index += 1
        }
        return directory.appendingPathComponent("\(fileName)-\(Int(Date().timeIntervalSince1970))")
    }

    /// 冲突副本的相对路径：在同一目录里加「（本机冲突副本 时间）」后缀
    static func conflictRelativePath(for relativePath: String, date: Date) -> String {
        let parts = relativePath.split(separator: "/").map(String.init)
        guard let last = parts.last else { return relativePath }
        let dir = parts.dropLast().joined(separator: "/")
        let ns = last as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        let stamp = LumoFolderIO.stamp(date)
        let name = ext.isEmpty ? "\(base)（本机冲突副本 \(stamp)）"
                               : "\(base)（本机冲突副本 \(stamp)）.\(ext)"
        return dir.isEmpty ? name : dir + "/" + name
    }
}

// MARK: - work/Shared

enum LumoSharedFolder {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// AI 的 fs_* 工具能管理的范围（Documents/work）
    static var workRoot: URL { documents.appendingPathComponent("work", isDirectory: true) }

    /// 所有会话共用的交换区
    static var directory: URL { workRoot.appendingPathComponent("Shared", isDirectory: true) }

    /// 确保 work/Shared 存在；不触碰 work 下的其它内容
    @discardableResult
    static func ensure() throws -> URL {
        if LumoFolderIO.isSymlink(workRoot) || LumoFolderIO.isSymlink(directory) {
            throw LumoFolderError.unsafePath
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

// MARK: - 目录列表

struct LumoSharedEntry: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let name: String
    let size: Int
    let modified: Date
}

struct LumoListing: Sendable {
    var entries: [LumoSharedEntry] = []
    var note: String = ""
}

enum LumoFolderListing {
    /// 只读列出目录里的普通文件（递归到 maxDepth 层，最多 limit 条），符号链接一律跳过并计数
    static func list(root: URL, maxDepth: Int = 3, limit: Int = LumoFolderLimits.maxListEntries) -> LumoListing {
        var out = LumoListing()
        if LumoFolderIO.isSymlink(root) {
            out.note = "所选位置是符号链接，已拒绝"
            return out
        }
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            out.note = "无法读取目录内容"
            return out
        }
        let rootDepth = root.standardizedFileURL.pathComponents.count
        var links = 0
        for case let item as URL in en {
            let values = try? item.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true { links += 1; continue }
            let depth = item.standardizedFileURL.pathComponents.count - rootDepth
            if values?.isDirectory == true {
                if depth >= maxDepth { en.skipDescendants() }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            guard let rel = LumoFolderIO.relativePath(of: item, root: root),
                  LumoFolderGuard.isSafeRelativePath(rel) else { continue }
            out.entries.append(LumoSharedEntry(path: rel, name: item.lastPathComponent,
                                               size: values?.fileSize ?? 0,
                                               modified: values?.contentModificationDate ?? Date.distantPast))
            if out.entries.count >= limit {
                out.note = "条目较多，只显示前 \(limit) 个"
                break
            }
        }
        out.entries.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        if links > 0 { out.note = "已忽略 \(links) 个符号链接" }
        return out
    }
}

// MARK: - 导入 work/Shared

struct LumoImportReport: Sendable {
    var imported: [String] = []
    var replaced: [String] = []
    var skipped: [String] = []
    var failed: [String] = []
    var bytes: Int = 0

    var summary: String {
        var parts: [String] = []
        if !imported.isEmpty { parts.append("导入 \(imported.count) 个") }
        if !replaced.isEmpty { parts.append("替换 \(replaced.count) 个") }
        if !skipped.isEmpty { parts.append("跳过 \(skipped.count) 个") }
        if !failed.isEmpty { parts.append("失败 \(failed.count) 个") }
        let head = parts.isEmpty ? "没有导入任何文件" : parts.joined(separator: "，")
        return "\(head)（共 \(LumoFolderIO.humanSize(bytes))）"
    }

    var details: [String] {
        var lines: [String] = []
        if !imported.isEmpty { lines.append("已导入：" + imported.joined(separator: "、")) }
        if !replaced.isEmpty { lines.append("已替换：" + replaced.joined(separator: "、")) }
        if !skipped.isEmpty { lines.append("跳过：" + skipped.joined(separator: "；")) }
        if !failed.isEmpty { lines.append("失败：" + failed.joined(separator: "；")) }
        return lines
    }
}

enum LumoFolderImport {
    /// 把系统选择器交来的文件（asCopy 已放进 App 临时目录）复制进 work/Shared。
    /// overwrite 为 false 时重名自动加序号，绝不覆盖已有文件；只接受普通文件，拒绝符号链接。
    static func run(urls: [URL], into directory: URL = LumoSharedFolder.directory, overwrite: Bool = false) -> LumoImportReport {
        var report = LumoImportReport()
        let fm = FileManager.default
        if LumoFolderIO.isSymlink(directory) {
            report.failed.append("共享目录异常（符号链接），已中止")
            return report
        }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            report.failed.append("无法创建共享目录：\(error.localizedDescription)")
            return report
        }
        var count = 0
        for url in urls {
            if count >= LumoFolderLimits.maxImportFiles {
                report.skipped.append("超过单次 \(LumoFolderLimits.maxImportFiles) 个文件的上限")
                break
            }
            let raw = url.lastPathComponent
            guard let name = LumoFolderIO.sanitizedFileName(raw) else {
                report.skipped.append("\(raw)：名称不符合导入规则（隐藏文件、非法字符或过长）")
                continue
            }
            if LumoFolderIO.isSymlink(url) {
                report.skipped.append("\(name)：符号链接不导入")
                continue
            }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values?.isRegularFile == true else {
                report.skipped.append("\(name)：不是普通文件，不导入")
                continue
            }
            var target = directory.appendingPathComponent(name)
            var replacing = false
            if fm.fileExists(atPath: target.path) {
                guard !LumoFolderIO.isSymlink(target) else {
                    report.skipped.append("\(name)：目标位置是符号链接，拒绝写入")
                    continue
                }
                if overwrite {
                    replacing = true
                } else {
                    target = LumoFolderIO.uniqueURL(in: directory, fileName: name)
                }
            }
            guard LumoFolderGuard.isInside(target, root: directory) else {
                report.skipped.append("\(name)：目标路径越界")
                continue
            }
            do {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                guard data.count <= LumoFolderLimits.maxImportFileSize else {
                    report.skipped.append("\(name)：超过单文件 \(LumoFolderIO.humanSize(LumoFolderLimits.maxImportFileSize)) 上限")
                    continue
                }
                guard report.bytes + data.count <= LumoFolderLimits.maxImportTotal else {
                    report.skipped.append("\(name)：超过单次 \(LumoFolderIO.humanSize(LumoFolderLimits.maxImportTotal)) 上限")
                    continue
                }
                try data.write(to: target, options: .atomic)
                report.bytes += data.count
                count += 1
                if replacing { report.replaced.append(target.lastPathComponent) }
                else { report.imported.append(target.lastPathComponent) }
            } catch {
                report.failed.append("\(name)：\(error.localizedDescription)")
            }
        }
        return report
    }
}


// MARK: - 授权书签与同步基线的持久化

struct LumoBookmarkRecord: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var bookmark: Data
    var addedAt: Date = Date()
    var lastOpenedAt: Date? = nil
}

struct LumoFolderRecords: Codable, Sendable {
    var mounts: [LumoBookmarkRecord] = []
    var cloud: LumoBookmarkRecord?
}

struct LumoSnapshot: Codable, Hashable, Sendable {
    var hash: String
    var syncedAt: Date
}

/// 云端同步基线：只记录「上次成功同步后两侧一致的哈希」，用来判断哪一侧改过
struct LumoCloudState: Codable, Sendable {
    var version: Int = 1
    var folderName: String = ""
    var entries: [String: LumoSnapshot] = [:]
    var lastSyncedAt: Date?
}

enum LumoFolderRecordsStore {
    /// Application Support/LumoFolderSync：只放书签与同步基线（本机私有、不进 iCloud 备份）
    static var directory: URL? {
        let fm = FileManager.default
        guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("LumoFolderSync", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var target = dir
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? target.setResourceValues(values)
            return dir
        } catch {
            return nil
        }
    }

    private static var recordsURL: URL? { directory?.appendingPathComponent("folders.json") }
    private static var stateURL: URL? { directory?.appendingPathComponent("cloud-state.json") }

    static func load() -> LumoFolderRecords {
        guard let url = recordsURL, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(LumoFolderRecords.self, from: data) else {
            return LumoFolderRecords()
        }
        return decoded
    }

    @discardableResult
    static func save(_ records: LumoFolderRecords) -> Bool {
        guard let url = recordsURL else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(records) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func loadState() -> LumoCloudState {
        guard let url = stateURL, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(LumoCloudState.self, from: data) else {
            return LumoCloudState()
        }
        return decoded
    }

    @discardableResult
    static func saveState(_ state: LumoCloudState) -> Bool {
        guard let url = stateURL else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func clearState() {
        if let url = stateURL { try? FileManager.default.removeItem(at: url) }
    }
}

// MARK: - 挂载 / 云端目录的探测结果

struct LumoMountProbe: Sendable {
    var url: URL?
    var stale: Bool = false
    var granted: Bool = false
    var readable: Bool = false
    var entryCount: Int = 0
    var message: String = ""
}

struct LumoCloudProbe: Sendable {
    var ok: Bool = false
    var bookmark: Data?
    var stale: Bool = false
    var message: String = ""
}

// MARK: - 系统文件夹授权与探测（全部是不触碰 SwiftUI 的静态函数，可放到后台线程）

enum LumoFolderOps {
    /// 用户刚在系统选择器里选中外部文件夹：当场开启 scope，确认可读后生成持久书签，然后立刻收回 scope
    static func captureBookmark(for url: URL) throws -> Data {
        if LumoFolderGuard.isInside(url, root: LumoSharedFolder.documents) { throw LumoFolderError.insideSandbox }
        if LumoFolderIO.isSymlink(url) { throw LumoFolderError.unsafePath }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard granted else { throw LumoFolderError.accessDenied }
        _ = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles])
        return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// 探测一个已保存的挂载：解析书签 → 临时开启 scope → 试读目录 → 立刻关闭 scope
    static func probeMount(bookmark: Data) -> LumoMountProbe {
        let resolved = LumoFolderIO.resolve(bookmark: bookmark)
        guard let url = resolved.url else {
            return LumoMountProbe(url: nil, stale: false, granted: false, readable: false, entryCount: 0,
                                  message: "授权已失效（文件夹可能被移动或删除），请重新选择")
        }
        if LumoFolderIO.isSymlink(url) {
            return LumoMountProbe(url: url, stale: resolved.stale, granted: false, readable: false, entryCount: 0,
                                  message: "该文件夹是符号链接，已拒绝")
        }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard granted else {
            return LumoMountProbe(url: url, stale: resolved.stale, granted: false, readable: false, entryCount: 0,
                                  message: "系统未授予访问权（授权可能已过期），请重新选择该文件夹")
        }
        do {
            let items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                   options: [.skipsHiddenFiles])
            let text = resolved.stale ? "授权已过期，但当前仍可读取；建议重新选择以续期" : "授权有效"
            return LumoMountProbe(url: url, stale: resolved.stale, granted: true, readable: true,
                                  entryCount: items.count, message: text)
        } catch {
            return LumoMountProbe(url: url, stale: resolved.stale, granted: true, readable: false, entryCount: 0,
                                  message: "无法读取目录：\(error.localizedDescription)")
        }
    }

    /// 书签过期但在当前 scope 内还可用时，换一张新书签
    static func refreshBookmark(for url: URL) -> Data? {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard granted else { return nil }
        return try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// 列出一个挂载里的文件（只读）
    static func listMount(bookmark: Data) -> LumoListing {
        let resolved = LumoFolderIO.resolve(bookmark: bookmark)
        guard let url = resolved.url else {
            var out = LumoListing()
            out.note = "授权已失效，请重新选择该文件夹"
            return out
        }
        if LumoFolderIO.isSymlink(url) {
            var out = LumoListing()
            out.note = "该文件夹是符号链接，已拒绝"
            return out
        }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard granted else {
            var out = LumoListing()
            out.note = "系统未授予访问权，请重新选择该文件夹"
            return out
        }
        return LumoFolderListing.list(root: url)
    }

    /// 用户选定了 iCloud 云盘里的专用文件夹：校验名字、位置、可读可写，写入标记文件并保存书签
    static func prepareCloudRoot(_ url: URL) -> LumoCloudProbe {
        let name = url.lastPathComponent
        guard name.lowercased() == LumoFolderGuard.cloudFolderName.lowercased() else {
            return LumoCloudProbe(ok: false, bookmark: nil, stale: false,
                                  message: "只能选择名为「\(LumoFolderGuard.cloudFolderName)」的专用文件夹：请先在「文件」App 的 iCloud 云盘里新建它，再回来选择。")
        }
        if LumoFolderGuard.isInside(url, root: LumoSharedFolder.documents) {
            return LumoCloudProbe(ok: false, bookmark: nil, stale: false,
                                  message: "不能选择 Minis 自己的目录，请选择 iCloud 云盘里的 \(LumoFolderGuard.cloudFolderName)。")
        }
        if LumoFolderIO.isSymlink(url) {
            return LumoCloudProbe(ok: false, bookmark: nil, stale: false, message: "该文件夹是符号链接，已拒绝。")
        }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard granted else {
            return LumoCloudProbe(ok: false, bookmark: nil, stale: false,
                                  message: "系统未授予该文件夹的访问权，请重新选择并在提示中允许。")
        }
        do {
            _ = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                            options: [.skipsHiddenFiles])
        } catch {
            return LumoCloudProbe(ok: false, bookmark: nil, stale: false, message: "无法读取该文件夹：\(error.localizedDescription)")
        }
        // 写入标记文件：确认可写，同时标明这是 Lumo 的专用同步目录（隐藏文件，不参与同步）
        let marker = url.appendingPathComponent(LumoFolderGuard.markerName)
        let payload = Data("{\"app\":\"lumo\",\"purpose\":\"restricted-two-way-sync\",\"version\":1}\n".utf8)
        do {
            try LumoFolderIO.coordinatedWrite(payload, to: marker)
        } catch {
            return LumoCloudProbe(ok: false, bookmark: nil, stale: false,
                                  message: "无法在所选文件夹写入标记（可能只读）：\(error.localizedDescription)")
        }
        do {
            let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            return LumoCloudProbe(ok: true, bookmark: data, stale: false,
                                  message: "已连接专用文件夹 \(name)：只会同步其中的文件，不会读取 iCloud 云盘的其它内容。")
        } catch {
            return LumoCloudProbe(ok: false, bookmark: nil, stale: false, message: "无法保存文件夹授权：\(error.localizedDescription)")
        }
    }

    /// 读取云端（文件提供者）上的一个文件：没下载到本机时先请求下载，本轮跳过
    static func readCloud(_ url: URL) throws -> Data {
        if let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw LumoFolderError.notDownloaded
        }
        return try LumoFolderIO.coordinatedRead(url)
    }

    static func writeCloud(_ data: Data, to url: URL) throws {
        try LumoFolderIO.coordinatedWrite(data, to: url)
    }

    /// iCloud 容器 entitlement 是否真的存在：没有就只能老老实实走「文件」提供者
    static func ubiquityContainerAvailable() -> Bool {
        FileManager.default.url(forUbiquityContainerIdentifier: nil) != nil
    }
}

// MARK: - 扫描一侧目录

struct LumoScannedFile: Hashable, Sendable {
    let path: String
    let size: Int
    let modified: Date
    let hash: String
}

struct LumoScanResult: Sendable {
    var files: [String: LumoScannedFile] = [:]
    var rejected: [String] = []
    var totalBytes: Int = 0
    var truncated: Bool = false
}

enum LumoFolderScanner {
    typealias Reader = (URL) throws -> Data

    /// 递归扫描一侧目录：只接受普通文件，跳过符号链接 / 隐藏文件 / 资源包，按体积与数量上限截断
    static func scan(root: URL,
                     maxFiles: Int = LumoFolderLimits.maxFiles,
                     maxFileSize: Int = LumoFolderLimits.maxFileSize,
                     maxTotalSize: Int = LumoFolderLimits.maxTotalSize,
                     maxDepth: Int = LumoFolderLimits.maxDepth,
                     nameCheck: (String) -> String? = { _ in nil },
                     reader: Reader = { try Data(contentsOf: $0, options: .mappedIfSafe) }) -> LumoScanResult {
        var result = LumoScanResult()
        if LumoFolderIO.isSymlink(root) {
            result.rejected.append("所选目录是符号链接，已拒绝")
            return result
        }
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey,
                                         .fileSizeKey, .contentModificationDateKey, .isPackageKey]
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            result.rejected.append("无法读取目录")
            return result
        }
        let rootDepth = root.standardizedFileURL.pathComponents.count
        var checked = 0
        for case let item as URL in en {
            checked += 1
            if checked > 4000 {
                result.truncated = true
                break
            }
            let name = item.lastPathComponent
            let values = try? item.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true {
                result.rejected.append("\(name)：符号链接，不同步")
                continue
            }
            let depth = item.standardizedFileURL.pathComponents.count - rootDepth
            if values?.isDirectory == true {
                if depth >= maxDepth { en.skipDescendants() }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            if values?.isPackage == true {
                result.rejected.append("\(name)：资源包不参与同步")
                continue
            }
            guard let rel = LumoFolderIO.relativePath(of: item, root: root),
                  LumoFolderGuard.isSafeRelativePath(rel) else {
                result.rejected.append("\(name)：路径越界，已拒绝")
                continue
            }
            if let reason = nameCheck(name) {
                result.rejected.append("\(rel)：\(reason)")
                continue
            }
            if result.files.count >= maxFiles {
                result.truncated = true
                break
            }
            let declared = values?.fileSize ?? 0
            if declared > maxFileSize {
                result.rejected.append("\(rel)：超过单文件 \(LumoFolderIO.humanSize(maxFileSize)) 上限")
                continue
            }
            if result.totalBytes + declared > maxTotalSize {
                result.rejected.append("\(rel)：超过单次同步总量 \(LumoFolderIO.humanSize(maxTotalSize)) 上限")
                continue
            }
            do {
                let data = try reader(item)
                guard data.count <= maxFileSize else {
                    result.rejected.append("\(rel)：超过单文件上限")
                    continue
                }
                guard result.totalBytes + data.count <= maxTotalSize else {
                    result.rejected.append("\(rel)：超过单次同步总量上限")
                    continue
                }
                result.files[rel] = LumoScannedFile(path: rel, size: data.count,
                                                    modified: values?.contentModificationDate ?? Date.distantPast,
                                                    hash: LumoFolderIO.digest(data))
                result.totalBytes += data.count
            } catch {
                result.rejected.append("\(rel)：\(error.localizedDescription)")
            }
        }
        return result
    }

    /// 本机一侧（work/Shared）：按同一套同步准入规则扫描
    static func scanLocalShared(root: URL) -> LumoScanResult {
        scan(root: root,
             nameCheck: { LumoFolderGuard.cloudRejection(for: $0) },
             reader: { try LumoFolderIO.read($0) })
    }

    /// 云端一侧（iCloud 云盘专用文件夹）：协作读，未下载的文件先请求下载并记入拒绝说明
    static func scanCloud(root: URL) -> LumoScanResult {
        scan(root: root,
             nameCheck: { LumoFolderGuard.cloudRejection(for: $0) },
             reader: { try LumoFolderOps.readCloud($0) })
    }
}


// MARK: - 冲突策略

/// 「两侧都改过」时的处理方式；每种策略都必须在预览里先看清楚才会执行。
enum LumoConflictPolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    case keepBoth
    case newerWins
    case localWins
    case remoteWins
    case skip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keepBoth: return "保留两者"
        case .newerWins: return "较新者胜"
        case .localWins: return "以本机为准"
        case .remoteWins: return "以云端为准"
        case .skip: return "本轮跳过"
        }
    }

    var detail: String {
        switch self {
        case .keepBoth:
            return "云端原件保留原名；本机内容另存为「…（本机冲突副本 时间）」并上传到专用文件夹，两份内容都不丢。"
        case .newerWins:
            return "比较两侧修改时间，较新的一份覆盖另一侧。"
        case .localWins:
            return "本机内容上传并覆盖云端同名文件。"
        case .remoteWins:
            return "云端内容下载并覆盖本机同名文件。"
        case .skip:
            return "冲突文件本轮不改动任何一侧，等你自己处理后再同步。"
        }
    }
}

// MARK: - 预览计划

enum LumoPlanAction: String, Sendable {
    case keepBoth
    case upload
    case download
    case skipConflict
    case upToDate

    var isPending: Bool {
        self == .upload || self == .download || self == .keepBoth
    }

    var order: Int {
        switch self {
        case .keepBoth: return 0
        case .upload: return 1
        case .download: return 2
        case .skipConflict: return 3
        case .upToDate: return 4
        }
    }

    var title: String {
        switch self {
        case .keepBoth: return "冲突·保留两者"
        case .upload: return "上传到云端"
        case .download: return "下载到本机"
        case .skipConflict: return "冲突·本轮跳过"
        case .upToDate: return "已一致"
        }
    }

    var symbol: String {
        switch self {
        case .keepBoth: return "arrow.triangle.branch"
        case .upload: return "arrow.up.circle.fill"
        case .download: return "arrow.down.circle.fill"
        case .skipConflict: return "pause.circle"
        case .upToDate: return "checkmark.circle"
        }
    }
}

struct LumoPlanItem: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    var action: LumoPlanAction
    var note: String
    var isConflict: Bool
    var winner: String?
    var localHash: String?
    var remoteHash: String?
    var localSize: Int
    var remoteSize: Int
    var localModified: Date?
    var remoteModified: Date?

    var sizeText: String {
        switch action {
        case .upload, .keepBoth: return "本机 \(LumoFolderIO.humanSize(localSize))"
        case .download: return "云端 \(LumoFolderIO.humanSize(remoteSize))"
        case .skipConflict: return "本机 \(LumoFolderIO.humanSize(localSize)) · 云端 \(LumoFolderIO.humanSize(remoteSize))"
        case .upToDate: return LumoFolderIO.humanSize(localSize)
        }
    }
}

struct LumoPlan: Sendable {
    var items: [LumoPlanItem] = []
    var rejected: [String] = []
    var localCount: Int = 0
    var remoteCount: Int = 0
    var localBytes: Int = 0
    var remoteBytes: Int = 0
    var policy: LumoConflictPolicy = .keepBoth
    var createdAt: Date = Date()
    var truncated: Bool = false

    var pendingItems: [LumoPlanItem] { items.filter { $0.action.isPending } }
    var pendingIDs: Set<String> { Set(pendingItems.map { $0.path }) }
    var pendingCount: Int { pendingItems.count }
    var conflictCount: Int { items.filter { $0.isConflict }.count }
    var upToDateCount: Int { items.filter { $0.action == .upToDate }.count }
    var uploadBytes: Int {
        pendingItems.filter { $0.action == .upload || $0.action == .keepBoth }.reduce(0) { $0 + $1.localSize }
    }
    var downloadBytes: Int {
        pendingItems.filter { $0.action == .download || $0.action == .keepBoth }.reduce(0) { $0 + $1.remoteSize }
    }

    var headline: String {
        if pendingCount == 0 && rejected.isEmpty { return "两侧已经一致，没有需要同步的内容" }
        if pendingCount == 0 { return "没有可执行的同步项；有 \(rejected.count) 项被规则跳过" }
        return "待同步 \(pendingCount) 项：上传 \(LumoFolderIO.humanSize(uploadBytes))，下载 \(LumoFolderIO.humanSize(downloadBytes))"
    }
}

// MARK: - 计划与执行

struct LumoApplyOutcome: Sendable {
    var uploaded = 0
    var downloaded = 0
    var keptBoth = 0
    var skipped = 0
    var failed = 0
    var uploadedBytes = 0
    var downloadedBytes = 0
    /// 同步结束后的新基线（相对路径 → 两侧一致的 SHA-256）
    var entries: [String: String] = [:]
    var log: [String] = []

    var summary: String {
        var parts: [String] = []
        if uploaded > 0 { parts.append("上传 \(uploaded) 个（\(LumoFolderIO.humanSize(uploadedBytes))）") }
        if downloaded > 0 { parts.append("下载 \(downloaded) 个（\(LumoFolderIO.humanSize(downloadedBytes))）") }
        if keptBoth > 0 { parts.append("保留两者 \(keptBoth) 个") }
        if skipped > 0 { parts.append("跳过 \(skipped) 个") }
        if failed > 0 { parts.append("失败 \(failed) 个") }
        return parts.isEmpty ? "本次没有写入任何文件" : parts.joined(separator: "，")
    }
}

enum LumoFolderSyncEngine {
    typealias Reader = (URL) throws -> Data
    typealias Writer = (Data, URL) throws -> Void

    /// 对比两侧扫描结果与基线，生成逐条可预览的计划。从不产生「删除」动作。
    static func makePlan(local: LumoScanResult,
                         remote: LumoScanResult,
                         base: [String: LumoSnapshot],
                         policy: LumoConflictPolicy,
                         now: Date = Date()) -> LumoPlan {
        var plan = LumoPlan()
        plan.policy = policy
        plan.createdAt = now
        plan.localCount = local.files.count
        plan.remoteCount = remote.files.count
        plan.localBytes = local.totalBytes
        plan.remoteBytes = remote.totalBytes
        plan.truncated = local.truncated || remote.truncated

        var rejected: [String] = []
        rejected.append(contentsOf: local.rejected.map { "本机 · \($0)" })
        rejected.append(contentsOf: remote.rejected.map { "云端 · \($0)" })
        plan.rejected = Array(rejected.prefix(40))

        let paths = Set(local.files.keys).union(remote.files.keys).sorted()
        var items: [LumoPlanItem] = []
        for path in paths {
            let l = local.files[path]
            let r = remote.files[path]
            let baseHash = base[path]?.hash
            var action: LumoPlanAction = .upToDate
            var note = ""
            var conflict = false
            var winner: String?
            if let l, let r {
                if l.hash == r.hash {
                    action = .upToDate
                    note = "两侧内容一致"
                } else if let baseHash, l.hash == baseHash {
                    action = .download
                    note = "云端有更新，下载到本机"
                } else if let baseHash, r.hash == baseHash {
                    action = .upload
                    note = "本机有更新，上传到云端"
                } else {
                    conflict = true
                    switch policy {
                    case .localWins:
                        action = .upload
                        winner = "本机"
                        note = "两侧都改过（冲突）：按「以本机为准」上传并覆盖云端"
                    case .remoteWins:
                        action = .download
                        winner = "云端"
                        note = "两侧都改过（冲突）：按「以云端为准」下载并覆盖本机"
                    case .newerWins:
                        if l.modified >= r.modified {
                            action = .upload
                            winner = "本机"
                            note = "两侧都改过（冲突）：本机修改时间较新，上传"
                        } else {
                            action = .download
                            winner = "云端"
                            note = "两侧都改过（冲突）：云端修改时间较新，下载"
                        }
                    case .keepBoth:
                        action = .keepBoth
                        winner = "两者"
                        note = "两侧都改过（冲突）：本机内容另存冲突副本并上传，云端原件下载到本机"
                    case .skip:
                        action = .skipConflict
                        note = "两侧都改过（冲突）：按「本轮跳过」保留现状"
                    }
                }
            } else if let l {
                action = .upload
                if let baseHash, baseHash == l.hash {
                    note = "云端缺少这个文件：从本机补回（不传播删除）"
                } else {
                    note = "本机有、云端没有：上传"
                }
            } else if let r {
                action = .download
                if let baseHash, baseHash == r.hash {
                    note = "本机缺少这个文件：从云端补回（不传播删除）"
                } else {
                    note = "云端有、本机没有：下载"
                }
            } else {
                continue
            }
            items.append(LumoPlanItem(path: path, action: action, note: note, isConflict: conflict,
                                      winner: winner, localHash: l?.hash, remoteHash: r?.hash,
                                      localSize: l?.size ?? 0, remoteSize: r?.size ?? 0,
                                      localModified: l?.modified, remoteModified: r?.modified))
        }
        items.sort { a, b in
            if a.action.order != b.action.order { return a.action.order < b.action.order }
            return a.path.localizedStandardCompare(b.path) == .orderedAscending
        }
        plan.items = items
        return plan
    }

    /// 执行计划里被选中的条目。每条都会重新校验哈希：预览后内容有变化就跳过，绝不写入过期内容。
    static func apply(plan: LumoPlan,
                      items: [LumoPlanItem],
                      localRoot: URL,
                      remoteRoot: URL,
                      base: [String: LumoSnapshot],
                      now: Date = Date(),
                      localReader: @escaping Reader = { try Data(contentsOf: $0, options: .mappedIfSafe) },
                      localWriter: @escaping Writer = { try $0.write(to: $1, options: .atomic) },
                      remoteReader: @escaping Reader = { try Data(contentsOf: $0, options: .mappedIfSafe) },
                      remoteWriter: @escaping Writer = { try $0.write(to: $1, options: .atomic) }) -> LumoApplyOutcome {
        var outcome = LumoApplyOutcome()
        var next: [String: String] = [:]
        for item in plan.items {
            switch item.action {
            case .upToDate:
                if let hash = item.localHash { next[item.path] = hash }
            case .skipConflict, .upload, .download, .keepBoth:
                if let old = base[item.path]?.hash { next[item.path] = old }
            }
        }
        for item in items {
            let path = item.path
            guard item.action.isPending else { continue }
            guard LumoFolderGuard.isSafeRelativePath(path),
                  let localURL = LumoFolderIO.safeURL(root: localRoot, relativePath: path),
                  let remoteURL = LumoFolderIO.safeURL(root: remoteRoot, relativePath: path) else {
                outcome.failed += 1
                outcome.log.append("\(path)：路径越界或经过符号链接，已拒绝")
                continue
            }
            if LumoFolderIO.isSymlink(localURL) || LumoFolderIO.isSymlink(remoteURL) {
                outcome.failed += 1
                outcome.log.append("\(path)：检测到符号链接，已拒绝")
                continue
            }
            do {
                switch item.action {
                case .upload:
                    guard let expected = item.localHash else { continue }
                    let data = try localReader(localURL)
                    let digest = LumoFolderIO.digest(data)
                    guard digest == expected else {
                        outcome.skipped += 1
                        outcome.log.append("\(path)：预览后本机文件已变化，已跳过，请重新预览")
                        continue
                    }
                    try LumoFolderIO.ensureParent(of: remoteURL, inside: remoteRoot)
                    try remoteWriter(data, remoteURL)
                    outcome.uploaded += 1
                    outcome.uploadedBytes += data.count
                    next[path] = digest
                case .download:
                    guard let expected = item.remoteHash else { continue }
                    let data = try remoteReader(remoteURL)
                    let digest = LumoFolderIO.digest(data)
                    guard digest == expected else {
                        outcome.skipped += 1
                        outcome.log.append("\(path)：预览后云端文件已变化，已跳过，请重新预览")
                        continue
                    }
                    try LumoFolderIO.ensureParent(of: localURL, inside: localRoot)
                    try localWriter(data, localURL)
                    outcome.downloaded += 1
                    outcome.downloadedBytes += data.count
                    next[path] = digest
                case .keepBoth:
                    guard let localHash = item.localHash, let remoteHash = item.remoteHash else { continue }
                    let localData = try localReader(localURL)
                    guard LumoFolderIO.digest(localData) == localHash else {
                        outcome.skipped += 1
                        outcome.log.append("\(path)：预览后本机文件已变化，已跳过，请重新预览")
                        continue
                    }
                    let remoteData = try remoteReader(remoteURL)
                    guard LumoFolderIO.digest(remoteData) == remoteHash else {
                        outcome.skipped += 1
                        outcome.log.append("\(path)：预览后云端文件已变化，已跳过，请重新预览")
                        continue
                    }
                    let copyPath = LumoFolderIO.conflictRelativePath(for: path, date: now)
                    guard let localCopy = LumoFolderIO.safeURL(root: localRoot, relativePath: copyPath),
                          let remoteCopy = LumoFolderIO.safeURL(root: remoteRoot, relativePath: copyPath) else {
                        throw LumoFolderError.unsafePath
                    }
                    try LumoFolderIO.ensureParent(of: localCopy, inside: localRoot)
                    try localWriter(localData, localCopy)
                    try LumoFolderIO.ensureParent(of: remoteCopy, inside: remoteRoot)
                    try remoteWriter(localData, remoteCopy)
                    try localWriter(remoteData, localURL)
                    outcome.keptBoth += 1
                    next[path] = remoteHash
                    next[copyPath] = localHash
                    outcome.log.append("\(path)：已保留两者；本机内容另存为「\(copyPath)」并已上传")
                default:
                    continue
                }
            } catch {
                outcome.failed += 1
                outcome.log.append("\(path)：\(error.localizedDescription)")
            }
        }
        outcome.entries = next
        return outcome
    }

    /// iCloud 一栏的实际执行入口：云端读写全部走 NSFileCoordinator，本机读写走 work/Shared
    static func runCloud(plan: LumoPlan,
                         selected: Set<String>,
                         localRoot: URL,
                         remoteRoot: URL,
                         base: [String: LumoSnapshot],
                         now: Date = Date()) -> LumoApplyOutcome {
        let items = plan.items.filter { selected.contains($0.path) && $0.action.isPending }
        return apply(plan: plan, items: items, localRoot: localRoot, remoteRoot: remoteRoot, base: base, now: now,
                     remoteReader: { try LumoFolderOps.readCloud($0) },
                     remoteWriter: { try LumoFolderOps.writeCloud($0, to: $1) })
    }
}


// MARK: - 界面用的挂载状态

/// 一个挂载（或 iCloud 专用文件夹）在界面上的状态
struct LumoMountState: Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var url: URL?
    var available: Bool
    var needsReselect: Bool
    var stale: Bool
    var entryCount: Int
    var addedAt: Date
    var message: String
}

struct LumoCaptureResult: Sendable {
    var bookmark: Data?
    var entryCount: Int = 0
    var message: String = ""
}

extension LumoApplyOutcome {
    /// 界面里最多展示的日志行
    var previewLog: [String] { Array(log.prefix(12)) }
}

extension LumoFolderOps {
    /// 用户刚选好一个外部文件夹：生成书签并当场验证可用
    static func captureMount(_ url: URL) -> LumoCaptureResult {
        do {
            let bookmark = try captureBookmark(for: url)
            let probe = probeMount(bookmark: bookmark)
            guard probe.granted, probe.readable else {
                return LumoCaptureResult(bookmark: nil, entryCount: 0, message: probe.message)
            }
            return LumoCaptureResult(bookmark: bookmark, entryCount: probe.entryCount, message: "已挂载")
        } catch {
            let text = (error as? LumoFolderError)?.errorDescription ?? error.localizedDescription
            return LumoCaptureResult(bookmark: nil, entryCount: 0, message: text)
        }
    }

    /// 检查一条书签记录：可用则给出状态，过期则顺手续期（新书签由调用方写回）
    static func checkMount(_ record: LumoBookmarkRecord) -> (state: LumoMountState, renewed: Data?) {
        let probe = probeMount(bookmark: record.bookmark)
        let usable = probe.granted && probe.readable
        var renewed: Data? = nil
        var message = probe.message
        if usable {
            if probe.stale {
                renewed = renewedBookmark(bookmark: record.bookmark)
                message = renewed == nil ? "授权已过期，请重新选择以续期" : "授权已过期，已自动续期"
            } else {
                message = "授权有效 · \(probe.entryCount) 项"
            }
        }
        let state = LumoMountState(id: record.id, name: record.name, url: probe.url,
                                   available: usable, needsReselect: !usable, stale: probe.stale,
                                   entryCount: probe.entryCount, addedAt: record.addedAt, message: message)
        return (state, renewed)
    }

    /// 书签过期时，在当前授权仍可读的前提下换一张新书签
    static func renewedBookmark(bookmark: Data) -> Data? {
        let resolved = LumoFolderIO.resolve(bookmark: bookmark)
        guard let url = resolved.url else { return nil }
        return refreshBookmark(for: url)
    }
}
