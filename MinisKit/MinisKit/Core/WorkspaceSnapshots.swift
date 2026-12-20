import Foundation

// MARK: - 工作区快照模型
//
// 改 work/ 之前先留一份「改前影像」：只保存被改动的那一个文件（或目录里的文件），
// 不是整库备份，所以很轻。快照目录放在 Application Support 里，位于 work/ 之外，
// 因此永远不会把快照自己再快照一遍（避免递归与自吞）。
// 还原操作本身也会先快照当前状态，所以「还原」同样可以撤销。

enum WorkspaceSnapshotKind: String, Codable {
    case file      // 快照保存了文件内容
    case dir       // 快照记录了一个目录（配合 group 里的 file 条目一起还原）
    case absent    // 改动前文件/目录并不存在；还原 = 删掉它
}

struct WorkspaceSnapshot: Codable, Identifiable, Equatable {
    let id: String
    /// 相对 work/ 的路径，如 "pages/about.md"
    let rel: String
    let kind: WorkspaceSnapshotKind
    /// 触发原因：fs_write / fs_edit / fs_delete / editor_save / editor_delete / restore
    let reason: String
    let createdAt: Date
    /// 目录快照的分组 id（同一次删除的目录与内部文件共享）
    let group: String?
    let byteCount: Int
    /// 内容校验（FNV-1a 64 位十六进制），还原前核对，防止读到损坏的快照
    let checksum: String?
}

enum WorkspaceSnapshotError: Error, LocalizedError {
    case invalidPath(String)
    case outsideWorkspace(String)
    case tooLarge(String)
    case tooManyFiles(String)
    case storageUnavailable(String)
    case writeFailed(String)
    case readFailed(String)
    case blobMissing(String)
    case snapshotNotFound

    var errorDescription: String? {
        switch self {
        case .invalidPath(let p): return "路径无效：\(p)"
        case .outsideWorkspace(let p): return "不在 work/ 工作区内：\(p)"
        case .tooLarge(let m): return m
        case .tooManyFiles(let m): return m
        case .storageUnavailable(let m): return m
        case .writeFailed(let m): return m
        case .readFailed(let m): return m
        case .blobMissing(let m): return m
        case .snapshotNotFound: return "快照不存在，可能已被清理"
        }
    }
}

// MARK: - 原子写

/// 同目录临时文件 + 原子替换；失败不留半截文件，也不动原文件。
enum AtomicFile {
    static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".lumo-tmp-\(UUID().uuidString)")
        do {
            try data.write(to: tmp, options: [])
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: url)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }
}

// MARK: - 快照仓库

final class WorkspaceSnapshotStore: @unchecked Sendable {

    struct Limits {
        var maxFileBytes = 4 * 1024 * 1024        // 单文件超过 4MB 不做快照（并拒绝写入）
        var maxDirFiles = 64                     // 一次删除目录最多快照 64 个文件
        var maxDirBytes = 8 * 1024 * 1024        // 一次目录快照最多 8MB
        var maxDirDepth = 8
        var maxEntries = 100                     // 历史条目总数上限
        var maxEntriesPerPath = 12               // 同一路径保留的历史版本数
        var maxTotalBytes = 16 * 1024 * 1024     // 快照内容总容量上限
    }

    let workRoot: URL
    let storeRoot: URL
    let limits: Limits

    private let fm = FileManager.default
    private let lock = NSRecursiveLock()
    private var sequence = 0

    init(workRoot: URL, storeRoot: URL, limits: Limits = Limits()) {
        self.workRoot = workRoot.standardizedFileURL
        self.storeRoot = storeRoot.standardizedFileURL
        self.limits = limits
    }

    // MARK: 位置

    private var blobsDir: URL { storeRoot.appendingPathComponent("blobs", isDirectory: true) }
    private var indexURL: URL { storeRoot.appendingPathComponent("index.json") }

    var storeIsSafe: Bool {
        let w = workRoot.standardizedFileURL.path
        let s = storeRoot.standardizedFileURL.path
        guard s != w else { return false }
        let prefix = w.hasSuffix("/") ? w : w + "/"
        return !s.hasPrefix(prefix)
    }

