import Foundation

// MARK: - 思考强度目录（无 UI 依赖的纯类型）

/// 候选目录的来源：探测得到 / 由模型名推断 / 内置回退。
/// UI 只展示标记，不参与决策；缓存记录同一个值。
enum ReasoningEffortSource: String, Codable, CaseIterable, Sendable {
    case probed
    case inferred
    case fallback
    case plugin

    var label: String {
        switch self {
        case .probed:   return "探测"
        case .inferred: return "推断"
        case .fallback: return "回退"
        case .plugin:  return "DSH 插件"
        }
    }

    /// 说明文字给设置页/菜单脚注，避免把回退误当成服务商承诺。
    var detail: String {
        switch self {
        case .probed:   return "来自服务商返回的候选"
        case .inferred: return "按模型族推断的候选"
        case .fallback: return "内置八档候选"
        case .plugin:   return "来自 DSH 插件"
        }
    }
}

/// 内置八档。default 表示不发送 reasoning_effort，由服务端决定。
enum ReasoningEffortLevel: String, Codable, CaseIterable, Sendable {
    case `default`
    case none
    case minimal
    case low
    case medium
    case high
    case xhigh
    case ultra

    var wireValue: String { rawValue }

    /// 设置页 Picker 用完整名称
    var title: String {
        switch self {
        case .default: return "不设置"
        case .none:    return "关闭"
        case .minimal: return "极低"
        case .low:     return "低"
        case .medium:  return "中"
        case .high:    return "高"
        case .xhigh:   return "极高"
        case .ultra:   return "Ultra"
        }
    }

    /// 胶囊按钮用短标签
    var shortTitle: String {
        switch self {
        case .default: return "默认"
        case .none:    return "关"
        case .minimal: return "极低"
        case .low:     return "低"
        case .medium:  return "中"
        case .high:    return "高"
        case .xhigh:   return "极高"
        case .ultra:   return "Ultra"
        }
    }

    var detail: String {
        switch self {
        case .default: return "不发送 reasoning_effort"
        case .none:    return "显式关闭思考"
        case .minimal: return "极少思考，最快"
        case .low:     return "少量思考"
        case .medium:  return "均衡"
        case .high:    return "较长时间思考"
        case .xhigh:   return "极高；部分模型不支持"
        case .ultra:   return "服务商扩展值，建议先探测；不等于 xhigh"
        }
    }

    /// 0…5；default 没有强度概念，返回 nil
    var intensity: Int? {
        switch self {
        case .default: return nil
        case .none:    return 0
        case .minimal: return 1
        case .low:     return 2
        case .medium:  return 3
        case .high:    return 4
        case .xhigh, .ultra: return 5 // 共用最高视觉档，协议值不互相替换
        }
    }
}

/// 菜单/设置页的一行候选。id 就是发给服务商的词（default 不发送）。
struct ReasoningEffortOption: Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let shortTitle: String
    let detail: String
    /// 0…5，自定义词与 default 为 nil
    let intensity: Int?
    let isCustom: Bool
    let source: ReasoningEffortSource

    init(id: String,
         title: String,
         shortTitle: String,
         detail: String,
         intensity: Int? = nil,
         isCustom: Bool = false,
         source: ReasoningEffortSource = .fallback) {
        self.id = id
        self.title = title
        self.shortTitle = shortTitle
        self.detail = detail
        self.intensity = intensity
        self.isCustom = isCustom
        self.source = source
    }

    var isDefault: Bool { id == ReasoningEffortCatalog.defaultWord }

    /// nil 表示不写入请求体
    var wireValue: String? { isDefault ? nil : id }
}

// MARK: - 目录

enum ReasoningEffortCatalog {
    static let defaultWord = "default"
    static let maxWordLength = 24
    static let maxCustomWords = 8
    static let maxWords = 16

