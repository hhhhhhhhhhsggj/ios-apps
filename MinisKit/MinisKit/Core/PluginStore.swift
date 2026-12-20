import SwiftUI
import Combine

// MARK: - 运行健康 / 冲突（失败隔离用）

struct ToolHealth: Identifiable, Hashable {
    var id: String { key }
    /// "插件文件/工具名"
    var key: String
    var owner: String
    var tool: String
    /// 连续硬失败次数（成功一次就归零）
    var failures: Int
    var lastMessage: String
    var lastAt: Date
    /// 本次运行内已暂停交给模型
    var quarantined: Bool
}

struct ToolConflict: Identifiable, Hashable {
    var id: String { key }
    var key: String
    var owner: String
    var tool: String
    var reason: String
}

@MainActor
final class PluginStore: ObservableObject {
    static let shared = PluginStore()

    /// 连续失败多少次后暂停这个工具（只暂停，不删文件）
    static let failureThreshold = 3

    @Published var plugins: [Plugin] = []
    @Published var lastError: String?
    /// 加载失败的文件与原因（插件状态列表用）
    @Published var failures: [String] = []
    /// 空草稿 / 坏文件：只列出来，删不删由用户点
    @Published var drafts: [DraftCandidate] = []
    /// 模型最终看不到的插件工具（重名被挤掉 / 失败被暂停）
    @Published var shadowed: [ToolConflict] = []
    /// 本次运行的失败计数与暂停状态（不落盘：重启 App 自动清空）
    @Published var health: [ToolHealth] = []
    @Published var quarantined: Set<String> = []
    /// 最近一次回滚 / 清理 / 隔离动作的结果说明
    @Published var lastNote: String?

