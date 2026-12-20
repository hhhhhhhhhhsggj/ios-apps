import Foundation

// MARK: - 版本记录模型

/// 插件（单个 .json 文件）与技能（一个目录）共用同一套版本快照格式。
/// 边界：只在本 App 自己的 Documents 里落盘；不会自动删除旧版本，删除/回滚都必须由用户点。
enum RevisionKind: String, Codable {
    case plugin
    case skill

    var title: String {
        switch self {
        case .plugin: return "插件"
        case .skill: return "技能"
        }
    }
}

struct RevisionEntry: Codable, Identifiable, Hashable {
    var id: String
    var kind: RevisionKind
    /// 插件：文件名（如 weather.json）；技能：技能目录名
    var target: String
    /// 版本号或用户可读的标签
    var label: String
    /// 为什么记录的：覆盖前 / 删除前 / 改开关前 / 回滚前 / 清理空草稿前
    var reason: String
    var savedAt: Date
    var fileCount: Int
    var byteCount: Int
    /// 诚实备注：未收录的文件、上限截断等
    var note: String
    /// 快照目录名（root/<kind>/<target>/<folder>）
    var folder: String
}

/// 一次快照的内容
struct RevisionPayload {
    var entry: RevisionEntry
    var files: [String: Data]
}

// MARK: - 目录收集（技能是目录，插件是单文件）

enum RevisionFiles {
    /// 收集目录下的普通文件（跳过符号链接、隐藏文件与超限文件），返回相对路径 → 内容。
    static func collect(from directory: URL,
                        maxBytesPerFile: Int,
                        maxFiles: Int) -> (files: [String: Data], note: String) {
        let fm = FileManager.default
        let base = directory.standardizedFileURL
        var files: [String: Data] = [:]
        var skipped: [String] = []
        var tooBig = 0
        var tooMany = 0

        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let en = fm.enumerator(at: base, includingPropertiesForKeys: keys,
                                     options: [.skipsHiddenFiles]) else {
            return ([:], "读不到目录 \(directory.lastPathComponent)")
        }
        for case let url as URL in en {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true {
                skipped.append(url.lastPathComponent + "（符号链接）")
                en.skipDescendants()
                continue
            }
            guard values?.isRegularFile == true else { continue }
            let rel = relativePath(of: url, under: base)
            guard !rel.isEmpty else { continue }
            guard files.count < maxFiles else { tooMany += 1; continue }
            if let size = values?.fileSize, size > maxBytesPerFile {
                tooBig += 1
                continue
            }
            guard let data = try? Data(contentsOf: url) else {
                skipped.append(rel + "（读不到）")
                continue
            }
            guard data.count <= maxBytesPerFile else { tooBig += 1; continue }
            files[rel] = data
        }

        var notes: [String] = []
        if !skipped.isEmpty {
            notes.append("跳过 " + skipped.prefix(4).joined(separator: "、")
                         + (skipped.count > 4 ? " 等 \(skipped.count) 项" : ""))
        }
        if tooBig > 0 { notes.append("\(tooBig) 个文件超过单文件上限 \(maxBytesPerFile) 字节，未收录") }
        if tooMany > 0 { notes.append("超过 \(maxFiles) 个文件的部分未收录") }
        return (files, notes.joined(separator: "；"))
    }

    static func relativePath(of url: URL, under base: URL) -> String {
        let dir = base.path.hasSuffix("/") ? base.path : base.path + "/"
        let p = url.standardizedFileURL.path
        guard p.hasPrefix(dir) else { return "" }
        return String(p.dropFirst(dir.count))
    }

    /// 相对路径必须留在目标目录内：不能绝对、不能有 ..、不能有空段。
    static func isSafeRelative(_ rel: String) -> Bool {
        guard !rel.isEmpty, !rel.hasPrefix("/"), !rel.contains("\0") else { return false }
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        for p in parts {
            if p.isEmpty || p == "." || p == ".." { return false }
        }
        return true
    }
}

// MARK: - 版本库

/// 纯文件系统实现，不依赖 SwiftUI / App 单例，可独立编译测试。
final class RevisionStore {
    let root: URL
    let maxBytesPerFile: Int
    let maxFilesPerSnapshot: Int

    init(root: URL, maxBytesPerFile: Int = 2_000_000, maxFilesPerSnapshot: Int = 200) {
        self.root = root
        self.maxBytesPerFile = maxBytesPerFile
        self.maxFilesPerSnapshot = maxFilesPerSnapshot
    }

    /// 目标名直接当目录名用，必须去掉路径分隔符与上跳。
    static func safeTarget(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var out = ""
        for ch in trimmed {
            if ch == "/" || ch == "\\" || ch == ":" || ch == "\0" { out.append("_") } else { out.append(ch) }
        }
        while out.contains("..") { out = out.replacingOccurrences(of: "..", with: "_") }
        if out.isEmpty || out == "." { out = "unknown" }
        if out.count > 90 { out = String(out.prefix(90)) }
        return out
    }

    private func targetDir(_ kind: RevisionKind, _ target: String) -> URL {
        root.appendingPathComponent(kind.rawValue, isDirectory: true)
            .appendingPathComponent(Self.safeTarget(target), isDirectory: true)
    }

