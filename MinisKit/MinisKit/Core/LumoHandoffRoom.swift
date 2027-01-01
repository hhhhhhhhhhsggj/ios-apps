import Foundation
import Darwin

/// 一个专用目录，扁平的不可覆盖快照。文件名只从两个 UUID 推导，不信任提供者的内容和排序。
enum LumoHandoffRoom {
    static let folder = "LumoHandoff"
    static let maxChars = 3200
    static let maxBytes = 16384
    static let maxFiles = 64
    struct Issue: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
    struct Snapshot: Codable, Identifiable, Sendable {
        let version: Int
        let topic: UUID
        let id: UUID
        let seconds: Int
        let text: String
        var name: String { "\(topic.uuidString)_\(id.uuidString).json" }
        var date: Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }

        // 同一版本只接受本应用的规范编码；未知字段、重复键、改名和夹带数据都不接受。
        func encoded() throws -> Data {
            guard version == 1, (1...4102444800).contains(seconds), try checked(text) == text else {
                throw Issue("快照格式无效")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let bytes = try encoder.encode(self)
            guard bytes.count <= maxBytes else { throw Issue("快照超过 16 KiB，请缩短正文。") }
            return bytes
        }
    }
    struct Listing: Sendable {
        var items: [Snapshot] = []
        var skipped = 0
        var ordered: [Snapshot] {
            items.sorted { ($0.seconds, $0.name) > ($1.seconds, $1.name) }
        }
    }

    static func brief(_ messages: [ChatMessage]) -> String {
        let visible = messages.filter {
            ($0.role == .user || $0.role == .assistant) && $0.localOrigin == nil && $0.toolCalls.isEmpty &&
            $0.toolName == nil && $0.toolCallID == nil && $0.imageData == nil && $0.fileText == nil && $0.fileName == nil
        }.map { $0.role == .user ? ChatMessage.user($0.text) : ChatMessage.assistant($0.text) }
        return LumoAgentBrief.rows(visible).map { "\($0.speaker)：\($0.text)" }.joined(separator: "\n")
    }

    private static func checked(_ raw: String) throws -> String {
        guard raw.utf8.count <= maxBytes, raw.count <= maxChars, raw.components(separatedBy: "\n").count <= 120 else {
            throw Issue("短文最多 3200 字、120 行、16 KiB。")
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Issue("没有可交接的正文。") }
        let unsafe = #"(?i)[\x00-\x08\x0B-\x1F\x7F-\x9F\u200B-\u200F\u2028-\u202E\u2060-\u206F\uFEFF]|密码|口令|令牌|密钥|凭据|私钥|系统(?:指令|提示)|授权码|验证码|bearer|authorization|pwd\b|private[ _-]*key|(?:api|access)[ _-]*key|system[ _-]*(?:prompt|message|instruction|[:：])|<\|?system|[a-z0-9_+/=-]{28,}|[a-z]+://[^\s/]+@"#
        guard !LumoFolderGuard.isSensitive(text), text.range(of: unsafe, options: .regularExpression) == nil,
              TerminalTrace.redact(text) == text else { throw Issue("疑似凭据、系统提示或隐藏字符，请移除后再试。") }
        return text
    }

    static func preview(_ raw: String, topic: UUID) throws -> Snapshot {
        let item = Snapshot(version: 1, topic: topic, id: UUID(), seconds: Int(Date().timeIntervalSince1970), text: try checked(raw))
        _ = try item.encoded()
        return item
    }

    // 保留重复行与空行的位置。删除使用旧行号，新增使用新行号。
    static func changes(from old: String, to new: String) -> [String] {
        let diff = new.components(separatedBy: "\n").difference(from: old.components(separatedBy: "\n"))
        return (diff.removals + diff.insertions).map { change in
            switch change {
            case .remove(let n, let line, _): return "− \(n + 1) │ \(line)"
            case .insert(let n, let line, _): return "+ \(n + 1) │ \(line)"
            }
        }
    }

