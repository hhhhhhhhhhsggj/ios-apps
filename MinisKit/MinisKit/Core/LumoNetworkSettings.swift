import Foundation
import Combine
import Darwin

// MARK: - 网络范围
//
// Lumo 里接入 LumoNetworkPolicy 的三类请求；scope 字符串固定为 rawValue（"models" / "mcp" / "web"）。
// 其它 scope 字符串按「默认路由」处理，不会崩也不会被拒绝。

enum LumoNetworkScope: String, CaseIterable, Identifiable, Codable {
    case models
    case mcp
    case web

    var id: String { rawValue }

    var title: String {
        switch self {
        case .models: return "模型请求（LLM）"
        case .mcp: return "MCP 客户端"
        case .web: return "网页请求"
        }
    }

    var symbol: String {
        switch self {
        case .models: return "brain.head.profile"
        case .mcp: return "puzzlepiece.extension.fill"
        case .web: return "safari.fill"
        }
    }

    var detail: String {
        switch self {
        case .models: return "AI 服务商 API、模型列表等 URLSession 请求"
        case .mcp: return "MCP 服务器（HTTP / SSE）连接"
        case .web: return "Lumo 发起的网页抓取等 URLSession 请求（不含 WKWebView / 系统 Safari）"
        }
    }
}

// MARK: - 路由

/// 一条请求的出口选择：
/// · system 跟随系统默认（URLSessionConfiguration.default，系统代理 / VPN 照常生效）
/// · direct 直连（只把该会话的 connectionProxyDictionary 置空，绕过系统代理解析；不绕过系统 VPN）
/// · proxy  使用一个自配代理（写进该会话的 connectionProxyDictionary，不改系统代理）
enum LumoNetworkRoute: Equatable, Hashable, Codable {
    case system
    case direct
    case proxy(UUID)
}

// MARK: - 代理类型

enum LumoProxyKind: String, CaseIterable, Identifiable, Codable {
    case http
    case https
    case socks5

    var id: String { rawValue }

    var title: String {
        switch self {
        case .http: return "HTTP"
        case .https: return "HTTPS"
        case .socks5: return "SOCKS5"
        }
    }

    var detail: String {
        switch self {
        case .http: return "普通 HTTP 代理（https 请求经 CONNECT）"
        case .https: return "把 https 请求交给该代理（是否与代理建立 TLS 由系统决定）"
        case .socks5: return "SOCKS5 代理：是否被 URLSession 采用取决于 iOS 版本，可能被忽略"
        }
    }
}

// MARK: - 自配代理

/// 一个用户自己填写的上游代理。
/// 密码只保存在内存与 Keychain（account = keychainAccount），不写进 UserDefaults 的 JSON。
struct LumoProxyConfig: Equatable, Identifiable {
    var id: UUID
    var name: String
    var kind: LumoProxyKind
    var host: String
    var port: Int
    var username: String
    var password: String

    init(id: UUID = UUID(), name: String = "", kind: LumoProxyKind = .http,
         host: String = "", port: Int = 8080, username: String = "", password: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }

    var keychainAccount: String { "lumo.network.proxy.\(id.uuidString)" }

    var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }

    var endpointText: String { "\(kind.title) · \(trimmedHost):\(port)" }

    var isUsable: Bool { validate().isEmpty }

    /// 校验失败时返回中文问题列表；空数组表示可以保存并用于路由。
    func validate() -> [String] {
        var issues: [String] = []
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            issues.append("请填写代理名称（用于在路由里选择）")
        } else if trimmedName.count > 40 {
            issues.append("代理名称不能超过 40 个字符")
        }
        let value = trimmedHost
        if value.isEmpty {
            issues.append("请填写代理主机（IP 或域名，不含 http:// 与端口）")
        } else if value.contains("://") || value.contains("/") || value.contains("@") || value.contains("?") || value.contains("#") {
            issues.append("主机只填地址部分，不要带协议、路径、用户名或查询串")
        } else if value.contains(" ") || value.contains("\t") || value.contains("\n") {
            issues.append("主机不能包含空白字符")
        } else if !LumoProxyConfig.isValidHost(value) {
            issues.append("代理主机不是有效的 IP 或域名：\(value)")
        }
        if !(1...65535).contains(port) {
            issues.append("端口需要在 1–65535 之间")
        }
        if username.count > 128 || password.count > 256 {
            issues.append("用户名（≤128）或密码（≤256）过长")
        }
        if username.isEmpty && !password.isEmpty {
            issues.append("填了密码但用户名为空；不需要认证的代理请把两者都留空")
        }
        return issues
    }

    /// IPv4 字面量 / IPv6 字面量 / 合法域名（不含下划线以外的奇怪字符）。
    static func isValidHost(_ host: String) -> Bool {
        if host.isEmpty || host.count > 253 { return false }
        if host.contains(":") {
            var addr = in6_addr()
            return inet_pton(AF_INET6, host, &addr) == 1
        }
        if host.allSatisfy({ $0.isNumber || $0 == "." }) {
            var addr = in_addr()
            return inet_pton(AF_INET, host, &addr) == 1
        }
        let pattern = "^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$"
        return host.range(of: pattern, options: .regularExpression) != nil
    }
}