    func dirURL(_ entry: RevisionEntry) -> URL {
        targetDir(entry.kind, entry.target).appendingPathComponent(entry.folder, isDirectory: true)
    }

    // MARK: 写入

    @discardableResult
    func snapshot(kind: RevisionKind, target: String, files: [String: Data],
                  label: String, reason: String, note: String = "",
                  date: Date = Date()) throws -> RevisionEntry {
        let fm = FileManager.default
        let id = UUID().uuidString
        let stamp = Int(date.timeIntervalSince1970 * 1000)
        let folder = "\(stamp)-\(id.prefix(8))"
        let dir = targetDir(kind, target).appendingPathComponent(folder, isDirectory: true)
        let filesDir = dir.appendingPathComponent("files", isDirectory: true)
        try fm.createDirectory(at: filesDir, withIntermediateDirectories: true)

        var kept = 0
        var bytes = 0
        var dropped: [String] = []
        for key in files.keys.sorted() {
            guard let data = files[key] else { continue }
            guard RevisionFiles.isSafeRelative(key) else { dropped.append(key); continue }
            guard data.count <= maxBytesPerFile else { dropped.append(key); continue }
            guard kept < maxFilesPerSnapshot else { dropped.append(key); continue }
            let url = filesDir.appendingPathComponent(key)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            kept += 1
            bytes += data.count
        }
        guard kept > 0 else {
            try? fm.removeItem(at: dir)
            throw NSError(domain: "revision", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "没有可记录的内容（全部超限或路径不安全）"])
        }

        var fullNote = note
        if !dropped.isEmpty {
            let d = "未收录 \(dropped.count) 个文件（超限或路径不安全）："
                + dropped.prefix(4).joined(separator: "、")
            fullNote = fullNote.isEmpty ? d : fullNote + "；" + d
        }

        let entry = RevisionEntry(id: id, kind: kind, target: target, label: label,
                                  reason: reason, savedAt: date, fileCount: kept,
                                  byteCount: bytes, note: fullNote, folder: folder)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(entry).write(to: dir.appendingPathComponent("meta.json"), options: .atomic)
        return entry
    }

    // MARK: 查询

    private func readEntry(at dir: URL) -> RevisionEntry? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("meta.json")) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(RevisionEntry.self, from: d)
    }

    func history(kind: RevisionKind, target: String) -> [RevisionEntry] {
        let base = targetDir(kind, target)
        let subs = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        let out = subs.compactMap { readEntry(at: $0) }
        return out.sorted { $0.savedAt > $1.savedAt }
    }

    /// 全部记录（新的在前）。用于「磁盘占用 / 清理旧版本」这类需要用户决定的操作。
    func allEntries(kind: RevisionKind? = nil) -> [RevisionEntry] {
        let fm = FileManager.default
        let kinds: [RevisionKind] = kind.map { [$0] } ?? [.plugin, .skill]
        var out: [RevisionEntry] = []
        for k in kinds {
            let base = root.appendingPathComponent(k.rawValue, isDirectory: true)
            let targets = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
            for t in targets {
                let subs = (try? fm.contentsOfDirectory(at: t, includingPropertiesForKeys: nil)) ?? []
                for d in subs {
                    if let e = readEntry(at: d) { out.append(e) }
                }
            }
        }
        return out.sorted { $0.savedAt > $1.savedAt }
    }

    func totalBytes(kind: RevisionKind? = nil) -> Int {
        allEntries(kind: kind).reduce(0) { $0 + $1.byteCount }
    }

    // MARK: 读取 / 还原

    /// 取出快照里的文件内容。快照损坏或文件缺失就抛错——不静默返回空内容（避免用空内容覆盖现网文件）。
    func payload(for entry: RevisionEntry) throws -> RevisionPayload {
        let fm = FileManager.default
        let dir = dirURL(entry)
        let filesDir = dir.appendingPathComponent("files", isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: filesDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw NSError(domain: "revision", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "快照文件已丢失：\(entry.folder)"])
        }
        guard let meta = readEntry(at: dir), meta.id == entry.id else {
            throw NSError(domain: "revision", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "快照 meta.json 缺失或与记录不符"])
        }
        var files: [String: Data] = [:]
        guard let en = fm.enumerator(at: filesDir, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw NSError(domain: "revision", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "读不到快照目录"])
        }
        for case let url as URL in en {
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard v?.isRegularFile == true else { continue }
            let rel = RevisionFiles.relativePath(of: url, under: filesDir)
            guard RevisionFiles.isSafeRelative(rel) else { continue }
            files[rel] = try Data(contentsOf: url)
        }
        guard files.count == entry.fileCount else {
            throw NSError(domain: "revision", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "快照内容不完整：应收录 \(entry.fileCount) 个文件，实际 \(files.count) 个"])
        }
        return RevisionPayload(entry: entry, files: files)
    }

    // MARK: 删除（只允许用户显式调用）

    @discardableResult
    func discard(_ entry: RevisionEntry) -> Bool {
        let dir = dirURL(entry)
        guard FileManager.default.fileExists(atPath: dir.path) else { return false }
        do { try FileManager.default.removeItem(at: dir); return true } catch { return false }
    }
}
