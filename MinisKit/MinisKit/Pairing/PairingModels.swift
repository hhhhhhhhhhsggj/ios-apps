import Foundation

// 配对文件 → 调试权限的数据模型与能力清单。
// 这里只放纯 Foundation 类型，方便 Tests/Pairing/PairingCheck.swift 单独编译校验。

// MARK: - 配对记录（只保存元数据，密钥原文留在受保护的文件里）

struct PairingRecord: Codable, Equatable, Identifiable {
    var id = UUID()
    /// 配对文件里的 identifier（UDID 或 jitterbugpair 的 UUID）
    var identifier: String
    var deviceName: String?
    var productType: String?
    var iosVersion: String?
    /// 公钥指纹，用于界面区分，不保存公钥原文
    var publicKeyFingerprint: String
    var publicKeyBytes: Int
    var hasHostCertificate: Bool
    var hasHostPrivateKey: Bool
    var hasDeviceCertificate: Bool
    var hasRootCertificate: Bool
    var hasEscrowBag: Bool
    var hasSystemBUID: Bool
    var wifiMACAddress: String?
    /// 配对文件格式：jitterbugpair / idevicepair / 未知
    var format: String
    /// 相对 Documents/Pairing 的文件名
    var fileName: String
    var importedAt: Date
    var lastCheckedAt: Date?
    var lastCheckNote: String?
}

// MARK: - 能力状态

enum PairingCapabilityStatus: String, Codable {
    case available      // 本 App 内已实现并且可以直接工作
    case limited        // 实现了，但受 iOS 限制只能做到一部分
    case blocked        // 需要配对 TLS 身份 / 系统级权限，App 内做不到
    case impossible     // iOS 沙盒机制上不允许（其它 App 也没有公开合规做法）

    var label: String {
        switch self {
        case .available: return "可用"
        case .limited:   return "受限"
        case .blocked:   return "受限"
        case .impossible: return "做不到"
        }
    }

    var symbol: String {
        switch self {
        case .available: return "checkmark.circle.fill"
        case .limited:   return "exclamationmark.circle.fill"
        case .blocked:   return "lock.circle.fill"
        case .impossible: return "xmark.circle.fill"
        }
    }

    var isUsable: Bool { self == .available || self == .limited }
}

struct PairingCapability: Identifiable, Equatable {
    var id: String { key }
    let key: String
    let title: String
    let status: PairingCapabilityStatus
    let detail: String
    let alternative: String
}

// MARK: - 能力清单

enum PairingCapabilities {