    /// 白名单清洗：只接受小写字母开头的 [a-z0-9._-] 短词。
    /// 任何空格、引号、换行、非 ASCII 或超长输入都视为无效，避免把任意文本拼进请求体。
    static func sanitizeWord(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.count <= maxWordLength else { return nil }
        var first = true
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let lower = v >= 97 && v <= 122
            let digit = v >= 48 && v <= 57
            if first {
                guard lower else { return nil }
                first = false
                continue
            }
            let dash = v == 45 || v == 95 || v == 46
            guard lower || digit || dash else { return nil }
        }
        return first ? nil : trimmed
    }

    /// 规范化到可发送词；无效或空值退回 default
    static func normalize(_ raw: String?) -> String {
        sanitizeWord(raw) ?? defaultWord
    }

    /// 写入请求体的值：default / 无效输入都返回 nil
    static func wireValue(_ raw: String?) -> String? {
        guard let word = sanitizeWord(raw), word != defaultWord else { return nil }
        return word
    }

    static func isCoreWord(_ word: String) -> Bool {
        ReasoningEffortLevel(rawValue: word) != nil
    }

    static func level(for word: String?) -> ReasoningEffortLevel? {
        guard let word = sanitizeWord(word) else { return nil }
        return ReasoningEffortLevel(rawValue: word)
    }

    static func intensity(for word: String?) -> Int? {
        level(for: word)?.intensity
    }

    static func title(for word: String?) -> String {
        if let level = level(for: word) { return level.title }
        return sanitizeWord(word) ?? ReasoningEffortLevel.default.title
    }

    static func shortTitle(for word: String?) -> String {
        if let level = level(for: word) { return level.shortTitle }
        guard let word = sanitizeWord(word) else { return ReasoningEffortLevel.default.shortTitle }
        return word.count > 6 ? String(word.prefix(6)) + "…" : word
    }

    /// 去重 + 清洗任意候选词（可含内置档），保留原始顺序并封顶
    static func sanitizeWords(_ raw: [String]) -> [String] {
        var out: [String] = []
        for item in raw {
            guard let word = sanitizeWord(item), !out.contains(word) else { continue }
            out.append(word)
            if out.count >= maxWords { break }
        }
        return out
    }

    /// 只保留服务商自定义词（去掉内置档与 default），供目录追加
    static func customWords(_ raw: [String]) -> [String] {
        var out: [String] = []
        for word in sanitizeWords(raw) {
            guard word != defaultWord, !isCoreWord(word), !out.contains(word) else { continue }
            out.append(word)
            if out.count >= maxCustomWords { break }
        }
        return out
    }

    /// 内置八档 + 自定义词；当前值即使不在目录里也会补一行，避免菜单丢失状态。
    static func options(current: String? = nil,
                        customWords raw: [String] = [],
                        source: ReasoningEffortSource = .fallback) -> [ReasoningEffortOption] {
        var list: [ReasoningEffortOption] = ReasoningEffortLevel.allCases.map { level in
            ReasoningEffortOption(id: level.wireValue,
                                  title: level.title,
                                  shortTitle: level.shortTitle,
                                  detail: level.detail,
                                  intensity: level.intensity,
                                  isCustom: false,
                                  source: .fallback)
        }
        for word in customWords(raw) {
            list.append(ReasoningEffortOption(id: word,
                                              title: word,
                                              shortTitle: shortTitle(for: word),
                                              detail: "自定义词，原样发送给服务商",
                                              intensity: nil,
                                              isCustom: true,
                                              source: source))
        }
        if let sel = sanitizeWord(current), sel != defaultWord,
           !list.contains(where: { $0.id == sel }) {
            list.append(ReasoningEffortOption(id: sel,
                                              title: sel,
                                              shortTitle: shortTitle(for: sel),
                                              detail: "当前保存的自定义词，不在候选目录中",
                                              intensity: nil,
                                              isCustom: true,
                                              source: source))
        }
        return list
    }

    static func selectedOption(current: String?, in options: [ReasoningEffortOption]) -> ReasoningEffortOption {
        let sel = normalize(current)
        return options.first { $0.id == sel } ?? options[0]
    }

    static func option(for word: String?,
                       customWords raw: [String] = [],
                       source: ReasoningEffortSource = .fallback) -> ReasoningEffortOption {
        let list = options(current: word, customWords: raw, source: source)
        return selectedOption(current: word, in: list)
    }

    // MARK: Provider 维度键

    /// 服务商级缓存键：协议 + 主机 + 模型，模型名大小写与路径尾斜杠不敏感
    static func providerKey(kind: String, baseURL: String, model: String) -> String {
        let kindPart = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hostPart = normalizedHost(baseURL)
        let modelPart = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return [kindPart, hostPart, modelPart].joined(separator: "|")
    }

    static func normalizedHost(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let host = URL(string: trimmed)?.host?.lowercased(), !host.isEmpty {
            return host
        }
        var s = trimmed.lowercased()
        for prefix in ["https://", "http://"] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
        }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        return s
    }
}

