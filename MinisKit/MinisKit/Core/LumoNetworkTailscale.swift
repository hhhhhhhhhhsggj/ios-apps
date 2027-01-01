import Foundation
import Darwin

// MARK: - 系统 Tailscale App 协作
//
// Lumo 不内置 Tailscale 节点、不创建 VPN 配置、不登录 tailnet、不接管系统流量。
// 这里只做两件用户可见的事：
//   1. 用 getifaddrs 看系统是否已经提供了 tailnet 私有地址（utun 接口上的 100.64.0.0/10）；
//   2. 用系统解析器（getaddrinfo）解析用户手工填入的 MagicDNS 名称。
// 真正的连接由 iOS 系统 VPN（系统 Tailscale App）完成；Lumo 无法按 App / 按 scope 分流。

enum LumoNetworkTailscaleError: LocalizedError, Equatable {
    case invalidName(String)
    case timedOut(TimeInterval)
    case notFound(String)
    case temporaryFailure(String)
    case resolver(String)

    var errorDescription: String? {
        switch self {
        case .invalidName(let reason):
            return reason
        case .timedOut(let seconds):
            return "解析超时（\(Int(seconds)) 秒）。请确认系统 Tailscale 已打开 VPN 并启用 MagicDNS，然后再试。"
        case .notFound(let name):
            return "没有解析到地址：\(name)。只有系统 Tailscale 正在运行且开启 MagicDNS 时，tailnet 名称才会解析；请检查名称拼写或改用完整 MagicDNS 名称（例如 设备名.tailxxxx.ts.net）。"
        case .temporaryFailure(let name):
            return "系统解析器暂时无法解析 \(name)（EAI_AGAIN，稍后再试）。"
        case .resolver(let detail):
            return "系统解析器返回错误：\(detail)"
        }
    }
}

enum LumoNetworkTailscale {
    // MARK: 地址模型

    struct InterfaceAddress: Equatable, Sendable {
        let name: String
        let address: String
        /// 100.64.0.0/10 且接口名以 utun 开头
        let isTailnet: Bool
    }

    struct ProbeResult: Equatable, Sendable {
        let interfaces: [InterfaceAddress]
        let notes: [String]

        var tailnetInterfaces: [InterfaceAddress] { interfaces.filter { $0.isTailnet } }
        var isConnected: Bool { !tailnetInterfaces.isEmpty }

        var summary: String {
            if isConnected {
                let list = tailnetInterfaces.map { "\($0.name) · \($0.address)" }.joined(separator: "，")
                return "系统提供了 tailnet 私有地址：\(list)。看起来系统 Tailscale App 已连接；Lumo 只是读取接口，没有建立隧道。"
            }
            if interfaces.isEmpty {
                return "没有发现 utun 接口上的 100.64.0.0/10 地址：系统 Tailscale 可能未连接，或 VPN 尚未开启。"
            }
            let others = interfaces.map { "\($0.name) · \($0.address)" }.joined(separator: "，")
            return "没有发现 utun 接口上的 100.64.0.0/10 地址（看到其它 CGNAT 段接口：\(others)）。系统 Tailscale 可能未连接。"
        }
    }

    struct Resolution: Equatable, Sendable {
        let query: String
        let addresses: [String]
        let tailnetAddresses: [String]
        let elapsedMilliseconds: Int

        var resolved: Bool { !addresses.isEmpty }
        var hasTailnetAddress: Bool { !tailnetAddresses.isEmpty }

        var summary: String {
            if addresses.isEmpty {
                return "\(query) 没有解析到任何地址。"
            }
            let list = addresses.joined(separator: "，")
            if hasTailnetAddress {
                let tail = tailnetAddresses.joined(separator: "，")
                return "\(query) → \(list)。其中 \(tail) 属于 tailnet 私有地址段（100.64.0.0/10 或 fd7a:115c:a1e0::/48）；耗时 \(elapsedMilliseconds) ms。"
            }
            return "\(query) → \(list)。这些都不是 tailnet 私有地址（100.64.0.0/10 或 fd7a:115c:a1e0::/48）：可能不是 MagicDNS 名称，或系统 Tailscale 的 MagicDNS 未生效；耗时 \(elapsedMilliseconds) ms。"
        }
    }

    // MARK: 地址判断