    /// 基于真实评估的能力矩阵。
    /// 参考：SideStore / AltStore / StikDebug 的实现方式，以及 iOS 17+ 的沙盒约束。
    static func all(hasPairing: Bool) -> [PairingCapability] {
        [
            PairingCapability(
                key: "pairing.import",
                title: "导入并校验配对文件",
                status: hasPairing ? .available : .limited,
                detail: hasPairing
                    ? "已导入配对文件，本地解析了公钥/证书字段并记录了公钥指纹。"
                    : "支持 jitterbugpair 生成的 plist 与电脑上 idevicepair 生成的 plist；未导入时只能查看说明。",
                alternative: "在电脑上用 jitterbugpair 或 `idevicepair pair` 生成，再通过「文件」导入。"),

            PairingCapability(
                key: "pairing.deviceInfo",
                title: "读取本机设备信息",
                status: .available,
                detail: "型号、系统版本、CPU 架构、内存、屏幕、Lumo 自身版本与沙盒路径，全部来自本机真实 API。",
                alternative: ""),

            PairingCapability(
                key: "pairing.ownProcess",
                title: "查看 Lumo 自己的进程",
                status: .available,
                detail: "当前 PID、线程数、驻留内存、启动时长。用 sysctl 与 ProcessInfo 实测。",
                alternative: ""),

            PairingCapability(
                key: "pairing.processList",
                title: "列出其它进程",
                status: .limited,
                detail: "实测：iOS 沙盒下 sysctl(KERN_PROC_ALL) 返回 errno 1（Operation not permitted），只能查看 Lumo 自身（KERN_PROC_PID）。工具会原样返回结果，不会编造。",
                alternative: "需要完整进程列表时，用电脑上的 `ideviceinfo` / Xcode Devices、StikDebug，或在 iOS 17.0 用 TrollStore 给 Lumo 带 platform-application 权限。"),

            PairingCapability(
                key: "jit.execMemory",
                title: "JIT（可执行内存 / mmap PROT_EXEC）",
                status: .limited,
                detail: "由签名权限决定：只有带 dynamic-codesigning 或被调试器附加时才允许。页面里的「JIT 与增强权限」会真实做一次 mmap 测试并读取本进程 entitlement 与调试器标志。",
                alternative: "iOS 17.0 可用 TrollStore 重新签名 Lumo 带上 dynamic-codesigning；其它版本用 SideJITServer / ios-deploy / StikDebug 调试启动。"),

            PairingCapability(
                key: "jit.external",
                title: "借助外部调试器开 JIT（SideJITServer / StikDebug）",
                status: .limited,
                detail: "Lumo 负责检测 get-task-allow 等权限、给出对应命令并准备配对文件；真正完成 debugserver 附加的是电脑上的 SideJITServer / ios-deploy 或设备上的 StikDebug（它们自带 OpenSSL 做 RSD/TLS 握手）。",
                alternative: "Mac/PC 上跑 SideJITServer，或设备上装 StikDebug 用同一份 jitterbugpair 配对文件。"),

            PairingCapability(
                key: "pairing.lockdownProbe",
                title: "探测本机 lockdownd（62078）",
                status: .available,
                detail: "通过 NWConnection 真实 TCP 连接本机 Wi-Fi 地址的 62078 端口，判断 lockdownd 是否在本机可达；不发送任何未加密的请求。",
                alternative: "需要 USB 时走 usbmuxd（127.0.0.1:27015），App 沙盒无法访问该 Unix socket。"),

            PairingCapability(
                key: "pairing.lockdownQuery",
                title: "通过 lockdownd 查询设备信息 / 启动服务",
                status: .blocked,
                detail: "Wi-Fi 同步的 lockdownd 要求 TLS 双向认证：客户端要用配对文件里的 HostCertificate + HostPrivateKey 组成 SecIdentity。iOS 公共 API 无法把原始私钥直接导入成 SecIdentity（StikDebug 内置 OpenSSL 绕过）。本 App 没有捆绑 OpenSSL。",
                alternative: "在电脑用 libimobiledevice（ideviceinfo / idevicedebug）或 StikDebug 完成；Lumo 界面保留了配对文件与连接参数，后续可接入 OpenSSL。"),

            PairingCapability(
                key: "pairing.debugserver",
                title: "启动 debugserver / attach / JIT",
                status: .blocked,
                detail: "需要先完成上面的 TLS lockdown 握手，再 StartService(com.apple.debugserver.DVTSecureSocketProxy)。依赖同一套被 iOS 阻止的客户端证书能力，且被调试 App 需要 get-task-allow 或由调试器启动。",
                alternative: "想开 JIT，用 StikDebug + 同一个配对文件在设备上启用；或用 Xcode / `debugserver` 从电脑附加。"),

            PairingCapability(
                key: "pairing.sandboxEscape",
                title: "读写其它 App 沙盒 / 系统目录",
                status: .impossible,
                detail: "iOS 把每个 App 关在各自的 Data/Containers 容器里，内核强制 container 隔离；即使拿到调试权限也只是调试目标进程，不会扩大本 App 的沙盒范围。",
                alternative: "Lumo 自己可控的范围是 Documents（含 work/、scripts/、creative/）、共享目录交换和 iSH Alpine 里的虚拟 /work；跨 App 只能走系统文件选择器或共享文件夹。"),

            PairingCapability(
                key: "pairing.appInstall",
                title: "通过配对文件安装 / 管理别的 App",
                status: .limited,
                detail: "iOS 禁止 App 调 MobileInstallation 安装其它 App；Lumo 的侧载页只能解析 IPA、做本地 OTA 清单和 AltServer 远程签名请求，真正的安装要交给系统确认或签名服务。",
                alternative: "AltStore / SideStore / 万能签 签名后用系统安装；Lumo 侧载页保留 IPA 解析、续签提醒和导入。")
        ]
    }
}