// MARK: - 模型族推断（inferred 来源）

enum ReasoningEffortInference {
    /// 保守启发式：只覆盖公开接受 reasoning_effort 的模型族；
    /// Claude / Gemini / DeepSeek / 本地 GGUF 用 thinkingBudget，不在这里推断。
    static func inferredWords(forModel model: String) -> [String] {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !m.isEmpty else { return [] }
        if m.contains("claude") || m.contains("gemini") || m.contains("deepseek")
            || m.contains("llama") || m.contains("qwen") || m.contains("gguf") {
            return []
        }
        if m.contains("gpt-5") || m.contains("gpt5") {
            return [ReasoningEffortLevel.none, .minimal, .low, .medium, .high].map(\.wireValue)
        }
        for token in ["o1", "o3", "o4"] where containsToken(m, token) {
            return [ReasoningEffortLevel.low, .medium, .high].map(\.wireValue)
        }
        return []
    }

    static func supportsEffort(model: String) -> Bool {
        !inferredWords(forModel: model).isEmpty
    }

    /// 词元边界匹配，避免 "llama-o1" 之类的名字误判
    static func containsToken(_ text: String, _ token: String) -> Bool {
        let chars = Array(text)
        let needle = Array(token)
        guard needle.count <= chars.count else { return false }
        for i in 0...(chars.count - needle.count) {
            guard Array(chars[i..<(i + needle.count)]) == needle else { continue }
            let before = i == 0 ? true : !isAlphaNumeric(chars[i - 1])
            let afterIndex = i + needle.count
            let after = afterIndex >= chars.count ? true : !isAlphaNumeric(chars[afterIndex])
            if before && after { return true }
        }
        return false
    }

    private static func isAlphaNumeric(_ c: Character) -> Bool {
        c.isLetter || c.isNumber
    }
}

// MARK: - UserDefaults 缓存

struct ReasoningEffortCacheEntry: Codable, Equatable, Sendable {
    var key: String
    var words: [String]
    var source: ReasoningEffortSource
    var updatedAt: Date
    var schema: Int
}

/// 每个 providerKey 一条记录：候选词 + 来源标记 + 更新时间。
/// 读出错/过期/被手改成非法字符时一律当作没有缓存，退回推断或回退。
struct ReasoningEffortCache {
    static let schema = 1
    static let namespace = "pref.reasoningEffort"
    static let timeToLive: TimeInterval = 30 * 24 * 60 * 60
    /// 时钟回拨容忍：超过 1 天未来时间的记录视为不可信
    static let futureSkew: TimeInterval = 24 * 60 * 60

    let defaults: UserDefaults
    let namespace: String

    init(defaults: UserDefaults = .standard, namespace: String = ReasoningEffortCache.namespace) {
        self.defaults = defaults
        self.namespace = namespace
    }

    static var shared: ReasoningEffortCache { ReasoningEffortCache() }