extension LumoProxyConfig: Codable {
    enum CodingKeys: String, CodingKey {
        case id, name, kind, host, port, username
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let identifier = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let proxyName = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        let proxyKind = try container.decodeIfPresent(LumoProxyKind.self, forKey: .kind) ?? .http
        let proxyHost = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
        let proxyPort = try container.decodeIfPresent(Int.self, forKey: .port) ?? 8080
        let proxyUser = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        self.init(id: identifier, name: proxyName, kind: proxyKind, host: proxyHost,
                  port: proxyPort, username: proxyUser, password: "")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(kind, forKey: .kind)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encode(username, forKey: .username)
        // password 故意不编码：只进 Keychain。
    }
}

// MARK: - 路由与代理设置

struct LumoNetworkSettings: Codable, Equatable {
    /// 总开关。false = 所有 scope 都按系统默认网络发出；路由与自配代理暂停但保留。
    var routingEnabled: Bool = false
    /// 默认路由。可选 .system / .direct / .proxy(id)。
    var defaultRoute: LumoNetworkRoute = .system
    /// 分项覆盖：key 为 scope 字符串（models / mcp / web）；缺省 = 跟随默认。
    var scopedRoutes: [String: LumoNetworkRoute] = [:]
    var proxies: [LumoProxyConfig] = []

    /// 某个 scope 原始配置的路由（缺省回落到 defaultRoute）；不含总开关判断。
    func route(for scope: String) -> LumoNetworkRoute {
        let key = scope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let explicit = scopedRoutes[key] { return explicit }
        return defaultRoute
    }

    func proxy(with id: UUID) -> LumoProxyConfig? {
        proxies.first { $0.id == id }
    }

    func title(for route: LumoNetworkRoute) -> String {
        switch route {
        case .system: return "跟随系统"
        case .direct: return "直连"
        case .proxy(let id):
            return "代理 · " + (proxy(with: id)?.name ?? "已删除的代理")
        }
    }

    /// 删除代理后清掉悬空引用（分项 → 移除，回落默认；默认 → 跟随系统）。
    func sanitized() -> LumoNetworkSettings {
        var copy = self
        let ids = Set(copy.proxies.map { $0.id })
        if case .proxy(let id) = copy.defaultRoute, !ids.contains(id) {
            copy.defaultRoute = .system
        }
        var cleaned: [String: LumoNetworkRoute] = [:]
        for (key, route) in copy.scopedRoutes {
            if case .proxy(let id) = route, !ids.contains(id) { continue }
            cleaned[key] = route
        }
        copy.scopedRoutes = cleaned
        return copy
    }
}

// MARK: - 线程安全设置仓库

struct LumoNetworkSnapshot {
    let settings: LumoNetworkSettings
    let revision: Int
}

/// 非 actor、线程安全：策略层可以在任意线程调用 snapshot()。
/// 持久化在 UserDefaults（JSON）；代理密码只进 Keychain。
final class LumoNetworkSettingsStore: @unchecked Sendable {
    static let shared = LumoNetworkSettingsStore()
    static let defaultsKey = "lumo.network.settings.v1"

    private let lock = NSLock()
    private let defaults: UserDefaults
    private var settings: LumoNetworkSettings
    private var revision: Int = 0
    private var knownProxyAccounts: Set<String> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loaded = LumoNetworkSettings()
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(LumoNetworkSettings.self, from: data) {
            loaded = decoded
        }
        for index in loaded.proxies.indices {
            let account = loaded.proxies[index].keychainAccount
            loaded.proxies[index].password = Keychain.get(account) ?? ""
        }
        loaded = loaded.sanitized()
        self.settings = loaded
        self.knownProxyAccounts = Set(loaded.proxies.map { $0.keychainAccount })
    }

    func snapshot() -> LumoNetworkSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return LumoNetworkSnapshot(settings: settings, revision: revision)
    }

    /// 保存设置：内容没变不递增 revision、不重写磁盘。
    func save(_ newSettings: LumoNetworkSettings) {
        let cleaned = newSettings.sanitized()
        lock.lock()
        guard cleaned != settings else {
            lock.unlock()
            return
        }
        settings = cleaned
        revision += 1
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(cleaned) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
        let accounts = Set(cleaned.proxies.map { $0.keychainAccount })
        let removed = knownProxyAccounts.subtracting(accounts)
        knownProxyAccounts = accounts
        let credentials: [(String, String)] = cleaned.proxies.map { ($0.keychainAccount, $0.password) }
        lock.unlock()
        // Keychain 调用放在锁外，避免持锁做系统调用。
        for account in removed {
            Keychain.delete(account)
        }
        for (account, password) in credentials {
            if password.isEmpty {
                Keychain.delete(account)
            } else {
                Keychain.set(password, for: account)
            }
        }
    }

    /// 恢复出厂设置（保留实现给设置页的「重置」入口用）。
    func reset() {
        save(LumoNetworkSettings())
    }
}

// MARK: - 主线程观察模型

/// SwiftUI 观察用：@Published settings 改动后立刻写入 LumoNetworkSettingsStore。
@MainActor
final class LumoNetworkSettingsModel: ObservableObject {
    static let shared = LumoNetworkSettingsModel()

    @Published var settings: LumoNetworkSettings {
        didSet {
            guard settings != oldValue else { return }
            LumoNetworkSettingsStore.shared.save(settings)
        }
    }

    private init() {
        settings = LumoNetworkSettingsStore.shared.snapshot().settings
    }
}