// MARK: - 配对文件解析结果

struct ParsedPairing: Equatable {
    var identifier: String
    var publicKey: Data
    var privateKey: Data
    var hostCertificate: Data?
    var hostPrivateKey: Data?
    var deviceCertificate: Data?
    var rootCertificate: Data?
    var rootPrivateKey: Data?
    var escrowBag: Data?
    var systemBUID: String?
    var wifiMACAddress: String?
    var deviceName: String?
    var productType: String?
    var iosVersion: String?

    var format: String {
        if hostCertificate != nil || deviceCertificate != nil { return "idevicepair" }
        if publicKey.count == 32 && privateKey.count == 32 { return "jitterbugpair" }
        return "unknown"
    }
}

enum PairingCodecError: LocalizedError, Equatable {
    case empty
    case notPlist
    case missingIdentifier
    case missingKey
    case badKeyLength(String, Int)
    case frameTooShort
    case frameTooLarge(Int)
    case badPlist(String)

    var errorDescription: String? {
        switch self {
        case .empty: return "文件为空"
        case .notPlist: return "不是有效的配对 plist"
        case .missingIdentifier: return "配对文件缺少 identifier / UniqueDeviceID"
        case .missingKey: return "配对文件缺少 public_key / HostCertificate 等密钥字段"
        case .badKeyLength(let name, let n): return "\(name) 长度异常（\(n) 字节）"
        case .frameTooShort: return "lockdown 数据不足 4 字节长度头"
        case .frameTooLarge(let n): return "lockdown 帧长度异常：\(n) 字节"
        case .badPlist(let s): return "lockdown 帧不是合法 plist：\(s)"
        }
    }
}

// MARK: - Lockdown 协议编解码（纯函数，可独立测试）

enum LockdownCodec {

    static let maxFrameBytes = 4 * 1024 * 1024

    // 请求构造

    static func queryType(label: String = "Lumo") -> [String: Any] {
        ["Label": label, "Request": "QueryType"]
    }

    static func getValue(_ key: String, label: String = "Lumo") -> [String: Any] {
        ["Label": label, "Key": key, "Request": "GetValue"]
    }

    static func startService(_ service: String, label: String = "Lumo") -> [String: Any] {
        ["Label": label, "Request": "StartService", "Service": service]
    }

    static func pairingRecordMessage(deviceID: String, escape: Bool = false, label: String = "Lumo") -> [String: Any] {
        var m: [String: Any] = [
            "Label": label,
            "Request": "Pair",
            "PairRecord": deviceID,
            "ProtocolVersion": "2"
        ]
        if escape { m["PairingOptions"] = ["Escape": true] }
        return m
    }

    // 帧：4 字节大端长度 + XML plist

    static func frame(_ message: [String: Any]) throws -> Data {
        let plist = try PropertyListSerialization.data(fromPropertyList: message, format: .xml, options: 0)
        guard plist.count <= maxFrameBytes else { throw PairingCodecError.frameTooLarge(plist.count) }
        var out = Data(capacity: 4 + plist.count)
        var len = UInt32(plist.count).bigEndian
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(plist)
        return out
    }

    /// 从流式缓冲里解出一帧；不足时返回 nil 并保留原缓冲
    static func unframe(_ buffer: Data) throws -> (message: [String: Any], consumed: Int)? {
        guard buffer.count >= 4 else { return nil }
        let n = buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        if n <= 0 || n > maxFrameBytes { throw PairingCodecError.frameTooLarge(n) }
        guard buffer.count >= 4 + n else { return nil }
        // 注意：buffer 可能是 Data 切片（startIndex 不为 0），必须按 startIndex 取范围
        let start = buffer.startIndex
        let body = Data(buffer[(start + 4)..<(start + 4 + n)])
        guard let obj = try? PropertyListSerialization.propertyList(from: body, options: [], format: nil) as? [String: Any] else {
            throw PairingCodecError.badPlist("无法解析")
        }
        return (obj, 4 + n)
    }

