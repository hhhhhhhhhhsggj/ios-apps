import Foundation

// MARK: - 记忆条目精确删除（纯字符串逻辑）
//
// MemoryStore 把每个 .md 拆成条目（`## ` 小标题为一组；没有小标题时按空行分段），
// 条目的指纹是「scope + 小标题 + 正文」的 FNV-1a 哈希 + 同内容序号。
//
// 删除时不能简单地 replacingOccurrences(of: text)：
// - 同一段文字可能在文件里出现多次（重复记忆、用户手写的相同行），按文本替换会误删；
// - 用户手写的其它内容（前后段落、自己的小标题、空行布局）一个字符都不该动。
//
// 所以这里按 MemoryStore.parseEntries 完全相同的规则重新切片，同时记住每一片对应的
// 原始行号区间，只删命中指纹的那一片，其余行原样保留。
// 隐藏（.hidden.json）逻辑不受影响：这里只动 .md 正文。

enum MemoryEdit {

    struct Slot: Equatable {
        /// 与 MemoryStore.Entry.id 完全一致
        let id: String
        let heading: String
        let text: String
        /// 该条目在原始文本里的行区间（半开区间，按 components(separatedBy: "\n") 的行号）
        let lines: Range<Int>
    }

    /// 与 MemoryStore.fnv1a 保持一致
    static func fnv1a(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return String(h, radix: 16)
    }

    private static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 切片，顺序、指纹、序号都与 MemoryStore.parseEntries 一致
    static func slots(in raw: String, scope: String) -> [Slot] {
        let rawLines = raw.components(separatedBy: "\n")
        var result: [Slot] = []
        var counts: [String: Int] = [:]

        func emit(heading: String, body: [String], bodyIdx: [Int], headingIdx: Int?) {
            let text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let key = scope + "\u{1}" + heading + "\u{1}" + text
            let hash = fnv1a(key)
            let seq = (counts[hash] ?? 0) + 1
            counts[hash] = seq
            let id = "\(scope)#\(hash)#\(seq)"

            let start: Int
            var end: Int
            if let h = headingIdx {
                start = h
                let lastNonBlank = bodyIdx.last(where: { !isBlank(rawLines[$0]) }) ?? h
                end = lastNonBlank + 1
            } else {
                guard let first = bodyIdx.first, let last = bodyIdx.last else { return }
                start = first
                end = last + 1
            }
            // 紧跟其后的一个空行若会连成双空行，一并去掉，保持文件整洁
            if end < rawLines.count, isBlank(rawLines[end]),
               start == 0 || isBlank(rawLines[start - 1]) {
                end += 1
            }
            guard start >= 0, end <= rawLines.count, start < end else { return }
            result.append(Slot(id: id, heading: heading, text: text, lines: start..<end))
        }

        var heading = ""
        var headingIdx: Int?
        var buffer: [String] = []
        var bufferIdx: [Int] = []

        func flush() {
            if heading.isEmpty {
                // 无小标题：按空行分段（只收非空行，和 MemoryStore 一致）
                var group: [String] = []
                var groupIdx: [Int] = []
                for (k, line) in buffer.enumerated() {
                    if isBlank(line) {
                        emit(heading: "", body: group, bodyIdx: groupIdx, headingIdx: nil)
                        group = []
                        groupIdx = []
                    } else {
                        group.append(line)
                        groupIdx.append(bufferIdx[k])
                    }
                }
                emit(heading: "", body: group, bodyIdx: groupIdx, headingIdx: nil)
            } else {
                emit(heading: heading, body: buffer, bodyIdx: bufferIdx, headingIdx: headingIdx)
            }
        }

        for (i, line) in rawLines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("## ") {
                flush()
                buffer = []
                bufferIdx = []
                heading = t
                headingIdx = i
            } else {
                buffer.append(line)
                bufferIdx.append(i)
            }
        }
        flush()
        return result
    }

    /// 按指纹删除唯一一片；指纹不存在或区间异常时返回 nil（调用方应保持文件不变）
    static func removingEntry(id: String, from raw: String, scope: String) -> String? {
        guard let slot = slots(in: raw, scope: scope).first(where: { $0.id == id }) else { return nil }
        var lines = raw.components(separatedBy: "\n")
        guard slot.lines.lowerBound >= 0, slot.lines.upperBound <= lines.count else { return nil }
        lines.removeSubrange(slot.lines)
        let out = lines.joined(separator: "\n")
        return out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : out
    }
}