    func blobURL(for snapshot: WorkspaceSnapshot) -> URL {
        blobsDir.appendingPathComponent(snapshot.id + ".blob")
    }

    // MARK: 路径规范化

    /// "work/a/../b" 之类一律拒绝；接受 "a/b"、"/a/b"、"work/a/b"。返回相对 work/ 的路径。
    func normalize(_ raw: String) -> String? {
        guard !raw.utf8.contains(0) else { return nil }
        var s = raw
        while s.hasPrefix("/") { s.removeFirst() }
        if s.hasPrefix("work/") { s.removeFirst(5) }
        if s == "work" { return nil }
        let parts = s.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var clean: [String] = []
        for p in parts {
            if p == "." { continue }
            if p == ".." { return nil }
            clean.append(p)
        }
        guard !clean.isEmpty else { return nil }
        return clean.joined(separator: "/")
    }

    /// 目标文件 URL；任何一级是符号链接或逃出 work/ 都返回 nil。
    private func fileURL(_ rel: String) -> URL? {
        let parts = rel.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return nil }
        var u = workRoot
        for p in parts {
            u = u.appendingPathComponent(p)
            if (try? fm.destinationOfSymbolicLink(atPath: u.path)) != nil { return nil }
        }
        let base = workRoot.standardizedFileURL.path
        let path = u.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return u
    }

    private func newID(_ now: Date) -> String {
        sequence += 1
        let millis = String(Int(now.timeIntervalSince1970 * 1000))
        let seq = String(sequence)
        let ms = String(repeating: "0", count: max(0, 13 - millis.count)) + millis
        let sq = String(repeating: "0", count: max(0, 5 - seq.count)) + seq
        return ms + "-" + sq
    }

    private static func checksum(_ data: Data) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            h ^= UInt64(byte)
            h = h &* 0x0000_0100_0000_01b3
        }
        return String(h, radix: 16)
    }

    // MARK: 索引读写

    private func loadIndex() -> [WorkspaceSnapshot] {
        guard let d = try? Data(contentsOf: indexURL) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return (try? dec.decode([WorkspaceSnapshot].self, from: d)) ?? []
    }

    private func saveIndex(_ list: [WorkspaceSnapshot]) throws {
        do {
            try fm.createDirectory(at: storeRoot, withIntermediateDirectories: true)
        } catch {
            throw WorkspaceSnapshotError.storageUnavailable("无法创建快照目录：\(error.localizedDescription)")
        }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        let data: Data
        do { data = try enc.encode(list) }
        catch { throw WorkspaceSnapshotError.writeFailed("快照索引编码失败：\(error.localizedDescription)") }
        do { try AtomicFile.write(data, to: indexURL) }
        catch { throw WorkspaceSnapshotError.writeFailed("快照索引写入失败：\(error.localizedDescription)") }
        guard let back = try? Data(contentsOf: indexURL), back == data else {
            throw WorkspaceSnapshotError.writeFailed("快照索引写入后校验不一致")
        }
    }

    private func removeBlobFiles(_ s: WorkspaceSnapshot) {
        guard s.kind == .file else { return }
        try? fm.removeItem(at: blobURL(for: s))
    }

    private func sortedNewestFirst(_ list: [WorkspaceSnapshot]) -> [WorkspaceSnapshot] {
        list.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            return a.id > b.id
        }
    }

    // MARK: 采集快照

    /// 记录 `rawPath` 的当前状态。文件：存内容；目录：存目录和里面所有文件；不存在：存 absent。
    /// 任何一步失败都会抛出，调用方必须据此放弃修改（不允许假成功）。
    @discardableResult
    func capture(_ rawPath: String, reason: String) throws -> [WorkspaceSnapshot] {
        lock.lock(); defer { lock.unlock() }
        guard storeIsSafe else {
            throw WorkspaceSnapshotError.storageUnavailable("快照目录不能位于 work/ 内（会递归快照）")
        }
        guard let rel = normalize(rawPath) else { throw WorkspaceSnapshotError.invalidPath(rawPath) }
        guard let url = fileURL(rel) else { throw WorkspaceSnapshotError.outsideWorkspace(rawPath) }

        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
        let now = Date()
        var entries: [WorkspaceSnapshot] = []
        var blobs: [(id: String, data: Data)] = []

        if !exists {
            entries = [WorkspaceSnapshot(id: newID(now), rel: rel, kind: .absent, reason: reason,
                                         createdAt: now, group: nil, byteCount: 0, checksum: nil)]
        } else if isDir.boolValue {
            let group = "g-" + String(UUID().uuidString.prefix(8)).lowercased()
            var files: [(String, URL)] = []
            try collectFiles(dir: url, rel: rel, depth: 0, out: &files)
            if files.count > limits.maxDirFiles {
                throw WorkspaceSnapshotError.tooManyFiles(
                    "目录 \(rel) 里有 \(files.count) 个文件，超过单次快照上限 \(limits.maxDirFiles) 个，已取消本次修改")
            }
            entries.append(WorkspaceSnapshot(id: newID(now), rel: rel, kind: .dir, reason: reason,
                                             createdAt: now, group: group, byteCount: 0, checksum: nil))
            var total = 0
            for (frel, furl) in files {
                guard let data = try? Data(contentsOf: furl) else {
                    throw WorkspaceSnapshotError.readFailed("读不到 \(frel)，无法快照")
                }
                if data.count > limits.maxFileBytes {
                    throw WorkspaceSnapshotError.tooLarge(
                        "\(frel) 有 \(data.count) 字节，超过单文件快照上限 \(limits.maxFileBytes) 字节，已取消本次修改")
                }
                total += data.count
                if total > limits.maxDirBytes {
                    throw WorkspaceSnapshotError.tooLarge(
                        "目录 \(rel) 超过单次快照容量上限 \(limits.maxDirBytes) 字节，已取消本次修改")
                }
                let id = newID(now)
                entries.append(WorkspaceSnapshot(id: id, rel: frel, kind: .file, reason: reason,
                                                 createdAt: now, group: group,
                                                 byteCount: data.count,
                                                 checksum: Self.checksum(data)))
                blobs.append((id, data))
            }
        } else {
            guard let data = try? Data(contentsOf: url) else {
                throw WorkspaceSnapshotError.readFailed("读不到 \(rel)，无法快照")
            }
            if data.count > limits.maxFileBytes {
                throw WorkspaceSnapshotError.tooLarge(
                    "\(rel) 有 \(data.count) 字节，超过单文件快照上限 \(limits.maxFileBytes) 字节，已取消本次修改")
            }
            let id = newID(now)
            entries = [WorkspaceSnapshot(id: id, rel: rel, kind: .file, reason: reason,
                                         createdAt: now, group: nil,
                                         byteCount: data.count,
                                         checksum: Self.checksum(data))]
            blobs = [(id, data)]
        }

        try persist(entries: entries, blobs: blobs)
        return entries
    }

    private func collectFiles(dir: URL, rel: String, depth: Int, out: inout [(String, URL)]) throws {
        guard depth <= limits.maxDirDepth else {
            throw WorkspaceSnapshotError.tooManyFiles("目录 \(rel) 层级过深或存在异常结构，已取消本次修改")
        }
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                 options: [.skipsHiddenFiles])) ?? []
        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if out.count > limits.maxDirFiles { return }
            if (try? fm.destinationOfSymbolicLink(atPath: item.path)) != nil { continue }
            var d: ObjCBool = false
            guard fm.fileExists(atPath: item.path, isDirectory: &d) else { continue }
            let childRel = rel + "/" + item.lastPathComponent
            if d.boolValue {
                try collectFiles(dir: item, rel: childRel, depth: depth + 1, out: &out)
            } else {
                out.append((childRel, item))
            }
        }
    }

    private func persist(entries: [WorkspaceSnapshot], blobs: [(id: String, data: Data)]) throws {
        if !blobs.isEmpty {
            do { try fm.createDirectory(at: blobsDir, withIntermediateDirectories: true) }
            catch { throw WorkspaceSnapshotError.storageUnavailable("无法创建快照目录：\(error.localizedDescription)") }
        }
        var written: [URL] = []
        do {
            for b in blobs {
                let u = blobsDir.appendingPathComponent(b.id + ".blob")
                do { try AtomicFile.write(b.data, to: u) }
                catch { throw WorkspaceSnapshotError.writeFailed("快照内容写入失败：\(error.localizedDescription)") }
                guard let back = try? Data(contentsOf: u), back == b.data else {
                    throw WorkspaceSnapshotError.writeFailed("快照内容写入后校验不一致")
                }
                written.append(u)
            }
            var list = loadIndex()
            list.append(contentsOf: entries)
            let result = pruned(list)
            try saveIndex(result.kept)
            for d in result.dropped { removeBlobFiles(d) }
        } catch {
            for u in written { try? fm.removeItem(at: u) }
            throw error
        }
    }

    // MARK: 容量 / 数量限制

    private func pruned(_ list: [WorkspaceSnapshot])
        -> (kept: [WorkspaceSnapshot], dropped: [WorkspaceSnapshot]) {
        let sorted = sortedNewestFirst(list)
        var kept: [WorkspaceSnapshot] = []
        var dropped: [WorkspaceSnapshot] = []
        var totalBytes = 0
        var perPath: [String: Int] = [:]

        for s in sorted {
            let count = perPath[s.rel, default: 0]
            var reject = count >= limits.maxEntriesPerPath
            if !reject, s.kind == .file, totalBytes + s.byteCount > limits.maxTotalBytes {
                reject = true
            }
            if reject {
                dropped.append(s)
                continue
            }
            perPath[s.rel] = count + 1
            if s.kind == .file { totalBytes += s.byteCount }
            kept.append(s)
        }
        if kept.count > limits.maxEntries {
            dropped.append(contentsOf: kept[limits.maxEntries...])
            kept = Array(kept.prefix(limits.maxEntries))
        }
        // 分组一致性：同组任一条被丢弃，整组一起丢弃，避免还原出半个目录
        let droppedGroups = Set(dropped.compactMap { $0.group })
        if !droppedGroups.isEmpty {
            let moved = kept.filter { s in
                guard let g = s.group else { return false }
                return droppedGroups.contains(g)
            }
            if !moved.isEmpty {
                kept.removeAll { s in
                    guard let g = s.group else { return false }
                    return droppedGroups.contains(g)
                }
                dropped.append(contentsOf: moved)
            }
        }
        return (kept, dropped)
    }

    // MARK: 查询

    /// 全部快照（新的在前）；传路径则只看该路径（或其目录内）的历史。
    func snapshots(for rawPath: String? = nil) -> [WorkspaceSnapshot] {
        lock.lock(); defer { lock.unlock() }
        let list = sortedNewestFirst(loadIndex())
        guard let rawPath = rawPath, let rel = normalize(rawPath) else { return list }
        return list.filter { $0.rel == rel || $0.rel.hasPrefix(rel + "/") }
    }

    /// 某路径最近一次可还原的快照（文件或「原本不存在」）。
    func latest(for rawPath: String) -> WorkspaceSnapshot? {
        lock.lock(); defer { lock.unlock() }
        guard let rel = normalize(rawPath) else { return nil }
        return sortedNewestFirst(loadIndex()).first { $0.rel == rel && $0.kind != .dir }
    }

    func totalBytes() -> Int {
        lock.lock(); defer { lock.unlock() }
        return loadIndex().reduce(0) { $0 + ($1.kind == .file ? $1.byteCount : 0) }
    }

    // MARK: 还原

    /// 一键还原。目录快照会整组还原（重建目录 + 写回其中文件）。
    /// 还原前先把当前状态再快照一次，所以还原本身也可撤销。
    @discardableResult
    func restore(_ snapshot: WorkspaceSnapshot, capturingCurrent: Bool = true) throws -> String {
        lock.lock(); defer { lock.unlock() }
        guard storeIsSafe else {
            throw WorkspaceSnapshotError.storageUnavailable("快照目录不在安全位置，已拒绝还原")
        }
        let list = loadIndex()
        guard list.contains(where: { $0.id == snapshot.id }) else {
            throw WorkspaceSnapshotError.snapshotNotFound
        }

        var targets: [WorkspaceSnapshot]
        if let g = snapshot.group, !g.isEmpty {
            targets = list.filter { $0.group == g }.sorted { a, b in
                if a.kind != b.kind { return a.kind == .dir }
                return a.rel < b.rel
            }
        } else {
            targets = [snapshot]
        }
        if targets.isEmpty { targets = [snapshot] }

        // 先校验快照内容完整可用，再动真实文件
        var payloads: [(WorkspaceSnapshot, Data?)] = []
        for e in targets {
            guard let rel = normalize(e.rel), fileURL(rel) != nil else {
                throw WorkspaceSnapshotError.outsideWorkspace(e.rel)
            }
            if e.kind == .file {
                guard let data = try? Data(contentsOf: blobURL(for: e)) else {
                    throw WorkspaceSnapshotError.blobMissing("快照内容丢失，无法还原 \(e.rel)")
                }
                if let cs = e.checksum, cs != Self.checksum(data) {
                    throw WorkspaceSnapshotError.blobMissing("快照内容校验失败，无法还原 \(e.rel)")
                }
                payloads.append((e, data))
            } else {
                payloads.append((e, nil))
            }
        }

        if capturingCurrent {
            for e in targets {
                if e.kind == .file {
                    _ = try? capture(e.rel, reason: "restore")
                } else if e.kind == .dir {
                    let u = fileURL(e.rel)
                    if let u = u, !fm.fileExists(atPath: u.path) {
                        _ = try? capture(e.rel, reason: "restore")
                    }
                }
            }
        }

        var written = 0
        var removed = 0
        var madeDirs = 0
        for (e, maybeData) in payloads {
            guard let rel = normalize(e.rel), let u = fileURL(rel) else {
                throw WorkspaceSnapshotError.outsideWorkspace(e.rel)
            }
            switch e.kind {
            case .dir:
                do { try fm.createDirectory(at: u, withIntermediateDirectories: true) }
                catch { throw WorkspaceSnapshotError.writeFailed("重建目录 \(rel) 失败：\(error.localizedDescription)") }
                madeDirs += 1
            case .file:
                guard let data = maybeData else { continue }
                do { try AtomicFile.write(data, to: u) }
                catch { throw WorkspaceSnapshotError.writeFailed("还原 \(rel) 失败：\(error.localizedDescription)") }
                guard let back = try? Data(contentsOf: u), back == data else {
                    throw WorkspaceSnapshotError.writeFailed("还原 \(rel) 后校验不一致")
                }
                written += 1
            case .absent:
                if fm.fileExists(atPath: u.path) {
                    do { try fm.removeItem(at: u) }
                    catch { throw WorkspaceSnapshotError.writeFailed("还原 \(rel) 失败：\(error.localizedDescription)") }
                    guard !fm.fileExists(atPath: u.path) else {
                        throw WorkspaceSnapshotError.writeFailed("还原 \(rel) 后文件仍存在")
                    }
                    removed += 1
                }
            }
        }

        var parts: [String] = []
        if written > 0 { parts.append("写回 \(written) 个文件") }
        if madeDirs > 0 { parts.append("重建 \(madeDirs) 个目录") }
        if removed > 0 { parts.append("移除 \(removed) 个新建项") }
        let detail = parts.isEmpty ? "当前已是该状态" : parts.joined(separator: "、")
        return "已还原 \(snapshot.rel)：\(detail)"
    }

    /// 修改失败时把文件恢复成修改前状态（不再生成新快照），并报告是否成功。
    func rollback(_ snaps: [WorkspaceSnapshot]) -> String {
        lock.lock(); defer { lock.unlock() }
        guard !snaps.isEmpty else { return "没有可回滚的快照" }
        var targets: [WorkspaceSnapshot] = []
        var seenGroups = Set<String>()
        for s in snaps {
            if let g = s.group {
                if seenGroups.insert(g).inserted { targets.append(s) }
            } else {
                targets.append(s)
            }
        }
        var ok: [String] = []
        var failed: [String] = []
        for s in targets {
            do {
                _ = try restore(s, capturingCurrent: false)
                ok.append(s.rel)
            } catch {
                failed.append("\(s.rel)（\(error.localizedDescription)）")
            }
        }
        if failed.isEmpty {
            return "已回滚到修改前状态：\(ok.joined(separator: "、"))"
        }
        return "回滚未完成：\(failed.joined(separator: "、"))"
    }

    /// 丢弃一批快照（例如操作失败且文件未变，不必留噪声）。
    func discard(_ snaps: [WorkspaceSnapshot]) {
        lock.lock(); defer { lock.unlock() }
        guard !snaps.isEmpty else { return }
        let ids = Set(snaps.map { $0.id })
        var list = loadIndex()
        let before = list.count
        list.removeAll { ids.contains($0.id) }
        guard list.count != before else { return }
        do { try saveIndex(list) } catch { return } // 索引没写成功就不删内容，避免索引指向空文件
        for s in snaps { removeBlobFiles(s) }
    }

    /// 只在文件确实没被改动时丢弃快照。
    func discardIfUnchanged(_ snaps: [WorkspaceSnapshot]) {
        guard !snaps.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var removable: [WorkspaceSnapshot] = []
        for s in snaps {
            guard let rel = normalize(s.rel), let u = fileURL(rel) else { continue }
            let exists = fm.fileExists(atPath: u.path)
            switch s.kind {
            case .absent:
                if !exists { removable.append(s) }
            case .file:
                guard exists,
                      let original = try? Data(contentsOf: blobURL(for: s)),
                      let current = try? Data(contentsOf: u),
                      current == original else { continue }
                removable.append(s)
            case .dir:
                continue
            }
        }
        guard !removable.isEmpty else { return }
        let ids = Set(removable.map { $0.id })
        var list = loadIndex()
        let before = list.count
        list.removeAll { ids.contains($0.id) }
        guard list.count != before else { return }
        do { try saveIndex(list) } catch { return }
        for s in removable { removeBlobFiles(s) }
    }

    /// 清空全部历史（释放空间）。
    func clear() {
        lock.lock(); defer { lock.unlock() }
        try? fm.removeItem(at: storeRoot)
    }
}

