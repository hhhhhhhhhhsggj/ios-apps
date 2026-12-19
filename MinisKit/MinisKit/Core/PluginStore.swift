import SwiftUI
import Combine

@MainActor
final class PluginStore: ObservableObject {
    static let shared = PluginStore()

    @Published var plugins: [Plugin] = []
    @Published var lastError: String?
    /// 加载失败的文件与原因（插件状态列表用）
    @Published var failures: [String] = []

    let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory,
                                         in: .userDomainMask)[0]
            .appendingPathComponent("plugins", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() {
        seedBuiltins()
        load()
    }

    // MARK: 加载

    func load() {
        let fm = FileManager.default
        var list: [Plugin] = []
        var bad: [String] = []
        guard let files = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) else {
            plugins = []; refreshRegistry(); return
        }
        for f in files where f.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: f) else { continue }
            do {
                var p = try JSONDecoder().decode(Plugin.self, from: data)
                p.fileName = f.lastPathComponent
                if p.id.uuidString.isEmpty { p.id = UUID() }
                list.append(p)
            } catch {
                let m = "\(f.lastPathComponent): \(error.localizedDescription)"
                lastError = m
                bad.append(m)
            }
        }
        failures = bad
        plugins = list.sorted { $0.name < $1.name }
        refreshRegistry()
    }

    /// 把启用的插件的工具同步到全局注册表
    private func refreshRegistry() {
        var tools: [PluginTool] = []
        for p in plugins where p.enabled {
            tools += p.tools
        }
        PluginRegistry.update(tools: tools)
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
            try data.write(to: url, options: .atomic)
            if let i = plugins.firstIndex(where: { $0.id == plugin.id }) {
                plugins[i] = plugin
            } else {
                plugins.append(plugin)
            }
            lastError = nil
            refreshRegistry()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func delete(_ p: Plugin) {
        let url = dir.appendingPathComponent(p.fileName)
        try? FileManager.default.removeItem(at: url)
        plugins.removeAll { $0.id == p.id }
        refreshRegistry()
    }

    func toggle(_ p: Plugin) {
        if let i = plugins.firstIndex(where: { $0.id == p.id }) {
            plugins[i].enabled.toggle()
            // 只写回文件，不重建 fileName
            let url = dir.appendingPathComponent(p.fileName)
            var forFile = plugins[i]
            forFile.fileName = ""
            if let d = try? JSONEncoder().encode(forFile) {
                try? d.write(to: url, options: .atomic)
            }
            refreshRegistry()
        }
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
