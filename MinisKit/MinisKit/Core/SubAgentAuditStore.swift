import Foundation
import Combine

// MARK: - 子任务安全摘要的持久化
//
// 这里保存的是「安全摘要」：只有工具名、起止时间、耗时、状态、已核验的 work/ 交付路径、
// 每轮 token 与策略说明；不保存提示词、对话内容、工具原始输出，也没有任何绝对路径。
// 文件放在 Application Support/AgentAudit/ 下（work/ 之外），单个 JSON 数组，最多 60 条。

@MainActor
final class AgentAuditStore: ObservableObject {
    static let shared = AgentAuditStore()

    @Published private(set) var records: [AgentAuditRecord] = []

    private let limit = 60
    private let fm = FileManager.default
    private let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("AgentAudit", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private var fileURL: URL { dir.appendingPathComponent("summaries.json") }

    private var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    init() { load() }

    /// 从 SubTask 生成安全摘要记录（不含 prompt / transcript / 原始输出）
    func record(for task: SubTask) -> AgentAuditRecord {
        AgentAuditRecord(
            id: task.id,
            title: AgentAuditKit.desensitize(task.title, limit: 60),
            state: task.state.rawValue,
            startedAt: task.startedAt,
            finishedAt: task.finishedAt,
            elapsed: task.elapsed,
            allowedTools: task.effectiveTools,
            policy: task.policy,
            tools: task.toolAudit,
            rounds: task.roundUsage,
            deliverables: task.deliverables,
            summary: task.auditSummary)
    }

    /// 保存 / 更新一个子任务的安全摘要
    func save(_ task: SubTask) {
        let rec = record(for: task)
        if let i = records.firstIndex(where: { $0.id == rec.id }) {
            records[i] = rec
        } else {
            records.insert(rec, at: 0)
        }
        if records.count > limit { records.removeLast(records.count - limit) }
        persist()
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? decoder.decode([AgentAuditRecord].self, from: data)
        else { return }
        records = Array(list.prefix(limit))
    }

    func remove(id: UUID) {
        records.removeAll { $0.id == id }
        persist()
    }

    func clear() {
        records = []
        try? fm.removeItem(at: fileURL)
    }

    /// 同目录临时文件 + 原子替换，写失败不留半截文件
    private func persist() {
        guard let data = try? encoder.encode(records) else { return }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".tmp-\(UUID().uuidString)")
        do {
            try data.write(to: tmp, options: [])
            if fm.fileExists(atPath: fileURL.path) {
                _ = try fm.replaceItemAt(fileURL, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: fileURL)
            }
        } catch {
            try? fm.removeItem(at: tmp)
        }
    }
}