    /// IPv4 是否落在 100.64.0.0/10（Tailscale 分配的地址段，也被部分运营商 NAT 使用）。
    static func isTailscaleIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              let first = Int(parts[0]), let second = Int(parts[1]),
              let third = Int(parts[2]), let fourth = Int(parts[3]),
              (0...255).contains(first), (0...255).contains(second),
              (0...255).contains(third), (0...255).contains(fourth) else { return false }
        return first == 100 && (64...127).contains(second)
    }

    /// Tailscale 的 IPv6 ULA 前缀 fd7a:115c:a1e0::/48。
    static func isTailscaleIPv6(_ ip: String) -> Bool {
        ip.lowercased().hasPrefix("fd7a:115c:a1e0:")
    }

    // MARK: 系统接口检查

    /// 读取当前网络接口。只调用 getifaddrs，不修改任何接口或路由。
    static func probeInterfaces() -> ProbeResult {
        var found: [InterfaceAddress] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else {
            return ProbeResult(interfaces: [], notes: ["读取本机网络接口失败（getifaddrs 返回错误），无法判断系统 Tailscale 是否连接。"])
        }
        defer { freeifaddrs(pointer) }
        var seen = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            if isUp, let address = current.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let length = socklen_t(address.pointee.sa_len)
                if getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if isTailscaleIPv4(ip) {
                        let key = "\(name)|\(ip)"
                        if seen.insert(key).inserted {
                            found.append(InterfaceAddress(name: name, address: ip, isTailnet: name.hasPrefix("utun")))
                        }
                    }
                }
            }
            cursor = current.pointee.ifa_next
        }
        found.sort { ($0.isTailnet ? 0 : 1, $0.name, $0.address) < ($1.isTailnet ? 0 : 1, $1.name, $1.address) }
        var notes: [String] = []
        notes.append("只看 100.64.0.0/10 段里处于 UP 状态的 IPv4 接口；接口名以 utun 开头才计为系统 VPN 提供的地址。")
        notes.append("100.64.0.0/10 也可能被其它 VPN 或运营商 NAT 使用，接口名判断只是辅助，不代表 Lumo 验证了对方是 Tailscale。")
        notes.append("iOS 的 utun 接口通常还带 IPv6 地址，这里只列 IPv4；IPv6 结果可在「解析 MagicDNS 名称」里看到。")
        return ProbeResult(interfaces: found, notes: notes)
    }

    // MARK: MagicDNS 名称

    /// 校验并规范化用户填写的名称：去空白、去末尾的点、转小写；只接受域名形式（字母数字连字符与点）。
    static func normalizedHostname(_ raw: String) -> Result<String, LumoNetworkTailscaleError> {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        if value.isEmpty {
            return .failure(.invalidName("请填写要解析的 MagicDNS 名称，例如 mybox.tailxxxx.ts.net（或短主机名 mybox）。"))
        }
        if value.contains("://") || value.contains("/") || value.contains("@") || value.contains(":") || value.contains("[") || value.contains("]") {
            return .failure(.invalidName("只填 MagicDNS 名称，不要带协议、端口、路径或 IPv6 字面量：\(raw)"))
        }
        if value.contains(" ") || value.contains("\t") || value.contains("\n") {
            return .failure(.invalidName("名称里不能有空格或换行。"))
        }
        if value.utf8.count > 253 {
            return .failure(.invalidName("名称过长（\(value.utf8.count) 字节，上限 253）。"))
        }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        if labels.isEmpty { return .failure(.invalidName("名称无效：\(raw)")) }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        for label in labels {
            if label.isEmpty {
                return .failure(.invalidName("名称里有空标签（连续的点或开头/结尾的点）：\(raw)"))
            }
            if label.count > 63 {
                return .failure(.invalidName("单个标签不能超过 63 个字符：\(label)"))
            }
            if label.hasPrefix("-") || label.hasSuffix("-") {
                return .failure(.invalidName("标签不能以连字符开头或结尾：\(label)"))
            }
            if !label.allSatisfy({ allowed.contains($0) }) {
                return .failure(.invalidName("名称只能包含字母、数字、连字符和点：\(label)"))
            }
        }
        // 单标签短名只有在系统 Tailscale 配置了搜索域时才可能解析；这里不额外补后缀，按用户填写的内容原样解析。
        return .success(value)
    }

    // MARK: 系统解析

    /// 用系统解析器（getaddrinfo）解析用户填写的名称。
    /// 只有系统 Tailscale 正在运行且开启 MagicDNS 时，.ts.net / tailnet 短名才会解析出地址。
    /// 有超时保护；底层 getaddrinfo 无法被取消，超时后它的结果会被丢弃。
    static func resolve(_ raw: String, timeout: TimeInterval = 8) async -> Result<Resolution, LumoNetworkTailscaleError> {
        let name: String
        switch normalizedHostname(raw) {
        case .success(let value): name = value
        case .failure(let error): return .failure(error)
        }
        let started = Date()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Result<Resolution, LumoNetworkTailscaleError>, Never>) in
            let gate = LumoOnceGate()
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM
                hints.ai_flags = 0
                var info: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(name, nil, &hints, &info)
                var addresses: [String] = []
                if status == 0, let first = info {
                    var seen = Set<String>()
                    var cursor: UnsafeMutablePointer<addrinfo>? = first
                    while let node = cursor {
                        if let address = node.pointee.ai_addr, node.pointee.ai_addrlen > 0 {
                            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                            if getnameinfo(address, node.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                                let ip = String(cString: host)
                                if seen.insert(ip).inserted { addresses.append(ip) }
                            }
                        }
                        cursor = node.pointee.ai_next
                    }
                    freeaddrinfo(first)
                }
                let elapsed = Int(Date().timeIntervalSince(started) * 1000)
                let outcome: Result<Resolution, LumoNetworkTailscaleError>
                if status == 0, !addresses.isEmpty {
                    let tailnet = addresses.filter { isTailscaleIPv4($0) || isTailscaleIPv6($0) }
                    outcome = .success(Resolution(query: name, addresses: addresses, tailnetAddresses: tailnet, elapsedMilliseconds: elapsed))
                } else if status == EAI_NONAME {
                    outcome = .failure(.notFound(name))
                } else if status == EAI_AGAIN {
                    outcome = .failure(.temporaryFailure(name))
                } else {
                    outcome = .failure(.resolver(String(cString: gai_strerror(status))))
                }
                if gate.claim() {
                    continuation.resume(returning: outcome)
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(1, timeout)) {
                if gate.claim() {
                    continuation.resume(returning: .failure(.timedOut(timeout)))
                }
            }
        }
    }
}