    /// storage key 用稳定指纹，避免模型名里的 "/"、"|" 等字符直接进 defaults
    func storageKey(for providerKey: String) -> String {
        namespace + "." + ReasoningEffortCache.fingerprint(providerKey)
    }

    static func fingerprint(_ text: String) -> String {
        // FNV-1a 64 位：纯函数、跨进程稳定
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    func entry(for providerKey: String, now: Date = Date()) -> ReasoningEffortCacheEntry? {
        guard !providerKey.isEmpty,
              let data = defaults.data(forKey: storageKey(for: providerKey)),
              let decoded = try? JSONDecoder().decode(ReasoningEffortCacheEntry.self, from: data),
              decoded.schema == ReasoningEffortCache.schema,
              decoded.key == providerKey
        else { return nil }
        let age = now.timeIntervalSince(decoded.updatedAt)
        guard age <= ReasoningEffortCache.timeToLive, age >= -ReasoningEffortCache.futureSkew else {
            return nil
        }
        return ReasoningEffortCacheEntry(key: decoded.key,
                                         words: ReasoningEffortCatalog.sanitizeWords(decoded.words),
                                         source: decoded.source,
                                         updatedAt: decoded.updatedAt,
                                         schema: decoded.schema)
    }

    @discardableResult
    func save(words: [String] = [],
              source: ReasoningEffortSource,
              for providerKey: String,
              now: Date = Date()) -> ReasoningEffortCacheEntry {
        let entry = ReasoningEffortCacheEntry(key: providerKey,
                                              words: ReasoningEffortCatalog.sanitizeWords(words),
                                              source: source,
                                              updatedAt: now,
                                              schema: ReasoningEffortCache.schema)
        if !providerKey.isEmpty,
           let data = try? JSONEncoder().encode(entry) {
            defaults.set(data, forKey: storageKey(for: providerKey))
        }
        return entry
    }

    @discardableResult
    func markProbed(_ words: [String], for providerKey: String, now: Date = Date()) -> ReasoningEffortCacheEntry {
        save(words: words, source: .probed, for: providerKey, now: now)
    }

    func remove(providerKey: String) {
        defaults.removeObject(forKey: storageKey(for: providerKey))
    }
}

// MARK: - 解析结果（探测 → 缓存 → 推断 → 回退）

struct ReasoningEffortResolution: Equatable, Sendable {
    let providerKey: String
    let model: String
    /// 服务商声明的自定义词（已清洗）
    let customWords: [String]
    /// 缓存/探测命中的候选词（可含内置档）
    let words: [String]
    let source: ReasoningEffortSource
    let cachedAt: Date?

    /// 给 UI 的完整选项列表；当前值不在目录里也会补一条
    func options(current: String? = nil) -> [ReasoningEffortOption] {
        ReasoningEffortCatalog.options(current: current,
                                       customWords: customWords,
                                       source: source)
    }

    func selected(current: String?, in options: [ReasoningEffortOption]) -> ReasoningEffortOption {
        ReasoningEffortCatalog.selectedOption(current: current, in: options)
    }
}

enum ReasoningEffortResolver {
    /// 纯决策：优先本次探测结果 → 缓存 → 模型名推断 → 内置回退。
    /// 只有在得出新结论时才写缓存；后续读取命中同一记录，重复调用幂等。
    static func resolve(providerKey: String,
                        model: String,
                        probedWords: [String]? = nil,
                        customWords: [String] = [],
                        cache: ReasoningEffortCache = .shared,
                        persist: Bool = true,
                        now: Date = Date()) -> ReasoningEffortResolution {
        let declared = ReasoningEffortCatalog.sanitizeWords(customWords)

        // 1) 本次探测结果最可信
        if let probed = probedWords {
            return record(providerKey: providerKey, model: model, words: probed,
                          source: .probed, declaredCustom: declared,
                          cache: cache, persist: persist, now: now)
        }
        // 2) 30 天内的缓存（探测/推断/回退都留痕）
        if let entry = cache.entry(for: providerKey, now: now) {
            return ReasoningEffortResolution(providerKey: providerKey,
                                             model: model,
                                             customWords: mergeCustom(declared, entry.words),
                                             words: entry.words,
                                             source: entry.source,
                                             cachedAt: entry.updatedAt)
        }
        // 3) 按模型族推断
        let inferred = ReasoningEffortInference.inferredWords(forModel: model)
        if !inferred.isEmpty {
            return record(providerKey: providerKey, model: model, words: inferred,
                          source: .inferred, declaredCustom: declared,
                          cache: cache, persist: persist, now: now)
        }
        // 4) 内置八档回退（仍写一条记录，便于 UI 与后续探测区分）
        return record(providerKey: providerKey, model: model, words: [],
                      source: .fallback, declaredCustom: declared,
                      cache: cache, persist: persist, now: now)
    }

