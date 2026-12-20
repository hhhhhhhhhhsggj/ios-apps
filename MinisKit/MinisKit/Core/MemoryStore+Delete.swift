import Foundation

// MARK: - MemoryStore 的用户可控删除（扩展，不改 Memory.swift）
//
// 约定：
// - 删除是「用户主动操作」：只删指定指纹的那一条，改写对应 .md 的对应行；
// - 相同的文字出现多次时，指纹带序号，只删用户点的那一条（不会误删相同行）；
// - 文件里其它内容（用户手写的段落、自己的小标题、空行布局）逐行保留；
// - 隐藏逻辑保持原样：隐藏仍然是「只标记、不改 .md」；删除后才把该指纹从
//   .hidden.json 里清掉，避免以后写了同样内容一出生就被当成隐藏；
// - 删除后读回磁盘核验：文件确实是预期内容，且条目数恰好少 1，否则视为失败。

extension MemoryStore {

    /// 删除一条记忆。返回是否真的删掉（失败时磁盘内容保持不变）。
    @discardableResult
    func delete(_ entry: Entry) -> Bool {
        deleteEntry(id: entry.id, scope: entry.scope)
    }

    @discardableResult
    func deleteEntry(id: String, scope: String) -> Bool {
        guard let url = deletionTarget(for: scope) else { return false }
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return false }
        let raw = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let before = MemoryEdit.slots(in: raw, scope: scope)
        guard before.contains(where: { $0.id == id }),
              let updated = MemoryEdit.removingEntry(id: id, from: raw, scope: scope)
        else { return false }

        do {
            try updated.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return false
        }

        // 读回核验：内容一致，且条目数恰好少 1
        let afterRaw = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let after = MemoryEdit.slots(in: afterRaw, scope: scope)
        guard afterRaw == updated, after.count == before.count - 1 else {
            // 核验不通过：尽力恢复原内容，不让文件停在半截状态
            try? raw.write(to: url, atomically: true, encoding: .utf8)
            reload()
            return false
        }

        dropHiddenFingerprint(id)
        reload()
        return true
    }

    /// 某一范围内是否还有可删的条目（UI 用）
    func hasDeletableEntries(scope: String? = nil) -> Bool {
        entries.contains { !$0.text.isEmpty && (scope == nil || $0.scope == scope) }
    }

    // MARK: 私有辅助

    /// 只允许 GLOBAL.md 或 yyyy-MM-dd.md，避免任何路径穿越
    private func deletionTarget(for scope: String) -> URL? {
        if scope == "GLOBAL" { return globalURL }
        let parts = scope.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2 else { return nil }
        guard parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        return dir.appendingPathComponent("\(scope).md")
    }

    /// 删除成功后清掉残留隐藏指纹（.hidden.json 与 MemoryStore 的格式一致：排序后的 JSON 数组）
    private func dropHiddenFingerprint(_ id: String) {
        guard hidden.contains(id) else { return }
        var list = hidden
        list.remove(id)
        let json = try? JSONSerialization.data(withJSONObject: Array(list).sorted(), options: [.prettyPrinted])
        try? json?.write(to: hiddenURL, options: .atomic)
    }
}
