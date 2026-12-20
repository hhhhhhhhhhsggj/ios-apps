import Foundation
import CryptoKit

enum RunScope {
    @TaskLocal static var id: UUID?
    @TaskLocal static var child: UUID?
}

struct FileReceipt: Codable, Identifiable {
    var id = UUID()
    var run: UUID
    var path: String
    var snapshot: String
    var effect: String
    var digest: String
    var at = Date()
}

final class ActionJournal: @unchecked Sendable {
    static let shared = ActionJournal()
    private let lock = NSLock()
    private var busy = Set<String>()
    private let file = FileManager.default.urls(for:.applicationSupportDirectory, in:.userDomainMask)[0].appendingPathComponent("write-receipts.json")
    private var records = [FileReceipt]()
    private init() {
        if let data = try? Data(contentsOf:file), let list = try? JSONDecoder().decode([FileReceipt].self,from:data) { records = list }
    }
    private func save() {
        records = Array(records.suffix(150))
        try? FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        if let d = try? JSONEncoder().encode(records) { try? d.write(to:file,options:.atomic) }
    }
    func all() -> [FileReceipt] { lock.lock(); defer { lock.unlock() }; return records.reversed().map { $0 } }
    func reserve(_ paths: Set<String>) -> Bool {
        lock.lock(); defer { lock.unlock() }
        for target in paths where busy.contains(where: { $0 == target || target.hasPrefix($0 + "/") || $0.hasPrefix(target + "/") }) { return false }
        busy.formUnion(paths); return true
    }
    func release(_ paths: Set<String>) { lock.lock(); defer { lock.unlock() }; busy.subtract(paths) }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined() }
    static func fileState(_ path: String) -> String? {
        guard let u = ToolPath(path).url else { return nil }
        guard FileManager.default.fileExists(atPath:u.path) else { return "absent" }
        guard let values = try? u.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]), values.isRegularFile == true, (values.fileSize ?? Int.max) <= 4194304, let d = try? Data(contentsOf:u) else { return nil }
        return hash(d)
    }
    func alreadyCommitted(_ run: UUID, _ effect: String, path: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let r = records.last(where: { $0.path == path }), r.run == run, r.effect == effect else { return false }
        return Self.fileState(path) == r.digest
    }
    func record(_ run: UUID, effect: String, path: String, before: [WorkspaceSnapshot]) {
        guard let first = before.first, first.kind != .dir, let state = Self.fileState(path) else { return }
        lock.lock(); defer { lock.unlock() }
        records.append(FileReceipt(run:run,path:path,snapshot:first.id,effect:effect,digest:state)); save()
    }
    func undo(_ row: FileReceipt) throws {
        guard let u = ToolPath(row.path).url else { throw failure("路径无效") }
        let keys: Set<String> = [u.standardizedFileURL.path.lowercased()]
        guard reserve(keys) else { throw failure("文件正在修改") }; defer { release(keys) }
        guard Self.fileState(row.path) == row.digest else { throw failure("文件已有更新，不会覆盖后续内容") }
        guard let old = WorkspaceSnapshots.shared.snapshots().first(where: { $0.id == row.snapshot }) else { throw failure("原快照已过期") }
        _ = try WorkspaceSnapshots.shared.restore(old)
        lock.lock(); defer { lock.unlock() }; records.removeAll { $0.id == row.id }; save()
    }
    private func failure(_ reason:String) -> NSError { NSError(domain:"Lumo",code:1,userInfo:[NSLocalizedDescriptionKey:reason]) }

    static func preview(_ name: String, _ a: [String:Any]) -> String? {
        let path = a["path"] as? String ?? ""
        if name == "fs_delete" { return "删除 \(path)？如果是目录，包含其下全部文件。" }
        if name == "fs_move" { return "将 \(a["from"] as? String ?? "") 移到 \(a["to"] as? String ?? "")？" }
        if name == "plugin_write" || name == "skill_write" { return "允许写入扩展 \(name)？请仅允许可信来源。" }
        if name == "calendar_add" || name == "reminder_add" || name == "notify" { return "确认写入系统：\(name)\n\(a["title"] as? String ?? "")\n\(a["start"] as? String ?? a["due"] as? String ?? "")" }
        if name == "console_exec", let command = a["command"] as? String, command.contains(">") || command.range(of:#"(^|\s)(rm|mv|cp|sh|bash|source|python3?|js)(\s|$)"#,options:.regularExpression) != nil { return "允许执行可能修改文件的命令？\n" + String(command.prefix(480)) }
        guard ["fs_edit","fs_write"].contains(name) else { return nil }
        let old: String
        if name == "fs_edit" { old = a["old"] as? String ?? "" }
        else if let url = ToolPath(path).url, let data = try? Data(contentsOf:url,options:.mappedIfSafe) { old = String(decoding:data.prefix(800),as:UTF8.self) } else { old = "（新文件）" }
        let new = a[name == "fs_edit" ? "new" : "content"] as? String ?? ""
        let mode = name == "fs_write" ? "写入" : ((a["all"] as? Bool) == true ? "替换全部" : "替换一处")
        return "\(mode) \(path)？\n− \(old.prefix(240))\n+ \(new.prefix(320))\n仅显示首段；新内容 \(new.utf8.count) 字节。"
    }
}