    /// 没有 provider 时的兜底目录（不读写缓存）
    static func fallback() -> ReasoningEffortResolution {
        ReasoningEffortResolution(providerKey: "",
                                  model: "",
                                  customWords: [],
                                  words: [],
                                  source: .fallback,
                                  cachedAt: nil)
    }

    private static func record(providerKey: String,
                               model: String,
                               words: [String],
                               source: ReasoningEffortSource,
                               declaredCustom: [String],
                               cache: ReasoningEffortCache,
                               persist: Bool,
                               now: Date) -> ReasoningEffortResolution {
        let clean = ReasoningEffortCatalog.sanitizeWords(words)
        let stamp: Date
        if persist {
            stamp = cache.save(words: clean, source: source, for: providerKey, now: now).updatedAt
        } else {
            stamp = now
        }
        return ReasoningEffortResolution(providerKey: providerKey,
                                         model: model,
                                         customWords: mergeCustom(declaredCustom, clean),
                                         words: clean,
                                         source: source,
                                         cachedAt: stamp)
    }

    private static func mergeCustom(_ declared: [String], _ cached: [String]) -> [String] {
        let extra = cached.filter { !ReasoningEffortCatalog.isCoreWord($0) }
        return ReasoningEffortCatalog.customWords(declared + extra)
    }
}

// MARK: - 进程内记忆（给 SwiftUI 视图用，避免每次重绘都解码 UserDefaults）

/// 只缓存解析结论；providerKey 变化自然换条目，手动 invalidation 用于重新探测。
/// 类型本身不引用 SwiftUI，只是主线程隔离。
@MainActor
final class ReasoningEffortMemo {
    static let shared = ReasoningEffortMemo()
    private var store: [String: ReasoningEffortResolution] = [:]
    private let limit = 64

    private func memoKey(_ providerKey: String, _ customWords: [String]) -> String {
        providerKey + "|" + customWords.joined(separator: ",")
    }

    /// 读路径：命中缓存直接返回，否则按 探测 → 缓存 → 推断 → 回退 解析一次并记住
    func resolution(providerKey: String,
                    model: String,
                    customWords: [String] = [],
                    cache: ReasoningEffortCache = .shared) -> ReasoningEffortResolution {
        let key = memoKey(providerKey, customWords)
        if let hit = store[key] { return hit }
        let r = ReasoningEffortResolver.resolve(providerKey: providerKey,
                                                model: model,
                                                customWords: customWords,
                                                cache: cache)
        if store.count >= limit { store.removeAll() }
        store[key] = r
        return r
    }

    /// 探测成功后写入来源标记 probed，并刷新记忆
    @discardableResult
    func recordProbe(_ words: [String],
                     providerKey: String,
                     model: String,
                     customWords: [String] = [],
                     cache: ReasoningEffortCache = .shared) -> ReasoningEffortResolution {
        let r = ReasoningEffortResolver.resolve(providerKey: providerKey,
                                                model: model,
                                                probedWords: words,
                                                customWords: customWords,
                                                cache: cache)
        store[memoKey(providerKey, customWords)] = r
        return r
    }

    func invalidate() { store.removeAll() }
}
