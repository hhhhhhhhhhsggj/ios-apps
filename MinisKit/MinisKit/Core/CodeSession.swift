import Foundation
import Combine

// MARK: - 编程会话的模型选择

/// 某个编程会话选中的模型（provider + model 名）。按会话存，切换回来能原样恢复。
struct CodeModelSelection: Codable, Equatable {
    var providerID: UUID?
    var model: String?
}

// MARK: - 编程终端的本地输出行

/// 终端里由本地命令 / 工具直接产生的输出（不是模型上下文，只用于回显和恢复）
struct CodeLogLine: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case cmd, out, tool, ok, err, info }
    var id = UUID()
    var kind: Kind
    var text: String
    /// 产生这行时，会话里已有的消息条数：用来把本地输出和模型消息按时间归并
    var after: Int = 0
    var at = Date()
}

// MARK: - 持久化：选择 + 输出

/// 编程会话的附属数据（模型选择、终端输出）。单独存 Documents/code_sessions.json，
/// 不污染 conversations.json。单例第一次被访问时才读盘（懒加载）。
@MainActor
final class CodeSessionStore: ObservableObject {
    static let shared = CodeSessionStore()

    /// 每个会话最多保留的输出行数 / 单行最大字符数 / 最多保留几个会话
    private let maxLines = 240
    private let maxLineChars = 4000
    private let maxSessions = 40

    @Published private(set) var selections: [String: CodeModelSelection] = [:]
    @Published private(set) var logs: [String: [CodeLogLine]] = [:]

    private let disk = DispatchQueue(label: "lumo.code.sessions", qos: .utility)
    private var dirty = false
    private var saveTask: Task<Void, Never>?

    private struct Payload: Codable {
        var selections: [String: CodeModelSelection]
        var logs: [String: [CodeLogLine]]
    }

    private var fileURL: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return d.appendingPathComponent("code_sessions.json")
    }

    private init() {
        guard let data = try? Data(contentsOf: fileURL),
              let p = try? JSONDecoder().decode(Payload.self, from: data) else { return }
        selections = p.selections
        logs = p.logs
    }

    // MARK: 模型选择

    func selection(for id: UUID) -> CodeModelSelection? {
        selections[id.uuidString]
    }

    func setSelection(_ s: CodeModelSelection?, for id: UUID) {
        let key = id.uuidString
        if let s {
            if selections[key] == s { return }
            selections[key] = s
        } else {
            guard selections[key] != nil else { return }
            selections.removeValue(forKey: key)
        }
        scheduleSave()
    }

    // MARK: 输出日志

    func log(for id: UUID) -> [CodeLogLine] {
        logs[id.uuidString] ?? []
    }

    func append(_ line: CodeLogLine, to id: UUID) {
        let key = id.uuidString
        var arr = logs[key] ?? []
        arr.append(clipped(line))
        if arr.count > maxLines { arr.removeFirst(arr.count - maxLines) }
        logs[key] = arr
        scheduleSave()
    }

    func clearLog(for id: UUID) {
        let key = id.uuidString
        guard logs[key] != nil else { return }
        logs.removeValue(forKey: key)
        scheduleSave()
    }

    func copy(from: UUID, to: UUID) {
        let a = from.uuidString, b = to.uuidString
        var changed = false
        if let s = selections[a] { selections[b] = s; changed = true }
        if let l = logs[a] { logs[b] = l; changed = true }
        if changed { scheduleSave() }
    }

    func drop(id: UUID) {
        let key = id.uuidString
        var changed = false
        if selections.removeValue(forKey: key) != nil { changed = true }
        if logs.removeValue(forKey: key) != nil { changed = true }
        if changed { scheduleSave() }
    }

    /// 只保留还存在的会话（清空/导入后调用）
    func prune(keeping ids: Set<UUID>) {
        let keep = Set(ids.map { $0.uuidString })
        let before = selections.count + logs.count
        selections = selections.filter { keep.contains($0.key) }
        logs = logs.filter { keep.contains($0.key) }
        if selections.count + logs.count != before { scheduleSave() }
    }

    private func clipped(_ l: CodeLogLine) -> CodeLogLine {
        guard l.text.count > maxLineChars else { return l }
        var c = l
        c.text = String(l.text.prefix(maxLineChars))
            + "\n…（共 \(l.text.count) 字符，已截断显示）"
        return c
    }

    // MARK: 落盘（防抖 0.9s，写盘放到后台）

    private func scheduleSave() {
        dirty = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        guard dirty else { return }
        dirty = false
        var sel = selections
        var lg = logs
        if lg.count > maxSessions {
            let ordered = lg.sorted {
                ($0.value.last?.at ?? .distantPast) > ($1.value.last?.at ?? .distantPast)
            }
            let keep = Set(ordered.prefix(maxSessions).map { $0.key })
            lg = lg.filter { keep.contains($0.key) }
            sel = sel.filter { keep.contains($0.key) }
        }
        let snapshot = Payload(selections: sel, logs: lg)
        let url = fileURL
        disk.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - 与 ChatEngine 的单点桥接

/// 编程页只用这两个入口：send / cancel（retry 复用 regenerate）。
/// ChatEngine 的接口若有调整，只需要改这里一处。
@MainActor
enum CodeEngine {
    static var running: Bool { ChatEngine.shared.running }

    /// 把文本交给 ChatEngine.shared.send 走完整的模型 + 工具循环
    @discardableResult
    static func send(_ st: AppState, text: String) -> Bool {
        let engine = ChatEngine.shared
        guard !engine.running else { return false }
        let keep = engine.draft          // 保住对话页未发送的草稿
        engine.draft = text
        engine.send(st)
        if engine.draft.isEmpty { engine.draft = keep }
        return true
    }

    /// 打断当前任务
    static func cancel(_ st: AppState) {
        ChatEngine.shared.stop(st)
    }

    /// 重跑最后一条任务
    static func retry(_ st: AppState) {
        ChatEngine.shared.regenerate(st)
    }
}
