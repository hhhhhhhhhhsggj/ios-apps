import Foundation
import Combine
import Network
import Darwin

// MARK: - 已发现的服务

/// 一条 Bonjour 浏览结果（只来自 NWBrowser 的 .bonjourWithTXTRecord(_http._tcp) 浏览，不做任何主动扫描）。
struct LumoDiscoveredService: Identifiable, Equatable, Sendable {
    let name: String
    let type: String
    let domain: String

    init?(result: NWBrowser.Result) {
        guard case let .service(name, type, domain, _) = result.endpoint else { return nil }
        self.name = name
        self.type = type
        self.domain = domain
    }

    init(name: String, type: String = LumoDiscovery.serviceType, domain: String = "local.") {
        self.name = name
        self.type = type
        self.domain = domain
    }

    var id: String { "\(name)|\(type)|\(domain)" }

    var displayName: String { name.isEmpty ? "（未命名服务）" : name }

    var detail: String { "\(type) · \(domain)" }

    /// 连接时才构造端点：用户点了哪一条就只连哪一条。
    var endpoint: NWEndpoint {
        .service(name: name, type: type, domain: domain, interface: nil)
    }
}

// MARK: - 连接状态

enum LumoDiscoveryConnection: Equatable {
    case idle
    case connecting(LumoDiscoveredService)
    case connected(LumoDiscoveredService)
    case failed(String)
}

// MARK: - LumoDiscovery

/// 本地发现：与设置页的 Toggle 共用 enabled（@Published var，可直接 $discovery.enabled 绑定）。
///
/// · 打开：只浏览 Info.plist 已声明（NSBonjourServices 含 _http._tcp）的 Bonjour 服务，类型固定 _http._tcp；
///   不枚举其它类型、不枚举其它服务类型、不扫描网段。
/// · 关闭：立刻取消 NWBrowser、断开当前连接、清空列表。
/// · 连接：只连接用户在列表里点选的那一个服务（TCP），不会自动连接，也不会自动发 HTTP 请求。
@MainActor
final class LumoDiscovery: ObservableObject {
    static let shared = LumoDiscovery()

    /// 唯一被浏览的服务类型；Info.plist 的 NSBonjourServices 已声明 _http._tcp 才允许浏览。
    static let serviceType = "_http._tcp"
    static let browseDomain = "local."
    static let defaultsKey = "lumo.network.bonjour.enabled"

