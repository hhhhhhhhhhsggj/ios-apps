import Foundation

// MARK: - 按技能 / 按会话的启用状态
//
// 语义：
//   · 全局：默认全部启用；停用的目录名记在 globalDisabled 里。
//   · 会话：sessionOverrides[会话 UUID][目录名] = true/false，覆盖全局。
//     没有记录 = 跟随全局。
//   · 停用只影响「能不能被读出来用」：目录和版本记录原样保留，随时能再启用。
//   · 落盘在 Documents/skill-activation.json（atomic 写）。读不到 / 解析失败 → 当作全启用，不崩。

struct LumoSkillActivation: Codable, Equatable, Sendable {
    var globalDisabled: [String] = []
    var sessionOverrides: [String: [String: Bool]] = [:]

    // MARK: 查询

    func isGloballyEnabled(_ dir: String) -> Bool {
        !globalDisabled.contains(dir)
    }

    func override(_ dir: String, in session: UUID) -> Bool? {
        sessionOverrides[session.uuidString]?[dir]
    }

    /// 该技能在这个会话里能不能用。session == nil → 只看全局。
    func isEnabled(_ dir: String, in session: UUID?) -> Bool {
        guard let session = session else { return isGloballyEnabled(dir) }
        if let v = override(dir, in: session) { return v }
        return isGloballyEnabled(dir)
    }

    func disabledCount(in session: UUID) -> Int {
        sessionOverrides[session.uuidString]?.values.filter { $0 == false }.count ?? 0
    }

    // MARK: 修改（纯函数，返回新的值）

    func settingGlobal(_ dir: String, enabled: Bool) -> LumoSkillActivation {
        var copy = self
        copy.globalDisabled.removeAll { $0 == dir }
        if !enabled {
            copy.globalDisabled.append(dir)
            copy.globalDisabled.sort()
        }
        return copy
    }

    /// enabled == nil 表示清掉这一条会话覆盖，回到「跟随全局」。
    func settingSession(_ dir: String, enabled: Bool?, in session: UUID) -> LumoSkillActivation {
        var copy = self
        let key = session.uuidString
        var map = copy.sessionOverrides[key] ?? [:]
        if let enabled = enabled { map[dir] = enabled } else { map.removeValue(forKey: dir) }
        if map.isEmpty { copy.sessionOverrides.removeValue(forKey: key) } else { copy.sessionOverrides[key] = map }
        return copy
    }

    func clearingSession(_ session: UUID) -> LumoSkillActivation {
        var copy = self
        copy.sessionOverrides.removeValue(forKey: session.uuidString)
        return copy
    }

    /// 技能被删掉后，把它的记录从启用状态里清掉（避免同名新技能继承旧的停用状态）。
    func pruning(known: Set<String>) -> LumoSkillActivation {
        var copy = self
        copy.globalDisabled.removeAll { !known.contains($0) }
        for (k, var map) in copy.sessionOverrides {
            map = map.filter { known.contains($0.key) }
            if map.isEmpty { copy.sessionOverrides.removeValue(forKey: k) } else { copy.sessionOverrides[k] = map }
        }
        return copy
    }
}

/// 落盘读写（纯文件，不依赖 SwiftUI）
final class LumoSkillActivationFile {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    func load() -> LumoSkillActivation {
        guard let data = try? Data(contentsOf: url), data.count <= 2_000_000 else { return LumoSkillActivation() }
        guard let decoded = try? JSONDecoder().decode(LumoSkillActivation.self, from: data) else { return LumoSkillActivation() }
        return decoded
    }

    @discardableResult
    func save(_ state: LumoSkillActivation) -> Bool {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(state) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

/// 会话启用 / 路由提示的文案（纯文本，无副作用）
enum LumoSkillRouting {
    /// 一行短说明：把 description 压成单行并截断（绝不发正文）
    static func shortDesc(_ raw: String) -> String {
        let oneLine = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard oneLine.count > LumoSkillLimits.maxRoutingDescChars else { return oneLine }
        return String(oneLine.prefix(LumoSkillLimits.maxRoutingDescChars)) + "…"
    }

    /// 拼提示：只列「模型可以自己挑」的技能（disable-model-invocation 的不列），
    /// 只给目录名 + 一句短说明，正文一律不进提示。
    static func hint(skills: [Skill]) -> String {
        let invocable = skills.filter { !$0.disableModelInvocation }
        guard !invocable.isEmpty else { return "" }
        var lines: [String] = ["本会话可用技能（需要时用 skill_read 读正文，不要把整篇复述出来）："]
        var used = lines[0].count
        var listed = 0
        for s in invocable {
            guard listed < LumoSkillLimits.maxRoutingSkills else { break }
            let d = shortDesc(s.desc)
            let line = d.isEmpty ? "- \(s.name)" : "- \(s.name)：\(d)"
            if listed > 0 && used + line.count + 1 > LumoSkillLimits.maxRoutingChars { break }
            lines.append(line)
            used += line.count + 1
            listed += 1
        }
        if listed < invocable.count {
            lines.append("（还有 \(invocable.count - listed) 个没列出，用 skill_list 查看）")
        }
        return lines.joined(separator: "\n")
    }
}