// MARK: - App 内共享实例

enum WorkspaceSnapshots {
    /// 快照存放在 Application Support/Lumo/workspace-snapshots，位于 work/ 之外。
    static let shared: WorkspaceSnapshotStore = {
        let fm = FileManager.default
        let work = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("work", isDirectory: true)
        var store = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lumo", isDirectory: true)
            .appendingPathComponent("workspace-snapshots", isDirectory: true)
        // 兜底：万一配置异常导致快照目录落进 work/，退到临时目录，绝不递归快照。
        let w = work.standardizedFileURL.path
        let s = store.standardizedFileURL.path
        let prefix = w.hasSuffix("/") ? w : w + "/"
        if s == w || s.hasPrefix(prefix) {
            store = fm.temporaryDirectory.appendingPathComponent("lumo-workspace-snapshots", isDirectory: true)
        }
        return WorkspaceSnapshotStore(workRoot: work, storeRoot: store)
    }()

    /// 给 UI 用的简短原因文案
    static func label(for reason: String) -> String {
        switch reason {
        case "fs_write": return "AI 写入"
        case "fs_edit": return "AI 修改"
        case "fs_delete": return "AI 删除"
        case "editor_save": return "编辑器保存"
        case "editor_delete": return "编辑器删除"
        case "workspace_delete": return "工作区删除"
        case "restore": return "还原前"
        default: return reason
        }
    }
}
