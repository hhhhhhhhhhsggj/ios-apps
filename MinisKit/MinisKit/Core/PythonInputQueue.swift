import Foundation

/// 交互输入的排队规则（纯数据结构，不碰 WebKit / UI，方便 review 与推理）。
///
/// 语义：
/// - 脚本正在 `input()` 上等（有挂起的 prompt）时，`send` 一行就立刻喂给它；
/// - 脚本还没要输入（正在算、或者还没运行）时，`send` 的行排到队尾 —— 这就是「预先排队」；
/// - `sendEOF` = 终端 Ctrl-D：挂起中的 prompt 直接回 nil（Python 得 EOFError / readline 返回空串），
///   否则排一个 EOF 标记，等脚本下一次要输入时生效。
///
/// 队列只存「还没被脚本消费掉」的项：每消费一项就从队头拿走，
/// 脚本结束时由 `PythonSession` 整队清空（剩下的行不该泼到下一个脚本上）。
struct PythonInputQueue: Equatable {

    /// 队列上限：防止「预先排队」被喂进几千行把内存顶上去
    static let capacity = 1000

    private(set) var items: [Item] = []

    enum Item: Equatable {
        case line(String)
        case eof
    }

    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }

    /// 已排队、尚未被消费的行（UI 用）
    var queuedLines: [String] {
        items.compactMap { item -> String? in
            if case .line(let s) = item { return s }
            return nil
        }
    }

    var hasQueuedEOF: Bool {
        items.contains(.eof)
    }

    var isFull: Bool { items.count >= Self.capacity }

    /// 排一行（不立刻喂）；排满就丢掉，不再增长
    mutating func enqueue(_ line: String) {
        guard !isFull else { return }
        items.append(.line(line))
    }

    /// 排一个 EOF（重复点只留一个）
    mutating func enqueueEOF() {
        guard !hasQueuedEOF, !isFull else { return }
        items.append(.eof)
    }

    /// 把一段多行文本按行排队：末尾的换行不产生额外空行，中间的空行保留。
    mutating func enqueueLines(_ text: String) {
        guard !text.isEmpty else { return }
        var body = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if body.hasSuffix("\n") { body.removeLast() }
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            guard !isFull else { break }
            items.append(.line(String(line)))
        }
    }

    /// 取队头一项（喂给这次 prompt）
    mutating func dequeue() -> Item? {
        guard !items.isEmpty else { return nil }
        return items.removeFirst()
    }

    mutating func removeAll() {
        items.removeAll()
    }
}
