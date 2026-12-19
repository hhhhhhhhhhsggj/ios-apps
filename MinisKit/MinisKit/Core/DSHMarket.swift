import Foundation
import Combine

// MARK: - 市场条目

struct DSHPlugin: Identifiable, Codable, Hashable {
    var id: String { name }
    var name: String
    var title: String
    var desc: String
    var category: String
    var homepage: String
    var repo: String
    var version: String
    /// 是否发布在 npm（可用 dsh plugin add 装）
    var onNpm: Bool

    /// 真实 dsh CLI 的装法（dsh-Go docs/plugins/hosts.md：`dsh plugin --profile web add <包名>`）
    var installCommand: String { "dsh plugin --profile web add \(name)" }
}

/// DeepSeek Harness 插件市场（format-1 index）
@MainActor
final class DSHMarket: ObservableObject {
    static let shared = DSHMarket()

    @Published var plugins: [DSHPlugin] = []
    @Published var loading = false
    @Published var error: String?
    @Published var updated: Date?

    private var loaded = false

    private var cacheURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dsh_index.json")
    }

    private static let sources = [
        "https://awesome-dsh-plugin.com/index.json",
        "https://dshmarket.com/index.json"
    ]

    /// 首次进入时加载：优先用本地缓存，没有就联网
    func loadIfNeeded() async {
        guard !loaded else { return }
        loaded = true
        if parseCache() { return }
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
               data.count > 100_000 {
                try? data.write(to: cacheURL, options: .atomic)
                if parse(data) { return }
            }
        }
        error = plugins.isEmpty ? "下载失败，检查网络后重试" : "刷新失败，仍在用缓存"
    }

    @discardableResult
    private func parseCache() -> Bool {
        guard let d = try? Data(contentsOf: cacheURL) else { return false }
        return parse(d)
    }

    @discardableResult
    private func parse(_ data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["plugins"] as? [[String: Any]] else {
            error = "索引格式不认识"
            return false
        }

        var out: [DSHPlugin] = []
        out.reserveCapacity(raw.count)

        for p in raw {
            guard let name = p["name"] as? String else { continue }
            let repo = ((p["repository"] as? [String: Any])?["url"] as? String) ?? ""

            let versions = p["versions"] as? [[String: Any]] ?? []
            let latest = versions.last
            let ver = latest?["version"] as? String ?? ""
            let srcType = (latest?["source"] as? [String: Any])?["type"] as? String ?? ""

            let descDict = p["description"] as? [String: Any]
            let zh = descDict?["zh"] as? String ?? ""
            let en = descDict?["en"] as? String ?? ""

            let meta = p["metadata"] as? [String: Any]
            let cat = meta?["category"] as? String ?? "other"

            out.append(DSHPlugin(
                name: name,
                title: p["title"] as? String ?? name,
                desc: zh.isEmpty ? en : zh,
                category: cat,
                homepage: p["homepage"] as? String ?? "",
                repo: repo,
                version: ver,
                onNpm: srcType == "npm"))
        }

        guard !out.isEmpty else {
            error = "索引里没有插件"
            return false
        }
        plugins = out
        updated = Date()
        return true
    }

    /// 分类中文名
    static func categoryLabel(_ key: String) -> String {
        let map = [
            "agi": "AGI 探索", "ui": "界面", "workflow": "工作流",
            "model": "模型", "models": "模型", "tool": "工具", "tools": "工具",
            "memory": "记忆", "search": "搜索", "code": "编码",
            "data": "数据", "media": "媒体", "dev": "开发",
            "integration": "集成", "theme": "主题", "fun": "趣味"
        ]
        return map[key.lowercased()] ?? key
    }
}