    let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory,
                                         in: .userDomainMask)[0]
            .appendingPathComponent("plugins", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// 插件版本记录（不自动清理；删旧版本只能由用户点）
    let revisions: RevisionStore = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("plugin-revisions", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return RevisionStore(root: d)
    }()

    init() {
        seedBuiltins()
        load()
    }

    static func key(owner: String, tool: String) -> String { owner + "/" + tool }

    // MARK: 加载

    func load() {
        let fm = FileManager.default
        var list: [Plugin] = []
        var bad: [String] = []
        var found: [DraftCandidate] = []

        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            plugins = []; failures = []; drafts = []; lastError = nil
            refreshRegistry()
            return
        }

        for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = f.lastPathComponent
            guard f.pathExtension.lowercased() == "json" else { continue }
            // lumo.config.json 之类的配置 / 说明文件不是插件，不当失败也不当草稿
            guard !PluginHygiene.isConfigFile(name) else { continue }

            guard let data = try? Data(contentsOf: f) else {
                bad.append("\(name): 读不到文件（权限或文件损坏）")
                continue
            }
            do {
                var p = try JSONDecoder().decode(Plugin.self, from: data)
                p.fileName = name
                if p.id.uuidString.isEmpty { p.id = UUID() }
                list.append(p)
                if let d = PluginHygiene.classify(fileName: name, data: data) { found.append(d) }
            } catch {
                bad.append("\(name): \(error.localizedDescription)")
                if let d = PluginHygiene.classify(fileName: name, data: data) { found.append(d) }
            }
        }

        failures = bad
        drafts = found.sorted { $0.fileName < $1.fileName }
        plugins = list.sorted { $0.name < $1.name }
        lastError = bad.last
        refreshRegistry()
    }

    /// 把启用的插件的工具同步到全局注册表。单条坏数据只在本地跳过，不拖累其它插件。
    private func refreshRegistry() {
        var tools: [PluginTool] = []
        var owners: [String: String] = [:]
        var blocked: [ToolConflict] = []

        for p in plugins where p.enabled {
            let owner = p.fileName.isEmpty ? p.name : p.fileName
            for t in p.tools {
                let k = Self.key(owner: owner, tool: t.name)
                let clean = t.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.isEmpty {
                    blocked.append(ToolConflict(key: k, owner: owner, tool: "(没有名字)",
                                                reason: "工具没有 name，无法注册，已跳过"))
                    continue
                }
                if quarantined.contains(k) {
                    let n = health.first { $0.key == k }?.failures ?? Self.failureThreshold
                    blocked.append(ToolConflict(key: k, owner: owner, tool: t.name,
                                                reason: "连续失败 \(n) 次，本次运行已暂停交给模型（文件没动，点「恢复」可重新启用）"))
                    continue
                }
                // 插件之间重名：同名只保留先注册的那个，后来的这个在这里就被挡住并写清原因
                if let first = owners[t.name], first != owner {
                    blocked.append(ToolConflict(key: k, owner: owner, tool: t.name,
                                                reason: "与 \(first) 里的同名工具重复：同名只保留先注册的那个，这个不会注册"))
                    continue
                }
                if owners[t.name] == nil { owners[t.name] = owner }
                tools.append(t)
            }
        }

        PluginRegistry.update(tools: tools, owners: owners)

        // 模型实际看到的工具名 = 内置去重后再并上注册表；同名时内置的赢。
        // 被内置工具挤掉的那些如实列出来，而不是让用户以为"装上就能用"。
        let visible = Set(ToolRunner.specs.map { $0.name })
        for t in tools {
            guard let owner = owners[t.name] else { continue }
            let k = Self.key(owner: owner, tool: t.name)
            if !visible.contains(t.name) {
                blocked.append(ToolConflict(key: k, owner: owner, tool: t.name,
                                            reason: "与内置工具同名：模型看到的是内置那个，这个同名工具不会生效——换个工具名"))
            }
        }
        shadowed = blocked.sorted { $0.key < $1.key }
    }

    // MARK: 运行失败隔离

    /// 每次插件工具调用结束都会走这里（PluginRunner 回调）。
    func recordRun(owner: String, tool: String, ok: Bool, message: String) {
        let k = Self.key(owner: owner, tool: tool)
        var h = health.first { $0.key == k }
            ?? ToolHealth(key: k, owner: owner, tool: tool, failures: 0,
                          lastMessage: "", lastAt: Date(), quarantined: false)
        h.lastAt = Date()
        if ok {
            h.failures = 0
            h.lastMessage = ""
            h.quarantined = false
        } else {
            h.failures += 1
            h.lastMessage = message
            if h.failures >= Self.failureThreshold {
                h.quarantined = true
                quarantined.insert(k)
            }
        }
        if let i = health.firstIndex(where: { $0.key == k }) { health[i] = h } else { health.append(h) }
        health.sort { $0.key < $1.key }

        if h.quarantined {
            refreshRegistry()
            lastNote = "「\(owner)」的 \(tool) 连续失败 \(h.failures) 次，本次运行已暂停交给模型；插件文件没有改动，点「恢复」可以立即重新交给模型。"
        }
    }

    func health(of p: Plugin) -> [ToolHealth] {
        let owner = p.fileName.isEmpty ? p.name : p.fileName
        return health.filter { $0.owner == owner }
    }

    /// 用户点「恢复」：清掉失败计数，重新交给模型
    func resume(key: String) {
        quarantined.remove(key)
        if let i = health.firstIndex(where: { $0.key == key }) {
            health[i].quarantined = false
            health[i].failures = 0
        }
        refreshRegistry()
        lastNote = "已恢复 \(key)：失败计数清零，重新交给模型；如果再连续失败 \(Self.failureThreshold) 次会再次暂停。"
    }

    func resumeAll() {
        let keys = Array(quarantined)
        quarantined.removeAll()
        for i in health.indices {
            health[i].quarantined = false
            health[i].failures = 0
        }
        refreshRegistry()
        lastNote = keys.isEmpty ? "没有被暂停的工具" : "已恢复 \(keys.count) 个被暂停的工具"
    }

    // MARK: 版本记录

    private func snapshotFile(_ fileName: String, label: String, reason: String) -> RevisionEntry? {
        guard !fileName.isEmpty else { return nil }
        let url = dir.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? revisions.snapshot(kind: .plugin, target: fileName,
                                       files: [fileName: data], label: label, reason: reason)
    }

    private func versionOnDisk(_ fileName: String) -> String? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(fileName)),
              let p = try? JSONDecoder().decode(Plugin.self, from: d) else { return nil }
        return p.version
    }

    func history(for fileName: String) -> [RevisionEntry] {
        revisions.history(kind: .plugin, target: fileName)
    }

    func history(for p: Plugin) -> [RevisionEntry] { history(for: p.fileName) }

    func allRevisions() -> [RevisionEntry] { revisions.allEntries(kind: .plugin) }

    static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    /// 回滚到某一版。回滚本身也先留一版，所以回滚可以再回滚回来。
    @discardableResult
    func rollback(to entry: RevisionEntry) -> String {
        guard entry.kind == .plugin else { return "这条记录不是插件版本，不能回滚到这里" }
        do {
            let payload = try revisions.payload(for: entry)
            guard let data = payload.files[entry.target] ?? payload.files.values.first else {
                return "回滚失败：快照里没有文件内容"
            }
            // 坏内容宁可不写：先验一遍能不能当插件读
            guard let decoded = try? JSONDecoder().decode(Plugin.self, from: data) else {
                return "回滚失败：快照内容不是合法插件 JSON，已保持现状"
            }
            _ = snapshotFile(entry.target, label: "回滚前 v\(versionOnDisk(entry.target) ?? "?")",
                             reason: "回滚前（方便再回滚回来）")
            try data.write(to: dir.appendingPathComponent(entry.target), options: .atomic)
            load()
            let msg = "已把 \(entry.target) 回滚到 \(entry.label)（v\(decoded.version)，\(decoded.tools.count) 个工具，记录于 \(Self.stampFormatter.string(from: entry.savedAt))）。回滚前的版本也留在版本记录里。"
            lastNote = msg
            return msg
        } catch {
            return "回滚失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func discardRevision(_ entry: RevisionEntry) -> String {
        let ok = revisions.discard(entry)
        let msg = ok ? "已删掉这条版本记录（\(entry.target) · \(entry.label)）" : "这条版本记录已经不在了"
        lastNote = msg
        return msg
    }

    // MARK: 空草稿清理（只在用户点之后）

    /// 只删传进来的文件名；每个文件先存版本记录，存不下来就不删。
    @discardableResult
    func cleanupDrafts(_ fileNames: [String]) -> String {
        let fm = FileManager.default
        var removed: [String] = []
        var failed: [String] = []

        for name in fileNames {
            guard PluginHygiene.isPluginFile(name) else {
                failed.append("\(name)（不是插件文件，已跳过）")
                continue
            }
            let url = dir.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else {
                failed.append("\(name)（文件已不在）")
                continue
            }
            guard snapshotFile(name, label: "清理草稿前", reason: "清理空草稿前") != nil else {
                failed.append("\(name)（版本记录没写成，先不删）")
                continue
            }
            do {
                try fm.removeItem(at: url)
                removed.append(name)
            } catch {
                failed.append("\(name)（\(error.localizedDescription)）")
            }
        }

        load()
        var msg = "已清理 \(removed.count) 个草稿" + (removed.isEmpty ? "" : "：" + removed.joined(separator: "、"))
        if !failed.isEmpty { msg += "；没删的：" + failed.joined(separator: "、") }
        msg += "。清理前的原始内容存在版本记录里，需要时可以回滚。"
        lastNote = msg
        return msg
    }

    // MARK: 增删改

    func save(_ p: Plugin) {
        var plugin = p
        if plugin.fileName.isEmpty {
            plugin.fileName = "\(plugin.name.replacingOccurrences(of: " ", with: "-"))-\(UUID().uuidString.prefix(4)).json"
        }
        let url = dir.appendingPathComponent(plugin.fileName)
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            // 不把 id/fileName 写进文件（保持文件干净）
            var forFile = plugin
            forFile.fileName = ""
            let data = try enc.encode(forFile)
            // 覆盖前留一版：内容相同就不重复记
            if let old = try? Data(contentsOf: url), old != data {
                snapshotFile(plugin.fileName,
                             label: "覆盖前 v\(versionOnDisk(plugin.fileName) ?? "?")",
                             reason: "覆盖保存前")
            }
            try data.write(to: url, options: .atomic)
            load()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func delete(_ p: Plugin) {
        if !p.fileName.isEmpty {
            _ = snapshotFile(p.fileName, label: "删除前 v\(p.version)", reason: "删除前（可从版本记录回滚）")
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(p.fileName))
        }
        let owner = p.fileName.isEmpty ? p.name : p.fileName
        health.removeAll { $0.owner == owner }
        quarantined = quarantined.filter { !$0.hasPrefix(owner + "/") }
        plugins.removeAll { $0.id == p.id }
        refreshRegistry()
        lastNote = p.fileName.isEmpty
            ? "已从列表移除（没有对应文件）"
            : "已删除 \(p.fileName)。删除前的文件内容存在版本记录里，需要时可以回滚。"
    }

    func toggle(_ p: Plugin) {
        guard let i = plugins.firstIndex(where: { $0.id == p.id }) else { return }
        _ = snapshotFile(plugins[i].fileName, label: "改开关前 v\(plugins[i].version)", reason: "改开关前")
        plugins[i].enabled.toggle()
        // 只写回文件，不重建 fileName
        let url = dir.appendingPathComponent(plugins[i].fileName)
        var forFile = plugins[i]
        forFile.fileName = ""
        if let d = try? JSONEncoder().encode(forFile) {
            try? d.write(to: url, options: .atomic)
        }
        refreshRegistry()
    }

    /// 从文件导入
    @discardableResult
    func importFile(_ url: URL) -> Result<Plugin, Error> {
        do {
            let data = try Data(contentsOf: url)
            var p = try JSONDecoder().decode(Plugin.self, from: data)
            if p.tools.isEmpty {
                throw NSError(domain: "plugin", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "插件里没有 tools"])
            }
            p.fileName = url.lastPathComponent
            p.enabled = true
            // 重名则加后缀
            var target = p.fileName
            var n = 1
            while FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(target).path) {
                n += 1
                target = "\(url.deletingPathExtension().lastPathComponent)-\(n).json"
            }
            p.fileName = target
            var forFile = p
            forFile.fileName = ""
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(forFile).write(to: dir.appendingPathComponent(target),
                                          options: .atomic)
            load()
            lastNote = "已导入 \(p.name) → \(target)"
            return .success(p)
        } catch {
            return .failure(error)
        }
    }

    // MARK: 内置示例

    private func seedBuiltins() {
        let fm = FileManager.default
        let existing = (try? fm.contentsOfDirectory(at: dir,
                                                    includingPropertiesForKeys: nil)) ?? []
        if !existing.isEmpty { return }

        let samples: [String: String] = [
            "weather.json": """
            {
              "name": "天气",
              "version": "1.0",
              "author": "Lumo",
              "description": "查城市天气（wttr.in，无需 Key）",
              "enabled": true,
              "tools": [
                {
                  "name": "weather",
                  "description": "查询某个城市当前天气与未来几天预报",
                  "params": { "city": "string: 城市名，如 北京 或 Tokyo" },
                  "required": ["city"],
                  "script": "var q = encodeURIComponent(args.city);\\nvar r = httpGet('https://wttr.in/' + q + '?format=3');\\nif (!r || r.length < 2) return '没查到天气，检查城市名或网络';\\nreturn r.trim();"
                }
              ]
            }
            """,
            "ip.json": """
            {
              "name": "网络信息",
              "version": "1.0",
              "author": "Lumo",
              "description": "查询当前公网 IP 与归属地",
              "enabled": true,
              "tools": [
                {
                  "name": "my_ip",
                  "description": "查询设备当前的公网 IP 和大致位置",
                  "params": {},
                  "required": [],
                  "script": "var a = httpGet('https://api.ipify.org?format=json');\\nvar ip = '';\\ntry { ip = JSON.parse(a).ip; } catch(e) { ip = a.trim(); }\\nvar b = httpGet('https://ipapi.co/' + ip + '/json/');\\nvar info = {};\\ntry { info = JSON.parse(b); } catch(e) {}\\nreturn 'IP: ' + ip + '\\n地区: ' + (info.city||'?') + ' ' + (info.country_name||'?') + '\\n运营商: ' + (info.org||'?');"
                }
              ]
            }
            """,
            "time.json": """
            {
              "name": "时间工具",
              "version": "1.0",
              "author": "Lumo",
              "description": "本地时间与时区换算（离线示例）",
              "enabled": true,
              "tools": [
                {
                  "name": "now_time",
                  "description": "返回设备当前日期时间",
                  "params": {},
                  "required": [],
                  "script": "var d = new Date();\\nfunction p(n){ return n < 10 ? '0'+n : ''+n; }\\nreturn d.getFullYear()+'-'+p(d.getMonth()+1)+'-'+p(d.getDate())+' '+p(d.getHours())+':'+p(d.getMinutes())+':'+p(d.getSeconds());"
                }
              ]
            }
            """
        ]

        for (name, json) in samples {
            try? json.write(to: dir.appendingPathComponent(name),
                            atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - 审计便捷入口（把 App 侧的真实状态喂给纯审计逻辑）

extension PluginAudit {
    static func report(for plugin: Plugin) -> PluginAuditReport {
        report(name: plugin.name,
               version: plugin.version,
               tools: plugin.tools.map { AuditToolInput(name: $0.name, script: $0.script) },
               canAbortScript: PluginRunner.canAbortScript,
               timeoutSeconds: PluginRunner.timeoutSeconds)
    }
}
