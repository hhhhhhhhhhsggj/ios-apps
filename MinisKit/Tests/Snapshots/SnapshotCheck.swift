import Foundation

// 工作区快照的独立校验（不依赖 App、UIKit 或 ToolRunner）。
// 与 MinisKit/Core/WorkspaceSnapshots.swift 一起编译：
//   swiftc MinisKit/Core/WorkspaceSnapshots.swift Tests/Snapshots/SnapshotCheck.swift -o /tmp/snapshot-check
//   /tmp/snapshot-check
// 覆盖：改前快照、覆盖写还原、删除后可恢复、目录整组恢复、路径/符号链接安全、
//       防递归、容量与数量上限、快照损坏拒绝还原、失败不改原文件、还原本身可撤销。

@main
struct SnapshotCheck {
    static func main() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory
            .appendingPathComponent("lumo-snap-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }

        let work = base.appendingPathComponent("work", isDirectory: true)
        let store = base.appendingPathComponent("snapshots", isDirectory: true)
        try fm.createDirectory(at: work.appendingPathComponent("pages"), withIntermediateDirectories: true)

        let s = WorkspaceSnapshotStore(workRoot: work, storeRoot: store)
        let aRel = "pages/a.md"
        let aURL = work.appendingPathComponent(aRel)

        func text(_ url: URL) -> String {
            (try? String(contentsOf: url, encoding: .utf8)) ?? "<unreadable>"
        }

        // 1) 文件原本不存在：记 absent 快照；还原 = 删掉新建的文件
        let created = try s.capture("work/" + aRel, reason: "fs_write")
        precondition(created.count == 1 && created[0].kind == .absent, "新建前应记录 absent")
        try Data("v1".utf8).write(to: aURL)
        let undone = try s.restore(created[0])
        precondition(undone.contains("移除"), "absent 还原应移除新建文件：\(undone)")
        precondition(!fm.fileExists(atPath: aURL.path), "absent 还原后文件应被删掉")

        // 2) 覆盖写：快照保存改前内容，还原回改前那一版
        try AtomicFile.write(Data("v1".utf8), to: aURL)
        let beforeOverwrite = try s.capture("work/" + aRel, reason: "fs_edit")
        precondition(beforeOverwrite.count == 1 && beforeOverwrite[0].kind == .file)
        try AtomicFile.write(Data("v2".utf8), to: aURL)
        let reverted = try s.restore(beforeOverwrite[0])
        precondition(reverted.contains("写回 1 个文件"), reverted)
        precondition(text(aURL) == "v1", "覆盖写还原失败：\(text(aURL))")

        // 3) 删除文件后可恢复
        let beforeDelete = try s.capture(aRel, reason: "fs_delete")
        try fm.removeItem(at: aURL)
        precondition(!fm.fileExists(atPath: aURL.path))
        _ = try s.restore(beforeDelete[0])
        precondition(text(aURL) == "v1", "被删文件没有恢复：\(text(aURL))")

        // 4) 删除目录后整组恢复（目录 + 内部文件）
        try fm.createDirectory(at: work.appendingPathComponent("proj/sub"), withIntermediateDirectories: true)
        try AtomicFile.write(Data("x".utf8), to: work.appendingPathComponent("proj/one.txt"))
        try AtomicFile.write(Data("y".utf8), to: work.appendingPathComponent("proj/sub/two.txt"))
        let dirSnaps = try s.capture("work/proj", reason: "fs_delete")
        precondition(dirSnaps.contains(where: { $0.kind == .dir }), "目录快照缺少 dir 条目")
        precondition(dirSnaps.filter { $0.kind == .file }.count == 2, "目录快照应包含 2 个文件")
        try fm.removeItem(at: work.appendingPathComponent("proj"))
        let dirRestored = try s.restore(dirSnaps[0])
        precondition(dirRestored.contains("重建 1 个目录"), dirRestored)
        precondition(text(work.appendingPathComponent("proj/sub/two.txt")) == "y", "目录内文件没有恢复")

        // 5) 安全：越界路径和符号链接一律拒绝
        for bad in ["../outside.txt", "work/../escape.txt", "/etc/passwd/../../x", "work"] {
            do {
                _ = try s.capture(bad, reason: "fs_write")
                preconditionFailure("应拒绝越界路径 \(bad)")
            } catch { /* 预期 */ }
        }
        let outside = base.appendingPathComponent("outside.txt")
        try Data("secret".utf8).write(to: outside)
        try fm.createSymbolicLink(at: work.appendingPathComponent("link.md"),
                                  withDestinationURL: outside)
        do {
            _ = try s.capture("link.md", reason: "fs_write")
            preconditionFailure("应拒绝符号链接")
        } catch { /* 预期 */ }
        precondition(s.normalize("work/pages/a.md") == "pages/a.md")
        precondition(s.normalize("/pages/./a.md") == "pages/a.md")
        precondition(s.normalize("../a") == nil)
        precondition(s.normalize("") == nil)

        // 6) 防递归：快照目录不能落在 work/ 内
        let unsafeStore = WorkspaceSnapshotStore(workRoot: work,
                                                 storeRoot: work.appendingPathComponent(".snap"))
        precondition(!unsafeStore.storeIsSafe)
        do {
            _ = try unsafeStore.capture(aRel, reason: "fs_write")
            preconditionFailure("快照目录在 work/ 内应直接拒绝")
        } catch { /* 预期 */ }
        precondition(s.storeIsSafe)
        // 快照存放位置不在 work/ 里，扫描工作区不会扫到快照
        precondition(!store.path.hasPrefix(work.path))

        // 7) 容量与数量上限
        var small = WorkspaceSnapshotStore.Limits()
        small.maxFileBytes = 8
        small.maxTotalBytes = 32
        small.maxEntries = 3
        small.maxEntriesPerPath = 2
        let s2 = WorkspaceSnapshotStore(workRoot: work,
                                        storeRoot: base.appendingPathComponent("snapshots2"),
                                        limits: small)
        let big = work.appendingPathComponent("big.txt")
        try AtomicFile.write(Data(repeating: 65, count: 64), to: big)
        do {
            _ = try s2.capture("big.txt", reason: "fs_write")
            preconditionFailure("超过单文件上限应抛错，不能假装成功")
        } catch { /* 预期 */ }
        precondition(s2.snapshots().isEmpty, "快照失败不应留下半条记录")

        let nURL = work.appendingPathComponent("n.txt")
        try AtomicFile.write(Data("1".utf8), to: nURL)
        for _ in 0..<5 { _ = try s2.capture("n.txt", reason: "fs_write") }
        precondition(s2.snapshots(for: "n.txt").count <= 2, "每路径最多 2 个版本")
        precondition(s2.snapshots().count <= 3, "总条数上限 3")
        precondition(s2.totalBytes() <= 32, "总容量上限 32 字节")

        // 8) 还原本身可撤销：还原前会自动记录当前状态
        try AtomicFile.write(Data("A".utf8), to: aURL)
        let beforeA = try s.capture(aRel, reason: "editor_save")
        try AtomicFile.write(Data("B".utf8), to: aURL)
        _ = try s.restore(beforeA[0])
        precondition(text(aURL) == "A", "应还原到 A：\(text(aURL))")
        let latest = s.latest(for: "work/" + aRel)
        precondition(latest != nil, "还原后应留下可撤销的快照")
        if let latest = latest { _ = try s.restore(latest) }
        precondition(text(aURL) == "B", "再次还原应回到 B：\(text(aURL))")

        // 9) 快照损坏/丢失时拒绝还原，且不改动现有文件
        try AtomicFile.write(Data("B2".utf8), to: aURL)
        let snapB = try s.capture(aRel, reason: "fs_write")
        try Data("tampered".utf8).write(to: s.blobURL(for: snapB[0]))
        try AtomicFile.write(Data("C".utf8), to: aURL)
        do {
            _ = try s.restore(snapB[0])
            preconditionFailure("快照内容被篡改时应拒绝还原")
        } catch { /* 预期 */ }
        precondition(text(aURL) == "C", "还原失败不应改动现有文件：\(text(aURL))")

        // 10) 操作失败且文件未变时丢弃快照，不留噪声
        let noise = try s.capture(aRel, reason: "fs_edit")
        let before = s.snapshots(for: aRel).count
        s.discardIfUnchanged(noise)
        precondition(s.snapshots(for: aRel).count == before - 1, "未改动应丢快照")

        // 11) 修改成功后文件确实变了，快照不会被误丢
        let changed = try s.capture(aRel, reason: "fs_edit")
        try AtomicFile.write(Data("D".utf8), to: aURL)
        let kept = s.snapshots(for: aRel).count
        s.discardIfUnchanged(changed)
        precondition(s.snapshots(for: aRel).count == kept, "文件已改动时不能丢快照")

        // 12) 清理
        s.clear()
        precondition(s.snapshots().isEmpty, "清空后不应再有历史")

        print("Lumo snapshot checks passed")
    }
}
