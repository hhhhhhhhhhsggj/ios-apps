import Foundation

// MARK: - 已安装（已签名）的 App

struct SignedApp: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var bundleID: String
    var version: String
    /// 沙盒内 IPA 相对路径
    var ipaPath: String
    var iconFile: String?
    var signedAt: Date
    var expiresAt: Date
    var autoRenew: Bool = true
    /// 是否已经真正装上（导入时是 false，等用户执行安装）
    var installed: Bool = false
    var lastError: String?
    var lastAttempt: Date?
    /// 应用是否需要调试权限连接（Windows 的 Topics）
    var topics: [String] = []

    /// 距过期还有多少秒
    var remaining: TimeInterval { expiresAt.timeIntervalSinceNow }

    var daysLeft: Int { max(0, Int(ceil(remaining / 86400))) }

    var isExpiringSoon: Bool { remaining < 48 * 3600 && remaining > 0 }
    var isExpired: Bool { remaining <= 0 }
}

// MARK: - 证书 / 描述文件

struct SigningProfile: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    /// .p12 相对路径
    var p12Path: String
    /// .mobileprovision 相对路径
    var provisionPath: String
    var teamID: String = ""
    var expiresAt: Date?
    var p12PasswordHint: String = ""
}

// MARK: - 签名后端

enum BackendMode: String, Codable, CaseIterable, Identifiable {
    /// 自建签名服务（POST 上传 IPA，返回签名后的 IPA + 安装清单）
    case remoteSigner
    /// 与本机同一局域网内的 AltServer（AltStore 兼容协议）
    case altServer
    /// SideStore 风格：设备本地签名（依赖内嵌 anisette + AltSign）
    case localOnly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .remoteSigner: return "远程签名服务"
        case .altServer:    return "局域网 AltServer"
        case .localOnly:    return "设备本地签名（未集成）"
        }
    }
}

struct BackendConfig: Codable {
    var mode: BackendMode = .remoteSigner
    /// 例如 https://sign.example.com 或 http://192.168.1.10:6969
    var url: String = ""
    var token: String = ""
    /// AltServer 的 Apple ID（仅 altServer 模式）
    var appleID: String = ""
    /// anisette 服务器（仅 localOnly 模式）
    var anisetteURL: String = ""
    /// 是否在安装后自动续签
    var autoRenewDefault: Bool = true
}

// MARK: - IPA 元信息

struct IPAInfo {
    var bundleID: String
    var name: String
    var version: String
    var build: String
    var minOS: String
    var executable: String
    /// Payload/xxx.app 在 zip 内的前缀
    var appPrefix: String
    var iconData: Data?
}

// MARK: - 日志

struct LogEntry: Identifiable, Equatable {
    enum Level: String { case info, warn, error, success }
    var id = UUID()
    var date = Date()
    var level: Level
    var text: String

    var icon: String {
        switch level {
        case .info:    return "info.circle"
        case .warn:    return "exclamationmark.triangle"
        case .error:   return "xmark.octagon"
        case .success: return "checkmark.circle"
        }
    }
}

// MARK: - 错误

enum SideloadError: LocalizedError {
    case zip(String)
    case invalidIPA(String)
    case noProfile
    case backend(String)
    case install(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .zip(let s):        return "IPA 解压失败：\(s)"
        case .invalidIPA(let s): return "不是有效的 IPA：\(s)"
        case .noProfile:         return "请先导入证书与描述文件"
        case .backend(let s):    return "签名服务错误：\(s)"
        case .install(let s):    return "安装失败：\(s)"
        case .cancelled:         return "已取消"
        }
    }
}

// MARK: - 容错编解码

extension SignedApp {
    enum CodingKeys: String, CodingKey {
        case id, name, bundleID, version, ipaPath, iconFile
        case signedAt, expiresAt, autoRenew, installed, lastError, lastAttempt, topics
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未知"
        bundleID = try c.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "0"
        ipaPath = try c.decodeIfPresent(String.self, forKey: .ipaPath) ?? ""
        iconFile = try c.decodeIfPresent(String.self, forKey: .iconFile)
        signedAt = try c.decodeIfPresent(Date.self, forKey: .signedAt) ?? Date()
        expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt) ?? Date()
        autoRenew = try c.decodeIfPresent(Bool.self, forKey: .autoRenew) ?? true
        installed = try c.decodeIfPresent(Bool.self, forKey: .installed) ?? true
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        lastAttempt = try c.decodeIfPresent(Date.self, forKey: .lastAttempt)
        topics = try c.decodeIfPresent([String].self, forKey: .topics) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(bundleID, forKey: .bundleID)
        try c.encode(version, forKey: .version)
        try c.encode(ipaPath, forKey: .ipaPath)
        try c.encodeIfPresent(iconFile, forKey: .iconFile)
        try c.encode(signedAt, forKey: .signedAt)
        try c.encode(expiresAt, forKey: .expiresAt)
        try c.encode(autoRenew, forKey: .autoRenew)
        try c.encode(installed, forKey: .installed)
        try c.encodeIfPresent(lastError, forKey: .lastError)
        try c.encodeIfPresent(lastAttempt, forKey: .lastAttempt)
        try c.encode(topics, forKey: .topics)
    }
}
