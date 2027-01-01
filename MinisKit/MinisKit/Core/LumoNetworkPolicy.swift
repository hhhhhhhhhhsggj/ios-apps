import Foundation
import Network

// MARK: - LumoNetworkPolicy
//
// 给 LLM / MCP client / 网页请求共用的 URLSession 入口。
// · 非 actor、线程安全（NSLock 保护会话缓存；设置从 LumoNetworkSettingsStore 的锁内快照读取）
// · 只配置「这条 URLSession」：不走 URLSession.shared，不写系统代理设置，不建 VPN 配置
// · scope 约定为 "models" / "mcp" / "web"；其它字符串按默认路由处理
//
// 路由语义（见 LumoNetworkSettings）：
//   routingEnabled == false  → 一律 .system（系统默认网络，相当于没有网络设置时的行为）
//   .system  → URLSessionConfiguration.default（系统代理 / VPN 照常生效）
//   .direct  → connectionProxyDictionary = [:]（只关掉本会话的代理使用；系统 VPN 仍在底层生效）
//   .proxy   → connectionProxyDictionary 填入该代理（HTTP/HTTPS/SOCKS5 键；密码来自 Keychain 内存副本）

final class LumoNetworkPolicy: @unchecked Sendable {
    static let shared = LumoNetworkPolicy()

    /// 便捷入口：LumoNetworkPolicy.session(scope: "models")
    static func session(scope: String) -> URLSession {
        shared.session(scope: scope)
    }

    private struct Entry {
        let revision: Int
        let route: LumoNetworkRoute
        let session: URLSession
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    private init() {}

    /// 线程安全：同一 (scope, 设置版本, 生效路由) 复用同一个 URLSession；设置变更后下一次调用重建。
    func session(scope: String) -> URLSession {
        let key = Self.normalizedScope(scope)
        let snapshot = LumoNetworkSettingsStore.shared.snapshot()
        let route = Self.effectiveRoute(for: scope, snapshot: snapshot)
        lock.lock()
        if let entry = entries[key], entry.revision == snapshot.revision, entry.route == route {
            let existing = entry.session
            lock.unlock()
            return existing
        }
        // 在锁内构造配置与会话：URLSession 初始化很轻，且持有锁能避免并发调用重复建会话后互相覆盖。
        let config = Self.makeConfiguration(route:route, settings:snapshot.settings)
        if key == "models" {
            config.timeoutIntervalForRequest = 180
            config.timeoutIntervalForResource = 1800
        }
        let session = URLSession(configuration:config)
        let stale = entries[key]?.session
        entries[key] = Entry(revision: snapshot.revision, route: route, session: session)
        lock.unlock()
        // 旧会话交给已经发出的请求自然收尾（finishTasksAndInvalidate 不会中断在途任务）。
        stale?.finishTasksAndInvalidate()
        return session
    }

    /// 丢掉所有缓存会话（下次调用重新读取设置并新建）。
    func invalidate() {
        lock.lock()
        let old = entries
        entries.removeAll()
        lock.unlock()
        for entry in old.values {
            entry.session.finishTasksAndInvalidate()
        }
    }

    /// 当前某个 scope 实际会走的路由（给界面显示用）。
    func currentRoute(scope: String) -> LumoNetworkRoute {
        Self.effectiveRoute(for: scope, snapshot: LumoNetworkSettingsStore.shared.snapshot())
    }

    static func normalizedScope(_ scope: String) -> String {
        let trimmed = scope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? "default" : trimmed
    }

    static func effectiveRoute(for scope: String, snapshot: LumoNetworkSnapshot) -> LumoNetworkRoute {
        let settings = snapshot.settings
        guard settings.routingEnabled else { return .system }
        return settings.route(for: scope)
    }

    // MARK: 配置与会话

    static func makeSession(route: LumoNetworkRoute, settings: LumoNetworkSettings) -> URLSession {
        URLSession(configuration: makeConfiguration(route: route, settings: settings))
    }

    static func makeConfiguration(route: LumoNetworkRoute, settings: LumoNetworkSettings) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        switch route {
        case .system:
            // connectionProxyDictionary 保持 nil：沿用系统网络栈（系统代理、VPN、Tailscale 系统 App 均照常）。
            break
        case .direct:
            // 空字典 = 这条会话不使用任何代理；系统设置本身一个字节都没改。
            configuration.connectionProxyDictionary = [:]
        case .proxy(let id):
            if let proxy=settings.proxy(with:id), proxy.isUsable,
               let raw=UInt16(exactly:proxy.port), let port=NWEndpoint.Port(rawValue:raw) {
                let endpoint=NWEndpoint.hostPort(host:NWEndpoint.Host(proxy.trimmedHost),port:port)
                var config:ProxyConfiguration
                switch proxy.kind {
                case .socks5: config=ProxyConfiguration(socksv5Proxy:endpoint)
                case .http: config=ProxyConfiguration(httpCONNECTProxy:endpoint)
                case .https: config=ProxyConfiguration(httpCONNECTProxy:endpoint,tlsOptions:NWProtocolTLS.Options())
                }
                config.allowFailover=false
                if !proxy.username.isEmpty { config.applyCredential(username:proxy.username,password:proxy.password) }
                configuration.proxyConfigurations=[config]
            } else {
                // Stale or malformed selection: refuse requests rather than silently switch to a direct route.
                var unavailable=ProxyConfiguration(httpCONNECTProxy:.hostPort(host:"127.0.0.1",port:9))
                unavailable.allowFailover=false;configuration.proxyConfigurations=[unavailable]
            }
        }
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.httpShouldSetCookies = true
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 600
        return configuration
    }

}

// MARK: - 给界面用的说明文案（不改行为，避免各页各写一份）

enum LumoNetworkPolicyNotes {
    static let routing: [String] = [
        "「跟随系统」用 URLSessionConfiguration.default：系统代理、VPN、系统 Tailscale App 都照常生效。",
        "「直连」只把这条会话的 connectionProxyDictionary 置为空字典，绕过系统代理解析；它不会绕过系统 VPN，也不改任何系统设置。",
        "存在 iPad / iOS 版本差异：某些系统版本上直连会话仍可能被系统级 VPN 接管，这是系统行为，Lumo 无法关闭。",
        "总开关关闭时，模型、MCP、网页请求全部按「跟随系统」发出；已有路由与代理配置保留但与生效无关。"
    ]

    static let proxy: [String] = [
        "自配代理只作用于 Lumo 通过 LumoNetworkPolicy 发起的 URLSession 请求；系统 Safari、WKWebView、其它 App 和 URLSession.shared 都不会使用它。",
        "Lumo 不改系统代理设置（iOS 也不允许 App 修改系统代理）：代理只绑定到选定的 URLSession。",
        "HTTP / TLS 代理支持 CONNECT；SOCKS5 使用 iOS 17 Network 框架，应用禁用代理失败转直连。",
        "代理不可达或认证失败时，请求会以 URLSession 的错误失败，Lumo 不会自动回退到直连。",
        "代理密码单独保存在本机 Keychain，用户名随配置存储；认证信息将交给 URLSession，请只填写你信任的代理。"
    ]
}