    /// 打开 = 开始浏览；关闭 = 停止浏览并断开连接。设置页的 Toggle 直接绑定它。
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: Self.defaultsKey)
            if enabled {
                start()
            } else {
                stop()
            }
        }
    }

    @Published private(set) var services: [LumoDiscoveredService] = []
    @Published private(set) var browsing = false
    @Published private(set) var statusText = "已关闭 · 未浏览、未连接"
    @Published private(set) var lastError: String?
    @Published private(set) var connection: LumoDiscoveryConnection = .idle

    private var browser: NWBrowser?
    private var connectionObject: NWConnection?
    private let queue = DispatchQueue(label: "lumo.network.bonjour", qos: .utility)

    private init() {
        enabled = UserDefaults.standard.bool(forKey: Self.defaultsKey)
        if enabled {
            start()
        }
    }

    /// 当前是否已连上某个用户点选的服务。
    var connectedService: LumoDiscoveredService? {
        if case .connected(let service) = connection { return service }
        return nil
    }

    var connectionText: String {
        switch connection {
        case .idle: return enabled ? "未连接：在下方列表里点选一个服务后才会连接。" : "本地发现已关闭。"
        case .connecting(let service): return "正在连接 \(service.displayName)…"
        case .connected(let service): return "已连接 \(service.displayName)（仅 TCP 连通，未发送任何请求）。"
        case .failed(let message): return message
        }
    }

    // MARK: 浏览

    /// 开始浏览已声明的 _http._tcp 服务（幂等）。
    func start() {
        guard browser == nil else { return }
        closeConnection()
        services = []
        lastError = nil
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: Self.serviceType, domain: Self.browseDomain)
        let browser = NWBrowser(for: descriptor, using: parameters)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handleBrowserState(state)
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { LumoDiscoveredService(result: $0) }
            Task { @MainActor [weak self] in
                self?.apply(found)
            }
        }
        browser.start(queue: queue)
        self.browser = browser
        browsing = true
        statusText = "正在浏览 \(Self.serviceType) 服务…"
    }

    /// 停止浏览并断开连接（关闭开关、退出页面或用户点「停止」时调用）。
    func stop() {
        browser?.cancel()
        browser = nil
        closeConnection()
        services = []
        browsing = false
        lastError = nil
        connection = .idle
        statusText = "已关闭 · 未浏览、未连接"
    }

    /// 用户手动刷新：只取消并重新浏览已声明类型，不做扫描。
    func restartBrowsing() {
        guard enabled else { return }
        browser?.cancel()
        browser = nil
        start()
    }

    // MARK: 用户自选连接

    /// 只连接用户点选的那一个服务；同一时间只保留一条连接。
    func connect(to service: LumoDiscoveredService) {
        guard enabled else {
            connection = .failed("本地发现已关闭：请先打开开关再连接服务。")
            return
        }
        closeConnection()
        lastError = nil
        connection = .connecting(service)
        let object = NWConnection(to: service.endpoint, using: .tcp)
        object.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handleConnectionState(state, service: service)
            }
        }
        object.start(queue: queue)
        connectionObject = object
    }

    /// 断开当前连接（不影响浏览）。
    func disconnect() {
        closeConnection()
        connection = .idle
    }

    // MARK: 内部

    private func apply(_ found: [LumoDiscoveredService]) {
        guard browser != nil else { return }
        let sorted = found.sorted {
            let left = ($0.name.lowercased(), $0.domain)
            let right = ($1.name.lowercased(), $1.domain)
            return left < right
        }
        services = sorted
        if browsing {
            statusText = sorted.isEmpty
                ? "正在浏览 \(Self.serviceType) 服务…（暂未发现）"
                : "发现 \(sorted.count) 个 \(Self.serviceType) 服务，由你决定是否连接。"
        }
    }

    private func handleBrowserState(_ state: NWBrowser.State) {
        switch state {
        case .ready:
            browsing = true
            statusText = services.isEmpty
                ? "正在浏览 \(Self.serviceType) 服务…（暂未发现）"
                : "发现 \(services.count) 个 \(Self.serviceType) 服务，由你决定是否连接。"
        case .waiting(let error):
            browsing = true
            statusText = "等待本地网络：\(error.localizedDescription)"
        case .failed(let error):
            browser?.cancel()
            browser = nil
            browsing = false
            lastError = Self.describe(error)
            statusText = "浏览失败，未继续浏览或扫描。"
        case .cancelled:
            browsing = false
            if enabled { statusText = "浏览已停止；可点「重新浏览」再试。" }
        default:
            break
        }
    }

    private func handleConnectionState(_ state: NWConnection.State, service: LumoDiscoveredService) {
        switch state {
        case .ready:
            connection = .connected(service)
        case .waiting(let error):
            connection = .connecting(service)
            lastError = "连接 \(service.displayName) 等待中：\(error.localizedDescription)"
        case .failed(let error):
            connectionObject?.cancel()
            connectionObject = nil
            connection = .failed("连接 \(service.displayName) 失败：\(error.localizedDescription)")
        case .cancelled:
            if case .connected = connection { connection = .idle }
        default:
            break
        }
    }

    private func closeConnection() {
        connectionObject?.cancel()
        connectionObject = nil
    }

    static func describe(_ error: NWError) -> String {
        switch error {
        case .dns(let code):
            return "Bonjour 浏览失败（DNSService 错误 \(code)）。请确认：系统设置里允许 Lumo 访问本地网络；Info.plist 的 NSBonjourServices 已声明 \(serviceType)。错误码 -655xx 通常与权限或声明有关。"
        case .posix(let code):
            return "Bonjour 浏览失败（POSIX \(code.rawValue)：\(String(cString: strerror(code.rawValue)))）。"
        default:
            return "Bonjour 浏览失败：\(error.localizedDescription)"
        }
    }
}