/// 保证一个 continuation 只被恢复一次（解析与超时两边竞争）。
private final class LumoOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}

// MARK: - 页面说明（不涉及任何 VPN / 认证 / 绕过行为）

enum LumoNetworkTailscaleNotes {
    static let summary = "与系统 Tailscale App 协作：Lumo 不内置 VPN 节点、不登录 tailnet、不接管系统网络；只检查系统是否提供了 tailnet 私有地址，并解析你手工填写的 MagicDNS 名称。"

    static let steps: [String] = [
        "在 App Store 安装并登录系统 Tailscale App，打开它的 VPN 开关（需要解析设备名时同时开启 MagicDNS）。",
        "回到本页点「检查系统 tailnet 地址」：能看到 utun 接口上的 100.64.0.0/10 地址，说明系统 VPN 已把本机接入 tailnet。",
        "在「网络路由」里让请求走「跟随系统」（或「直连」也一样）：iOS 的系统 VPN 会在网络层接管，Lumo 无法按 scope 分流，也无法绕过它。",
        "关闭系统 Tailscale 的 VPN 后，tailnet 地址与 MagicDNS 名称立即不可用；需要时再打开。"
    ]

    static let limits: [String] = [
        "没有内置 Tailscale 节点（不是用户态隧道），不创建 VPN 配置，不内置登录、auth key、exit node、subnet routes 或本地 SOCKS 入口。",
        "不改系统路由，也不让其它 App 的流量走 tailnet；Tailscale 连接完全由系统 Tailscale App 与 iOS 管理。",
        "「检查系统 tailnet 地址」只读 getifaddrs，不做任何修改；100.64.0.0/10 也可能被其它 VPN 使用，接口名为 utun 只是辅助判断。",
        "MagicDNS 解析走系统解析器（getaddrinfo）；只有系统 Tailscale 运行且 MagicDNS 生效时才会解析到 100.64.0.0/10 或 fd7a:115c:a1e0::/48 的地址。",
        "不使用任何商业代理或 VPN 服务，不做认证绕过或流量绕过；只配合你已安装、已登录的系统 Tailscale。"
    ]
}