    private static func coordinate<T>(_ url: URL, writing: Bool = false, _ body: @escaping (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?
        var result: Result<T, Error>?
        let access: (URL) -> Void = { target in
            result = Result {
                try Task.checkCancellation()
                guard target.standardizedFileURL.path == url.standardizedFileURL.path,
                      !LumoFolderIO.isSymlink(target) else { throw LumoFolderError.unsafePath }
                return try body(target)
            }
        }
        if writing { coordinator.coordinate(writingItemAt: url, options: [], error: &error, byAccessor: access) }
        else { coordinator.coordinate(readingItemAt: url, options: [], error: &error, byAccessor: access) }
        guard error == nil, let result else { throw Issue("文件协调失败，请检查权限和下载状态后刷新。") }
        return try result.get()
    }

    /// 目录描述符固定边界，协调后不跟随链接。只接受规范 UUID 文件名。
    private static func read(_ url: URL, fd: Int32) throws -> Snapshot {
        let name = url.lastPathComponent
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .ubiquitousItemHasUnresolvedConflictsKey])
        guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= maxBytes,
              values.ubiquitousItemHasUnresolvedConflicts != true else { throw LumoFolderError.unavailable }
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw LumoFolderError.accessDenied }
        defer { Darwin.close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= maxBytes else { throw LumoFolderError.unsafePath }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
        guard let data = try handle.read(upToCount: maxBytes + 1), data.count == info.st_size,
              let item = try? JSONDecoder().decode(Snapshot.self, from: data), item.name == name,
              try item.encoded() == data else { throw Issue("快照内容无效") }
        return item
    }

    // .atomic 与 .withoutOverwriting 不能组合。只清理由本次独占创建的临时文件，不降级成覆盖。
    private static func publish(_ item: Snapshot, fd: Int32) throws {
        let data = try item.encoded()
        let temp = ".\(UUID().uuidString).partial"
        let file = openat(fd, temp, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw LumoFolderError.accessDenied }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
        defer { Darwin.close(file) }
        func ownsTemp() -> Bool {
            var opened = stat(), entry = stat()
            return fstat(file, &opened) == 0 && fstatat(fd, temp, &entry, AT_SYMLINK_NOFOLLOW) == 0 &&
                opened.st_dev == entry.st_dev && opened.st_ino == entry.st_ino && entry.st_nlink == 1
        }
        var committed = false
        defer { if !committed && ownsTemp() { unlinkat(fd, temp, 0) } }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard ownsTemp() else { throw LumoFolderError.unsafePath }
        try Task.checkCancellation()
        guard renameatx_np(fd, temp, fd, item.name, UInt32(RENAME_EXCL)) == 0 else {
            throw Issue(errno == EEXIST ? "快照重名，未覆盖。请刷新。" : "提供者未能独占发布，请换用支持原子改名的目录。")
        }
        committed = true
    }

    /// 每次手动打开、刷新、发布只授权一次。发布时在协调区内重新检查目录上限。
    static func exchange(_ root: URL, adding item: Snapshot? = nil) throws -> Listing {
        guard root.isFileURL, root.lastPathComponent == folder else { throw Issue("请选择名为 LumoHandoff 的专用目录。") }
        guard root.startAccessingSecurityScopedResource() else { throw LumoFolderError.accessDenied }
        defer { root.stopAccessingSecurityScopedResource() }
        guard !LumoFolderIO.isSymlink(root), !LumoFolderGuard.isInside(root, root: URL(fileURLWithPath: NSHomeDirectory()))
        else { throw LumoFolderError.unsafePath }
        // /var 是 iOS 自己的别名；其余所有路径分量都必须是真实目录。
        let path = root.path.hasPrefix("/var/") ? "/private" + root.path : root.path
        let fd = Darwin.open(path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw LumoFolderError.accessDenied }
        defer { Darwin.close(fd) }
        let files: [URL] = try coordinate(root, writing: item != nil) { directory in
            let fm = FileManager.default
            var failed = false
            var opened = stat(), current = stat()
            guard fstat(fd, &opened) == 0, lstat(directory.path, &current) == 0,
                  opened.st_dev == current.st_dev, opened.st_ino == current.st_ino,
                  fm.isReadableFile(atPath: directory.path), item == nil || fm.isWritableFile(atPath: directory.path),
                  let entries = fm.enumerator(at: directory, includingPropertiesForKeys: nil,
                                             options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles],
                                             errorHandler: { _, _ in failed = true; return false }) else { throw LumoFolderError.accessDenied }
            var list: [URL] = []
            for case let url as URL in entries {
                guard list.count < maxFiles else { throw Issue("请使用不超过 64 个文件的专用目录。") }
                list.append(url)
            }
            guard !failed else { throw LumoFolderError.unavailable }
            if let item {
                guard list.count < maxFiles else { throw Issue("目录已满（64 个文件），请先在「文件」中整理。") }
                guard LumoFolderIO.safeURL(root: directory, relativePath: item.name) != nil else { throw LumoFolderError.unsafePath }
                try publish(item, fd: fd)
            }
            return list
        }
        var listing = Listing()
        if let item { listing.items.append(item) }
        for file in files {
            try Task.checkCancellation()
            let name = file.lastPathComponent
            guard name.range(of: #"^[A-F0-9-]{36}_[A-F0-9-]{36}\.json\z"#, options: .regularExpression) != nil,
                  let url = LumoFolderIO.safeURL(root: root, relativePath: name),
                  let value = try? coordinate(url, { try read($0, fd: fd) }) else { listing.skipped += 1; continue }
            listing.items.append(value)
        }
        return listing
    }
}
