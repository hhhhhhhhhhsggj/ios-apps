import Foundation
import Combine

// MARK: - 插件配置（只写有静态依据的字段）

/// 一个配置项。来源一律是插件 npm 包里真实发布的东西（schemastery Config / cordis.patch.yml / client.d.ts），
/// 没有依据的字段一个都不加。
struct DSHConfigField: Identifiable, Hashable {
    enum Kind: Hashable {
        case number(min: Double, max: Double, integer: Bool)
        case text(maxLength: Int)
        case choice([String])
    }

    var id: String { key }
    var key: String
    var label: String
    var kind: Kind
    /// 插件自己声明的默认值（来自源码里的 `.default(...)`）
    var defaultValue: String
    var note: String
}

/// 一个插件的配置表。
struct DSHConfigSchema {
    /// 依据（给用户/模型看的出处，写清楚是哪个包哪个版本）
    var basis: String
    var fields: [DSHConfigField]
}

struct DSHConfigValues {
    var values: [String: String]
    var savedAt: Date?
    var dirty = false
}

/// 本机保存的插件配置（Documents/dsh/config/<插件目录名>.json）。
/// 边界：
///   - 只在用户点「保存」时写盘，绝不自动写；
///   - 只保存插件公开声明的非敏感配置项（数值 / 枚举 / provider / model 名），不碰任何密钥、token、账号；
///   - Lumo 没有 DSH 的 profile / cordis.patch.yml，所以这份记录不会被伪装成「已经在宿主里生效」。
enum DSHConfigStore {
    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dsh", isDirectory: true)
            .appendingPathComponent("config", isDirectory: true)
    }

    /// 同一个 <插件>.json 里可选的 `web` 段（由 Core/DSHWeb.swift 的 DSHWebRouteScanner 读）：
    ///   { "web": { "routes": ["GET /plugins/<id>/…"], "base": "http://127.0.0.1:PORT", "allowWrite": false } }
    /// 这里只声明形状：routes 是用户明确写下的受限路由，base 必须是本机回环（否则兼容层拒绝转发），
    /// allowWrite 默认 false；写方法（POST/PUT）每次转发前还要用户在界面上确认一次。
    static var webConfigNote = "admin-only: web.routes / web.base(仅本机回环) / web.allowWrite(默认 false，写方法仍需逐次用户确认)"

    static func fileURL(_ plugin: DSHWebPlugin) -> URL {
        let safe = plugin.id.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return root.appendingPathComponent(safe + ".json")
    }

    /// 只对静态核对过的「包名 + 版本」给配置表；没核对过就不给界面，也不编默认值。
    static func schema(for plugin: DSHWebPlugin) -> DSHConfigSchema? {
        let name = plugin.packageName.isEmpty ? plugin.id : plugin.packageName
        let version = plugin.version
        guard name == "dsh-emotion" else { return nil }
        // 0.4.x 的 Config 才含 expressionStyle（v0.4.0 引入）；更低版本没核对过，不给界面。
        guard version.hasPrefix("0.4.") else { return nil }

        // 静态核对：registry.npmjs.org/dsh-emotion@0.4.1 → lib/index.js 的
        //   export const Config = sz.object({
        //     decayPerHour: sz.number().default(0.15),
        //     llmRecheckEvery: sz.number().default(6),
        //     expressionStyle: sz.union(['subtle','explicit','off']).default('subtle'),
        //     llmProvider: sz.string().default('minimax'),
        //     llmModel: sz.string().default('MiniMax-M2'),
        //   })
        // 包内 cordis.patch.yml 的 bundle patch id 是 emotion（README 的配置段与它一致）。
        return DSHConfigSchema(
            basis: "dsh-emotion@\(version) 的 schemastery Config（lib/index.js）与 cordis.patch.yml",
            fields: [
                DSHConfigField(key: "decayPerHour", label: "每小时衰减",
                               kind: .number(min: 0, max: 1, integer: false), defaultValue: "0.15",
                               note: "每小时向中性回归的速率（README：0~1）"),
                DSHConfigField(key: "llmRecheckEvery", label: "LLM 复核间隔（轮）",
                               kind: .number(min: 1, max: 1000, integer: true), defaultValue: "6",
                               note: "每 N 轮最多一次 LLM 复核"),
                DSHConfigField(key: "expressionStyle", label: "表达风格",
                               kind: .choice(["subtle", "explicit", "off"]), defaultValue: "subtle",
                               note: "subtle 情绪显著时注入一行 / explicit 始终注入 / off 不注入，仅内部记录"),
                DSHConfigField(key: "llmProvider", label: "LLM 复核 provider",
                               kind: .text(maxLength: 64), defaultValue: "minimax",
                               note: "只用 profile 里已有的路由名，不在这里填密钥"),
                DSHConfigField(key: "llmModel", label: "LLM 复核模型",
                               kind: .text(maxLength: 64), defaultValue: "MiniMax-M2",
                               note: "复核情绪的模型名")
            ])
    }

    /// 读已保存的值；没保存过就用插件自己声明的默认值（不写盘）。
    static func load(_ plugin: DSHWebPlugin, schema: DSHConfigSchema) -> DSHConfigValues {
        let defaults = Dictionary(uniqueKeysWithValues: schema.fields.map { ($0.key, $0.defaultValue) })
        guard let data = try? Data(contentsOf: fileURL(plugin)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let saved = obj["values"] as? [String: Any] else {
            return DSHConfigValues(values: defaults, savedAt: nil, dirty: false)
        }
        var values = defaults
        for f in schema.fields {
            if let raw = saved[f.key] as? String, !raw.isEmpty { values[f.key] = raw }
            else if let num = saved[f.key] as? NSNumber { values[f.key] = num.stringValue }
        }
        var at: Date?
        if let t = obj["savedAt"] as? Double { at = Date(timeIntervalSince1970: t) }
        return DSHConfigValues(values: values, savedAt: at, dirty: false)
    }

    enum SaveError: LocalizedError {
        case invalid(key: String, reason: String)
        case write(String)

        var errorDescription: String? {
            switch self {
            case .invalid(let key, let reason): return "\(key) ：\(reason)"
            case .write(let msg): return "写盘失败：\(msg)"
            }
        }
    }

    /// 校验（按插件 schema 的真实类型/范围）；不合法就返回第一条问题，绝不偷偷改值后保存。
    static func validate(_ values: [String: String], schema: DSHConfigSchema) -> SaveError? {
        for f in schema.fields {
            let raw = (values[f.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch f.kind {
            case .number(let min, let max, let integer):
                guard let n = Double(raw), n.isFinite else { return .invalid(key: f.key, reason: "需要数字") }
                if integer && n != n.rounded() { return .invalid(key: f.key, reason: "需要整数") }
                if n < min || n > max { return .invalid(key: f.key, reason: "取值要在 \(min) ~ \(max) 之间") }
            case .text(let maxLength):
                guard !raw.isEmpty else { return .invalid(key: f.key, reason: "不能为空") }
                if raw.count > maxLength { return .invalid(key: f.key, reason: "最多 \(maxLength) 个字符") }
            case .choice(let options):
                guard options.contains(raw) else {
                    return .invalid(key: f.key, reason: "只能是 " + options.joined(separator: " / "))
                }
            }
        }
        return nil
    }

    /// 用户明确点保存时才调用。只写 schema 里的字段（白名单），不写别的。
    @discardableResult
    static func save(_ plugin: DSHWebPlugin, schema: DSHConfigSchema, values: [String: String]) -> Result<DSHConfigValues, SaveError> {
        if let problem = validate(values, schema: schema) { return .failure(problem) }
        var clean: [String: Any] = [:]
        for f in schema.fields {
            clean[f.key] = (values[f.key] ?? f.defaultValue).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let payload: [String: Any] = [
            "plugin": plugin.id,
            "packageName": plugin.packageName,
            "version": plugin.version,
            "basis": schema.basis,
            "values": clean,
            "savedAt": Date().timeIntervalSince1970,
            "scope": "lumo-local-only"
        ]
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: fileURL(plugin), options: .atomic)
        } catch {
            return .failure(.write(error.localizedDescription))
        }
        return .success(DSHConfigValues(values: values, savedAt: Date(), dirty: false))
    }

    /// 给用户复制到真实 DSH profile 的片段：格式照 dsh-emotion 包里的 cordis.patch.yml（insert + id emotion）。
    static func patchSnippet(values: [String: String], schema: DSHConfigSchema) -> String {
        var lines = ["- insert:", "    - id: emotion", "      name: dsh-emotion", "      config:"]
        for f in schema.fields {
            let raw = (values[f.key] ?? f.defaultValue).trimmingCharacters(in: .whitespacesAndNewlines)
            switch f.kind {
            case .number:
                lines.append("        \(f.key): \(raw)")
            case .choice, .text:
                lines.append("        \(f.key): \(raw)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// 配置界面用的状态（@MainActor）。读取在 init，写盘只发生在 save()。
@MainActor
final class DSHConfigModel: ObservableObject {
    let plugin: DSHWebPlugin
    let schema: DSHConfigSchema
    @Published var values: [String: String]
    @Published var dirty = false
    @Published var savedAt: Date?
    @Published var error: String?
    @Published var savedNote = ""

    init(plugin: DSHWebPlugin, schema: DSHConfigSchema) {
        self.plugin = plugin
        self.schema = schema
        let loaded = DSHConfigStore.load(plugin, schema: schema)
        self.values = loaded.values
        self.savedAt = loaded.savedAt
    }

    var snippet: String { DSHConfigStore.patchSnippet(values: values, schema: schema) }

    func resetToDefaults() {
        var next: [String: String] = [:]
        for f in schema.fields { next[f.key] = f.defaultValue }
        values = next
        dirty = true
        error = nil
    }

    /// 只有用户点「保存」才走到这里。
    func save() {
        error = nil
        savedNote = ""
        switch DSHConfigStore.save(plugin, schema: schema, values: values) {
        case .failure(let e):
            error = e.errorDescription ?? "保存失败"
        case .success(let saved):
            values = saved.values
            savedAt = saved.savedAt
            dirty = false
            savedNote = "已保存到本机 Documents/dsh/config/\(plugin.id).json（只在本机生效，Lumo 不会把它当成宿主已加载）"
        }
    }
}
