import Foundation

/// 记忆系统：GLOBAL.md + 每日日志，格式对齐 Minis
@MainActor
final class MemoryStore: ObservableObject {
    static let shared = MemoryStore()

    @Published var global = ""
    @Published var dailies: [(name: String, text: String)] = []

    private let fm = FileManager.default
    let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("memory", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    var globalURL: URL { dir.appendingPathComponent("GLOBAL.md") }

    init() { reload() }

    func reload() {
        global = (try? String(contentsOf: globalURL, encoding: .utf8)) ?? ""
        var list: [(String, String)] = []
        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension == "md" && f.lastPathComponent != "GLOBAL.md" {
                let t = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
                list.append((f.deletingPathExtension().lastPathComponent, t))
            }
        }
        dailies = list.sorted { $0.0 > $1.0 }
    }

    // MARK: 写入

    func appendDaily(_ text: String) {
        let name = Self.dayName(Date())
        let u = dir.appendingPathComponent("\(name).md")
        let old = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
        let stamp = Self.timeStamp(Date())
        let block = "## \(stamp)\n\(text)\n\n"
        try? (block + old).write(to: u, atomically: true, encoding: .utf8)
        reload()
    }

    func writeGlobal(_ text: String) {
        try? text.write(to: globalURL, atomically: true, encoding: .utf8)
        reload()
    }

    func appendGlobal(_ text: String) {
        let old = (try? String(contentsOf: globalURL, encoding: .utf8)) ?? ""
        let block = "\n## \(Self.dayName(Date()))\n\(text)\n"
        try? (old + block).write(to: globalURL, atomically: true, encoding: .utf8)
        reload()
    }

    // MARK: 检索

    func search(_ keywords: [String], scope: String) -> String {
        var pool: [(String, String)] = []
        if scope != "daily" { pool.append(("GLOBAL", global)) }
        if scope != "global" { pool += dailies.map { ($0.name, $0.text) } }

        guard ["global", "daily", "all"].contains(scope) else { return "error: scope 仅支持 all、daily、global" }
        guard pool.contains(where: { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return "所选范围尚无已保存的记忆。聊天历史不会自动写入；用户可在任务 → 记忆中保存，或明确要求 memory_write。"
        }
        var hits: [String] = []
        for (name, text) in pool {
            for line in text.components(separatedBy: "\n") {
                if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                let lower = line.lowercased()
                if !keywords.isEmpty &&
                   !keywords.allSatisfy({ lower.contains($0.lowercased()) }) { continue }
                hits.append("[\(name)] \(line)")
                if hits.count >= 200 { return hits.joined(separator: "\n") + "\n（仅返回前 200 条）" }
            }
        }
        return hits.isEmpty ? "（无匹配记忆）" : hits.joined(separator: "\n")
    }

    static func dayName(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func timeStamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}

// MARK: - 记忆工具

extension ToolRunner {
    static let memorySpecs: [ToolSpec] = [
        ToolSpec(name: "memory_write",
                 description: "把一条记忆写入今日日志（YYYY-MM-DD.md）。用于记录用户偏好、项目约定、重要事实。",
                 parameters: [
                    "content": ["type": "string", "description": "记忆内容，简洁的 Markdown"],
                    "global": ["type": "boolean", "description": "是否写入 GLOBAL.md（长期偏好），默认 false"]
                 ],
                 required: ["content"]),

        ToolSpec(name: "memory_get",
                 description: "按关键词检索记忆。",
                 parameters: [
                    "keywords": ["type": "string", "description": "空格分隔的关键词"],
                    "scope": ["type": "string", "description": "daily / global / all，默认 all"]
                 ],
                 required: [])
    ]
}
