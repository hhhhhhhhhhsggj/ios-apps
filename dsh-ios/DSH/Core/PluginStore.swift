import Foundation
import Combine

struct MarketItem: Identifiable, Codable, Hashable {
    var id: String { name }
    var name: String
    var title: String
    var desc: String
    var category: String
    var version: String
}

@MainActor
final class PluginStore: ObservableObject {
    static let shared = PluginStore()

    @Published var items: [MarketItem] = []
    @Published var loading = false
    @Published var error: String?
    @Published var updated: Date?

    private var cacheURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("market.json")
    }

    private static let sources = [
        "https://awesome-dsh-plugin.com/index.json",
        "https://dshmarket.com/index.json"
    ]

    func loadIfNeeded() async {
        guard items.isEmpty else { return }
        if let d = try? Data(contentsOf: cacheURL), parse(d) { return }
        await refresh()
    }

    func refresh() async {
        loading = true
        error = nil
        defer { loading = false }

        for s in Self.sources {
            guard let u = URL(string: s) else { continue }
            var req = URLRequest(url: u)
            req.timeoutInterval = 45
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               data.count > 100_000,
               parse(data) {
                try? data.write(to: cacheURL, options: .atomic)
                return
            }
        }
        error = items.isEmpty ? "索引下载失败" : "刷新失败，仍在用缓存"
    }

    @discardableResult
    private func parse(_ data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["plugins"] as? [[String: Any]] else { return false }

        var out: [MarketItem] = []
        for p in raw {
            guard let name = p["name"] as? String else { continue }
            let descDict = p["description"] as? [String: Any]
            let zh = descDict?["zh"] as? String ?? ""
            let en = descDict?["en"] as? String ?? ""
            let meta = p["metadata"] as? [String: Any]
            let versions = p["versions"] as? [[String: Any]] ?? []
            out.append(MarketItem(
                name: name,
                title: p["title"] as? String ?? name,
                desc: zh.isEmpty ? en : zh,
                category: meta?["category"] as? String ?? "other",
                version: versions.last?["version"] as? String ?? ""))
        }
        guard !out.isEmpty else { return false }
        items = out
        updated = Date()
        return true
    }

    /// 下载插件的浏览器端代码
    func fetchClient(_ name: String) async -> String? {
        let paths = ["lib/client.js", "client.js", "dist/client.js", "lib/index.js"]
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        for p in paths {
            guard let u = URL(string: "https://cdn.jsdelivr.net/npm/\(enc)/\(p)")
            else { continue }
            var req = URLRequest(url: u)
            req.timeoutInterval = 30
            if let (d, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let s = String(data: d, encoding: .utf8),
               s.contains("__ModuleLoader__") || s.contains("factory") {
                return s
            }
        }
        return nil
    }
}