    /// 从流式缓冲里解出全部完整帧
    static func unframeAll(_ buffer: Data) throws -> (messages: [[String: Any]], remaining: Data) {
        var rest = buffer
        var out: [[String: Any]] = []
        while let step = try unframe(rest) {
            out.append(step.message)
            rest = rest.dropFirst(step.consumed)
            if out.count > 64 { break }
        }
        return (out, rest)
    }

    static func isError(_ message: [String: Any]) -> String? {
        message["Error"] as? String
    }

    // 配对文件解析

    static func parsePairing(_ data: Data) throws -> ParsedPairing {
        guard !data.isEmpty else { throw PairingCodecError.empty }
        guard let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw PairingCodecError.notPlist
        }
        let identifier = (raw["identifier"] as? String)
            ?? (raw["UniqueDeviceID"] as? String)
            ?? ""
        guard !identifier.isEmpty else { throw PairingCodecError.missingIdentifier }

        let publicKey = (raw["public_key"] as? Data)
            ?? (raw["DevicePublicKey"] as? Data)
            ?? Data()
        let privateKey = (raw["private_key"] as? Data) ?? Data()
        let hostCert = raw["HostCertificate"] as? Data
        let hostKey = raw["HostPrivateKey"] as? Data
        let deviceCert = raw["DeviceCertificate"] as? Data
        let rootCert = raw["RootCertificate"] as? Data
        let rootKey = raw["RootPrivateKey"] as? Data
        let escrow = raw["EscrowBag"] as? Data

        if publicKey.isEmpty && hostCert == nil {
            throw PairingCodecError.missingKey
        }
        // jitterbugpair 是 ed25519 32 字节钥匙；idevicepair 是 DER 证书
        if let alt = raw["alt_irk"] as? Data {
            // jitterbugpair 的 alt_irk 是 16 字节
            if alt.count != 16 { throw PairingCodecError.badKeyLength("alt_irk", alt.count) }
        }
        if let hk = hostKey, hk.count < 64 { throw PairingCodecError.badKeyLength("HostPrivateKey", hk.count) }
        if let dc = deviceCert, dc.count < 64 { throw PairingCodecError.badKeyLength("DeviceCertificate", dc.count) }
        if !publicKey.isEmpty && publicKey.count != 32 && publicKey.count < 64 {
            throw PairingCodecError.badKeyLength("public_key", publicKey.count)
        }

        return ParsedPairing(
            identifier: identifier,
            publicKey: publicKey,
            privateKey: privateKey,
            hostCertificate: hostCert,
            hostPrivateKey: hostKey,
            deviceCertificate: deviceCert,
            rootCertificate: rootCert,
            rootPrivateKey: rootKey,
            escrowBag: escrow,
            systemBUID: raw["SystemBUID"] as? String,
            wifiMACAddress: raw["WiFiMACAddress"] as? String,
            deviceName: raw["DeviceName"] as? String,
            productType: raw["ProductType"] as? String,
            iosVersion: raw["ProductVersion"] as? String)
    }

    /// 公钥指纹：SHA-256 十六进制前 16 位，仅用于界面显示
    static func fingerprint(_ data: Data) -> String {
        guard !data.isEmpty else { return "—" }
        return PairingHash.sha256Hex(data).prefix(16).uppercased() + "…"
    }
}

// MARK: - 小工具

enum Endian {
    static func be32(_ value: UInt32) -> Data {
        var v = value.bigEndian
        return withUnsafeBytes(of: &v) { Data($0) }
    }
    static func readBE32(_ data: Data) -> UInt32 {
        data.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }
}
