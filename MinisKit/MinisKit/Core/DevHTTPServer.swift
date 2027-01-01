import Foundation
import CoreFoundation
import Network
import Darwin
import Security

// MinisKit 本机开发 HTTP 服务（用户主动启动；静态站点只读 + /api 交互式 JSON 端点）。
// 与 Sideload/LocalHTTPServer 完全独立：不共享单例、队列、端口和路由。
// 安全边界：
//  - 默认只监听 127.0.0.1；局域网模式必须每次启动显式确认，并要求每请求令牌。
//    接入 App 时若启用局域网，需在 Info.plist 提供 NSLocalNetworkUsageDescription（本分支未改现有 Info.plist）。
//  - 静态站点（work/Sites）仍然只读：只允许 GET / HEAD / OPTIONS，只提供普通文件（不跟随符号链接，不列目录）。
//  - 交互式 JSON 端点（/api/state、/api/echo）支持 POST / PUT / PATCH / DELETE，
//    但只解析有上限的小请求体（≤ DevBodyPolicy.maxBodyBytes）、只接受 application/json 对象；
//    状态只存在于内存，绝不落盘、不改写 work/Sites、不执行任何外部命令。
//  - CORS 只回显白名单内的回环源（永不 `*`、不下发 Allow-Credentials），局域网模式完全不发 CORS 头。
//  - 只监听私有地址来源（回环 / RFC1918 / 链路本地），不提供公网绑定或端口映射。
//  - 不执行命令、不写文件、不读写凭据；日志只记录路径（不含查询参数、请求头、请求体、令牌）。

// MARK: - 对外模型

enum DevServerExposure: Equatable {
    case loopbackOnly
    case lan(confirmed: Bool)
}

enum DevServerError: LocalizedError, Equatable {
    case invalidPort
    case lanRequiresConfirmation
    case siteRootUnavailable(String)
    case listenerFailed(String)
    case portInUse(UInt16)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .invalidPort:
            return "端口需为 1024–65535（0 表示自动分配）"
        case .lanRequiresConfirmation:
            return "局域网访问必须显式确认后才能开启"
        case .siteRootUnavailable(let reason):
            return "站点目录不可用：\(reason)"
        case .listenerFailed(let reason):
            return "监听失败：\(reason)"
        case .portInUse(let port):
            return "端口 \(port) 已被占用：请更换端口，或先停止占用该端口的服务后重试（未启动，不会伪装成已连接）"
        case .timedOut:
            return "启动超时（旧监听可能尚未释放端口），请稍后重试或更换端口"
        }
    }
}

struct DevServerLogEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let time: Date
    let method: String
    let path: String
    let status: Int
    let bytes: Int
    let ms: Int
    let note: String
}

struct DevServerSnapshot: Equatable {
    var isRunning = false
    var port: UInt16 = 0
    var lanEnabled = false
    var localURL: String?
    var lanURLs: [String] = []
    var token: String?
    var siteRootLabel = "work/Sites"
    var siteRootReady = false
    var activeConnections = 0
    var maxConcurrency = 0
    var totalRequests = 0
    var bytesSent = 0
    var streamedFiles = 0
    var chunkedFiles = 0
    var chunkBytes = 0
    var startedAt: Date?
    var lastError: String?
    /// 监听暂时不可用（系统挂起、端口被占用等）时的说明；恢复为 nil。
    var listenerIssue: String?
    /// 最近一次启动是否因端口冲突失败。
    var portConflict = false
    var logs: [DevServerLogEntry] = []
}

// MARK: - 请求目标解析

enum DevTargetReject: Error, Equatable {
    case badRequest(String)
    case forbidden(String)
}

struct DevRequestTarget: Equatable {
    let segments: [String]
    let trailingSlash: Bool
    /// 原始查询串，仅用于令牌校验；任何日志都不记录它。
    let query: String

    var normalizedPath: String {
        if segments.isEmpty { return "/" }
        let base = "/" + segments.joined(separator: "/")
        return trailingSlash ? base + "/" : base
    }

    var isAPI: Bool { segments.first == "api" }
}

enum DevTargetParser {
    static let maxTargetBytes = 2048

    static func parse(_ raw: String) -> Result<DevRequestTarget, DevTargetReject> {
        guard !raw.isEmpty, raw.count <= maxTargetBytes else {
            return .failure(.badRequest("请求目标过长或为空"))
        }
        guard raw.hasPrefix("/") else {
            return .failure(.badRequest("只接受源站相对路径"))
        }
        guard !raw.contains("#") else {
            return .failure(.badRequest("不接受片段"))
        }
        for scalar in raw.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7f {
            return .failure(.badRequest("请求目标含控制字符"))
        }
        let parts = raw.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathPart = String(parts[0])
        let query = parts.count > 1 ? String(parts[1]) : ""
        let lowerPath = pathPart.lowercased()
        if lowerPath.contains("%2f") || lowerPath.contains("%5c") || lowerPath.contains("%00") {
            return .failure(.forbidden("拒绝编码后的路径分隔符"))
        }
        let rawSegments = pathPart.split(separator: "/", omittingEmptySubsequences: true)
        let trailingSlash = pathPart.count > 1 && pathPart.hasSuffix("/")
        var segments: [String] = []
        segments.reserveCapacity(rawSegments.count)
        for piece in rawSegments {
            let rawSeg = String(piece)
            guard let decoded = rawSeg.removingPercentEncoding else {
                return .failure(.badRequest("百分号编码无效"))
            }
            guard !decoded.isEmpty else {
                return .failure(.badRequest("路径段为空"))
            }
            guard decoded != ".", decoded != ".." else {
                return .failure(.forbidden("拒绝路径越界"))
            }
            guard !decoded.hasPrefix(".") else {
                return .failure(.forbidden("拒绝隐藏文件"))
            }
            if decoded.contains("/") || decoded.contains("\\") {
                return .failure(.forbidden("拒绝路径越界"))
            }
            for scalar in decoded.unicodeScalars where scalar.value == 0 || scalar.value < 0x20 || scalar.value == 0x7f {
                return .failure(.forbidden("拒绝路径越界"))
            }
            guard decoded.utf8.count <= 255 else {
                return .failure(.badRequest("路径段过长"))
            }
            segments.append(decoded)
        }
        return .success(DevRequestTarget(segments: segments, trailingSlash: trailingSlash, query: query))
    }
}

// MARK: - 请求头解析

struct DevHTTPRequest: Equatable {
    let method: String
    let target: DevRequestTarget
    let version: String
    let headers: [String: String]
    /// 请求声明的 body 长度（0 表示没有 body）。超过上限时在解析阶段直接 413，不会读入内存。
    let contentLength: Int

    var contentType: String? { headers["content-type"] }
}

struct DevHTTPReject: Error, Equatable {
    let status: Int
    let message: String
    let note: String
    let method: String
    let path: String
}

enum DevRequestParser {
    static let maxHeaderBytes = 16 * 1024
    static let maxHeaderCount = 64
    static let maxHeaderValueBytes = 8192

    static func parse(_ headData: Data) throws -> DevHTTPRequest {
        guard let text = String(data: headData, encoding: .utf8) else {
            throw reject(400, "请求头不是 UTF-8", "-", "/")
        }
        for scalar in text.unicodeScalars {
            if (scalar.value < 0x20 && scalar != "\r" && scalar != "\n" && scalar != "\t") || scalar.value == 0x7f {
                throw reject(400, "请求头含控制字符", "-", "/")
            }
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            throw reject(400, "请求行为空", "-", "/")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else {
            throw reject(400, "请求行格式错误", "-", "/")
        }
        let method = parts[0]
        let rawTarget = parts[1]
        let version = parts[2]
        guard !method.isEmpty, method.count <= 16, method.unicodeScalars.allSatisfy({ isLetter($0) }) else {
            throw reject(400, "请求方法非法", "-", "/")
        }
        let logPath = DevLogSanitizer.path(rawTarget)
        guard rawTarget.utf8.count <= DevTargetParser.maxTargetBytes else {
            throw reject(400, "请求目标过长", method, "/")
        }
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            throw reject(400, "只支持 HTTP/1.1", method, logPath)
        }
        guard rawTarget.hasPrefix("/") else {
            throw reject(400, "只接受源站相对路径", method, "/")
        }
        let target: DevRequestTarget
        switch DevTargetParser.parse(rawTarget) {
        case .success(let value):
            target = value
        case .failure(let rejection):
            switch rejection {
            case .badRequest(let message):
                throw DevHTTPReject(status: 400, message: message, note: "目标非法", method: method, path: logPath)
            case .forbidden(let message):
                throw DevHTTPReject(status: 403, message: message, note: "目标被拒", method: method, path: logPath)
            }
        }

        var headers: [String: String] = [:]
        var count = 0
        for line in lines.dropFirst() {
            if line.isEmpty { continue }
            count += 1
            if count > maxHeaderCount {
                throw reject(431, "请求头过多", method, logPath)
            }
            guard let colon = line.firstIndex(of: ":") else {
                throw reject(400, "请求头格式错误", method, logPath)
            }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty, name.count <= 64, name.unicodeScalars.allSatisfy({ isTokenChar($0) }) else {
                throw reject(400, "请求头名称非法", method, logPath)
            }
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard value.utf8.count <= maxHeaderValueBytes else {
                throw reject(431, "请求头过长", method, logPath)
            }
            guard !value.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 0x7f }) else {
                throw reject(400, "请求头含控制字符", method, logPath)
            }
            if name == "host", headers["host"] != nil {
                throw reject(400, "重复的 Host", method, logPath)
            }
            headers[name] = value
        }
        guard let host = headers["host"], !host.isEmpty else {
            throw reject(400, "缺少 Host", method, logPath)
        }
        if headers["transfer-encoding"] != nil {
            throw reject(400, "不接受分块传输编码", method, logPath)
        }
        if headers["expect"] != nil {
            throw reject(400, "不支持 Expect", method, logPath)
        }
        var contentLength = 0
        if let rawLength = headers["content-length"] {
            let trimmed = rawLength.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  trimmed.count <= 9,
                  trimmed.allSatisfy({ $0.isNumber }),
                  let length = Int(trimmed),
                  length >= 0 else {
                throw reject(400, "Content-Length 非法", method, logPath)
            }
            guard length <= DevBodyPolicy.maxBodyBytes else {
                throw DevHTTPReject(status: 413, message: "请求体过大", note: "请求体超过上限", method: method, path: logPath)
            }
            contentLength = length
        }
        if let encoding = headers["content-encoding"] {
            let value = encoding.trimmingCharacters(in: .whitespaces).lowercased()
            if !value.isEmpty && value != "identity" {
                throw DevHTTPReject(status: 415, message: "不支持压缩请求体", note: "Content-Encoding 不支持", method: method, path: logPath)
            }
        }
        return DevHTTPRequest(method: method, target: target, version: version, headers: headers, contentLength: contentLength)
    }

    static func reject(_ status: Int, _ message: String, _ method: String, _ path: String) -> DevHTTPReject {
        DevHTTPReject(status: status, message: message, note: message, method: method, path: path)
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static func isTokenChar(_ scalar: Unicode.Scalar) -> Bool {
        if (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122) {
            return true
        }
        let extra: Set<UInt32> = [33, 35, 36, 37, 38, 39, 42, 43, 45, 46, 94, 95, 96, 124, 126]
        return extra.contains(scalar.value)
    }
}

// MARK: - Host 校验（防 DNS Rebinding）

enum DevHostPolicy {
    static func normalizedHost(_ header: String) -> String? {
        var value = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard !value.isEmpty, value.count <= 255 else { return nil }
        if value.contains("@") || value.contains("/") || value.contains("\\") { return nil }
        if value.hasPrefix("[") {
            guard let end = value.firstIndex(of: "]") else { return nil }
            let inner = String(value[value.index(after: value.startIndex)..<end])
            let rest = value[value.index(after: end)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else { return nil }
                let port = rest.dropFirst()
                guard !port.isEmpty, port.allSatisfy({ $0.isNumber }) else { return nil }
            }
            guard !inner.isEmpty else { return nil }
            return inner
        }
        let pieces = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        if pieces.count == 2 {
            let port = pieces[1]
            guard !port.isEmpty, port.allSatisfy({ $0.isNumber }) else { return nil }
            value = String(pieces[0])
        }
        while value.hasSuffix(".") { value.removeLast() }
        guard !value.isEmpty, !value.hasPrefix(".") else { return nil }
        return value
    }

    static func isAllowed(hostHeader: String, lanIPs: [String], lanEnabled: Bool) -> Bool {
        guard let host = normalizedHost(hostHeader) else { return false }
        if host == "127.0.0.1" || host == "localhost" || host == "::1" { return true }
        guard lanEnabled else { return false }
        if lanIPs.contains(host) { return true }
        if host.hasSuffix(".local") {
            let name = host.dropLast(6)
            guard !name.isEmpty, name.count <= 63 else { return false }
            return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
        return false
    }
}

// MARK: - 方法策略（静态站点只读；/api/state、/api/echo 可交互）

enum DevMethodPolicy {
    static let siteAllowed: [String] = ["GET", "HEAD", "OPTIONS"]
    static let apiReadOnly: [String] = ["GET", "HEAD", "OPTIONS"]
    static let apiInteractive: [String] = ["GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"]
    /// 允许携带请求体的方法（GET / HEAD / OPTIONS / DELETE 仍然禁止请求体）。
    static let bodyMethods: Set<String> = ["POST", "PUT", "PATCH"]
    static let knownEndpoints: [String] = ["/api/health", "/api/files", "/api/state", "/api/echo"]

    static func allowedMethods(for target: DevRequestTarget) -> [String] {
        guard target.isAPI else { return siteAllowed }
        switch target.segments {
        case ["api", "echo"], ["api", "state"]:
            return apiInteractive
        default:
            return apiReadOnly
        }
    }

    static func isKnownAPI(_ target: DevRequestTarget) -> Bool {
        let segments = target.segments
        return segments == ["api", "health"] || segments == ["api", "files"] || segments == ["api", "state"] || segments == ["api", "echo"]
    }

    static func methodAllowed(_ method: String, for target: DevRequestTarget) -> Bool {
        allowedMethods(for: target).contains(method)
    }

    static func acceptsBody(_ method: String) -> Bool {
        bodyMethods.contains(method)
    }
}

// MARK: - 请求体策略（有限、仅 JSON 对象）

struct DevBodyError: Error, Equatable {
    let status: Int
    let message: String
    let note: String
}

enum DevBodyPolicy {
    /// 请求体硬上限：超过即在解析阶段 413 拒绝，不读入内存。
    static let maxBodyBytes = 16 * 1024
    static let jsonContentType = "application/json"
    static let maxStateKeys = 24
    static let maxStateKeyLength = 64
    static let maxStateValueLength = 256

    static func baseContentType(_ raw: String?) -> String {
        guard let raw = raw else { return "" }
        let lower = raw.trimmingCharacters(in: .whitespaces).lowercased()
        return lower.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? lower
    }

    /// 只接受 Content-Type: application/json 的非空 JSON 对象。
    static func parseJSONObject(body: Data, contentType: String?) throws -> [String: Any] {
        let base = baseContentType(contentType)
        guard !base.isEmpty else {
            throw DevBodyError(status: 415, message: "只接受 application/json 请求体（缺少 Content-Type）", note: "缺少 JSON Content-Type")
        }
        guard base == jsonContentType else {
            throw DevBodyError(status: 415, message: "只接受 application/json 请求体", note: "Content-Type 不支持")
        }
        guard !body.isEmpty else {
            throw DevBodyError(status: 400, message: "请求体为空，需要 JSON 对象", note: "请求体为空")
        }
        guard body.count <= maxBodyBytes else {
            throw DevBodyError(status: 413, message: "请求体过大", note: "请求体超过上限")
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: body, options: [])
        } catch {
            throw DevBodyError(status: 400, message: "JSON 解析失败", note: "JSON 解析失败")
        }
        guard let object = parsed as? [String: Any] else {
            throw DevBodyError(status: 400, message: "JSON 必须是对象", note: "JSON 不是对象")
        }
        return object
    }
}

/// 已解析的请求体（只在状态队列内使用）。
struct DevParsedBody {
    let object: [String: Any]
    let byteCount: Int
    let contentType: String
}

// MARK: - CORS 策略（仅回环源，永不通配）

enum DevCORSPolicy {
    static let allowHeaders = "Content-Type, X-DevServer-Token, Authorization"
    static let maxAgeSeconds = 600

    /// 只有回环源（http://127.0.0.1[:port] / http://localhost[:port] / http://[::1][:port]）会被回显；
    /// 局域网模式一律不发 CORS 头；永不返回 `*`，也不下发 Allow-Credentials。
    static func allowedOrigin(_ rawHeader: String, lanEnabled: Bool) -> String? {
        guard !lanEnabled else { return nil }
        let value = rawHeader.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value.utf8.count <= 128 else { return nil }
        guard value.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7f }) else { return nil }
        let lower = value.lowercased()
        guard lower.hasPrefix("http://") else { return nil }
        let rest = String(lower.dropFirst("http://".count))
        guard !rest.isEmpty, !rest.contains("/"), !rest.contains("@"), !rest.contains("?"), !rest.contains("#") else { return nil }
        let hostPart: String
        let portPart: String?
        if rest.hasPrefix("[") {
            guard let end = rest.firstIndex(of: "]") else { return nil }
            hostPart = String(rest[rest.index(after: rest.startIndex)..<end])
            let tail = rest[rest.index(after: end)...]
            if tail.isEmpty {
                portPart = nil
            } else {
                guard tail.hasPrefix(":") else { return nil }
                portPart = String(tail.dropFirst())
            }
        } else {
            let pieces = rest.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            hostPart = String(pieces[0])
            portPart = pieces.count == 2 ? String(pieces[1]) : nil
        }
        if let portPart = portPart {
            guard !portPart.isEmpty, portPart.count <= 5, portPart.allSatisfy({ $0.isNumber }),
                  let number = Int(portPart), (1...65535).contains(number) else { return nil }
        }
        guard hostPart == "127.0.0.1" || hostPart == "localhost" || hostPart == "::1" else { return nil }
        return value
    }
}

// MARK: - 内存状态（/api/state，仅内存、有上限、不落盘）

enum DevStateValue: Equatable {
    case text(String)
    case number(Double)
    case flag(Bool)
    case nothing

    var json: Any {
        switch self {
        case .text(let value): return value
        case .number(let value): return value
        case .flag(let value): return value
        case .nothing: return NSNull()
        }
    }

    static func scalar(_ raw: Any, maxLength: Int = DevBodyPolicy.maxStateValueLength) -> DevStateValue? {
        if raw is NSNull { return .nothing }
        if let text = raw as? String {
            guard text.count <= maxLength else { return nil }
            return .text(text)
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .flag(number.boolValue)
            }
            let value = number.doubleValue
            guard value.isFinite else { return nil }
            return .number(value)
        }
        return nil
    }
}

/// 只在服务器状态队列上访问，不需要锁，不持久化。
final class DevStateStore {
    private var values: [String: DevStateValue] = [:]
    private(set) var revision = 0
    private(set) var updatedAt: Date?

    static let maxKeys = DevBodyPolicy.maxStateKeys
    static let maxKeyLength = DevBodyPolicy.maxStateKeyLength

    var count: Int { values.count }

    var jsonValues: [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in values {
            out[key] = value.json
        }
        return out
    }

    static func isValidKey(_ key: String) -> Bool {
        guard !key.isEmpty, key.count <= maxKeyLength else { return false }
        for scalar in key.unicodeScalars {
            let v = scalar.value
            let isLetter = (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isDigit = v >= 48 && v <= 57
            let isPunct = v == 95 || v == 45 || v == 46
            if !(isLetter || isDigit || isPunct) { return false }
        }
        return true
    }

    struct ApplyResult {
        let applied: [String]
        let ignored: [String]
        let removed: Int
    }

    /// - replaceAll：整体替换（PUT）
    /// - onlyExisting：只更新已存在的键（PATCH），未知键进入 ignored
    func merge(_ object: [String: Any], replaceAll: Bool, onlyExisting: Bool) throws -> ApplyResult {
        var next: [String: DevStateValue] = replaceAll ? [:] : values
        var applied: [String] = []
        var ignored: [String] = []
        for key in object.keys.sorted() {
            guard DevStateStore.isValidKey(key) else {
                throw DevBodyError(status: 400, message: "状态键非法：\(key.prefix(24))", note: "状态键非法")
            }
            guard let value = DevStateValue.scalar(object[key] ?? NSNull()) else {
                throw DevBodyError(status: 400, message: "状态值只支持字符串/数字/布尔/null，且字符串不超过 \(DevBodyPolicy.maxStateValueLength) 字符", note: "状态值不支持")
            }
            if onlyExisting && values[key] == nil {
                ignored.append(key)
                continue
            }
            next[key] = value
            applied.append(key)
        }
        guard next.count <= DevStateStore.maxKeys else {
            throw DevBodyError(status: 400, message: "状态键过多（上限 \(DevStateStore.maxKeys) 个）", note: "状态键过多")
        }
        let removed = values.keys.filter { next[$0] == nil }.count
        values = next
        revision += 1
        updatedAt = Date()
        return ApplyResult(applied: applied, ignored: ignored, removed: removed)
    }

    func clear() -> Int {
        let removed = values.count
        values.removeAll()
        revision += 1
        updatedAt = Date()
        return removed
    }
}

// MARK: - MIME

enum DevMIME {
    private static let table: [String: String] = [
        "html": "text/html; charset=utf-8",
        "htm": "text/html; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "mjs": "text/javascript; charset=utf-8",
        "json": "application/json; charset=utf-8",
        "map": "application/json; charset=utf-8",
        "txt": "text/plain; charset=utf-8",
        "md": "text/markdown; charset=utf-8",
        "csv": "text/csv; charset=utf-8",
        "xml": "application/xml; charset=utf-8",
        "svg": "image/svg+xml",
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "gif": "image/gif",
        "webp": "image/webp",
        "avif": "image/avif",
        "ico": "image/x-icon",
        "pdf": "application/pdf",
        "wasm": "application/wasm",
        "mp3": "audio/mpeg",
        "m4a": "audio/mp4",
        "wav": "audio/wav",
        "mp4": "video/mp4",
        "webm": "video/webm",
        "mov": "video/quicktime",
        "woff": "font/woff",
        "woff2": "font/woff2",
        "ttf": "font/ttf",
        "otf": "font/otf",
        "zip": "application/zip"
    ]

    static func type(forPathExtension ext: String) -> String {
        table[ext.lowercased()] ?? "application/octet-stream"
    }

    static func type(for url: URL) -> String {
        type(forPathExtension: url.pathExtension)
    }
}

// MARK: - 站点路径解析（只读 work/Sites）

enum DevSiteResolution: Equatable {
    case file(URL)
    case redirect(String)
    case notFound(String)
    case forbidden(String)
    case unavailable(String)
}

enum DevSiteResolver {
    static func lstatKind(_ path: String) -> mode_t? {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return st.st_mode & S_IFMT
    }

    static func isSymlink(_ path: String) -> Bool {
        lstatKind(path) == S_IFLNK
    }

    static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// 返回 nil 表示站点根可用；否则返回不含绝对路径的简短原因。
    static func checkSiteRoot(_ siteRoot: URL) -> String? {
        let path = siteRoot.standardizedFileURL.path
        guard let kind = lstatKind(path) else { return "work/Sites 尚未创建" }
        if kind == S_IFLNK { return "work/Sites 不能是符号链接" }
        guard kind == S_IFDIR else { return "work/Sites 不是文件夹" }
        let parent = siteRoot.deletingLastPathComponent().path
        if lstatKind(parent) == S_IFLNK { return "work 不能是符号链接" }
        return nil
    }

    static func resolve(target: DevRequestTarget, siteRoot: URL) -> DevSiteResolution {
        if let problem = checkSiteRoot(siteRoot) {
            return .unavailable(problem)
        }
        let rootPath = siteRoot.standardizedFileURL.path
        let canonicalRoot = canonicalPath(siteRoot)
        var rel = target.segments
        if rel.isEmpty {
            rel = ["index.html"]
        } else {
            let dirPath = rootPath + "/" + rel.joined(separator: "/")
            if isSymlink(dirPath) {
                return .forbidden("拒绝符号链接")
            }
            if lstatKind(dirPath) == S_IFDIR {
                if !target.trailingSlash {
                    return .redirect(target.normalizedPath + "/")
                }
                rel.append("index.html")
            }
        }
        var current = rootPath
        for (index, segment) in rel.enumerated() {
            current += "/" + segment
            guard let kind = lstatKind(current) else {
                return .notFound("文件不存在")
            }
            if kind == S_IFLNK {
                return .forbidden("拒绝符号链接")
            }
            let isLast = index == rel.count - 1
            if isLast {
                if kind == S_IFDIR {
                    return .notFound("不提供目录列表")
                }
                guard kind == S_IFREG else {
                    return .forbidden("只提供普通文件")
                }
            } else if kind != S_IFDIR {
                return .notFound("文件不存在")
            }
        }
        let finalURL = URL(fileURLWithPath: current)
        let canonicalFinal = canonicalPath(finalURL)
        guard canonicalFinal == canonicalRoot || canonicalFinal.hasPrefix(canonicalRoot + "/") else {
            return .forbidden("路径越界")
        }
        return .file(finalURL)
    }
}

// MARK: - /api/files 真实目录快照

struct DevFileEntry: Codable, Equatable {
    let path: String
    let type: String
    let size: Int64
    let modified: Int
}

enum DevSiteListing {
    static let defaultMaxEntries = 500
    static let maxDepth = 6

    static func list(siteRoot: URL, maxEntries: Int = 500) -> (available: Bool, entries: [DevFileEntry], truncated: Bool, reason: String?) {
        if let problem = DevSiteResolver.checkSiteRoot(siteRoot) {
            return (false, [], false, problem)
        }
        let rootPath = siteRoot.standardizedFileURL.path
        var entries: [DevFileEntry] = []
        var truncated = false

        func walk(_ relative: String, depth: Int) {
            if truncated { return }
            if depth > maxDepth {
                truncated = true
                return
            }
            let dirPath = relative.isEmpty ? rootPath : rootPath + "/" + relative
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dirPath) else { return }
            for name in names.sorted() {
                if truncated { return }
                if name.hasPrefix(".") { continue }
                let rel = relative.isEmpty ? name : relative + "/" + name
                let full = rootPath + "/" + rel
                guard let kind = DevSiteResolver.lstatKind(full) else { continue }
                if kind == S_IFLNK { continue }
                if entries.count >= maxEntries {
                    truncated = true
                    return
                }
                var st = stat()
                guard Darwin.lstat(full, &st) == 0 else { continue }
                if kind == S_IFDIR {
                    entries.append(DevFileEntry(path: rel, type: "directory", size: 0, modified: Int(st.st_mtimespec.tv_sec)))
                    walk(rel, depth: depth + 1)
                } else if kind == S_IFREG {
                    entries.append(DevFileEntry(path: rel, type: "file", size: Int64(st.st_size), modified: Int(st.st_mtimespec.tv_sec)))
                }
            }
        }
        walk("", depth: 1)
        entries.sort { $0.path < $1.path }
        return (true, entries, truncated, nil)
    }
}

// MARK: - 日志脱敏

enum DevLogSanitizer {
    static func path(_ raw: String) -> String {
        var value = raw
        if let cut = value.firstIndex(of: "?") {
            value = String(value[..<cut])
        }
        if let hash = value.firstIndex(of: "#") {
            value = String(value[..<hash])
        }
        value = value.unicodeScalars.map { scalar -> String in
            if scalar.value < 0x20 || scalar.value == 0x7f { return "" }
            return String(scalar)
        }.joined()
        if value.count > 200 {
            value = String(value.prefix(200)) + "…"
        }
        return value.isEmpty ? "/" : value
    }

    static func note(_ raw: String) -> String {
        let cleaned = raw.unicodeScalars.map { scalar -> String in
            if scalar.value < 0x20 || scalar.value == 0x7f { return " " }
            return String(scalar)
        }.joined()
        if cleaned.count > 120 {
            return String(cleaned.prefix(120)) + "…"
        }
        return cleaned
    }

    static func method(_ raw: String) -> String {
        guard !raw.isEmpty, raw.count <= 16, raw.unicodeScalars.allSatisfy({ ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }) else {
            return "-"
        }
        return raw
    }
}

// MARK: - 令牌 / 常量时间比较 / Cookie / 查询参数

enum DevServerCrypto {
    static func randomHex(byteCount: Int = 16) -> String {
        var rng = SystemRandomNumberGenerator()
        var out = ""
        out.reserveCapacity(byteCount * 2)
        for _ in 0..<byteCount {
            let byte = UInt8.random(in: 0...255, using: &rng)
            out += String(format: "%02x", Int(byte))
        }
        return out
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        if a.count != b.count || a.isEmpty { return false }
        var diff: UInt8 = 0
        for index in 0..<a.count {
            diff |= a[index] ^ b[index]
        }
        return diff == 0
    }

    static func cookieValue(_ header: String, name: String) -> String? {
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let key = String(pair[0]).trimmingCharacters(in: .whitespaces).lowercased()
            if key == name.lowercased() {
                return String(pair[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    static func queryValue(_ name: String, in query: String) -> String? {
        guard !query.isEmpty else { return nil }
        for part in query.split(separator: "&", omittingEmptySubsequences: true) {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let rawKey = String(pair[0])
            guard let key = rawKey.removingPercentEncoding, key == name else { continue }
            guard pair.count == 2 else { return nil }
            let rawValue = String(pair[1])
            return rawValue.removingPercentEncoding
        }
        return nil
    }

    /// 只返回查询参数名（不含值），并剔除 `token`，用于 /api/echo 与日志脱敏。
    static func queryKeys(in query: String) -> [String] {
        guard !query.isEmpty else { return [] }
        var keys: [String] = []
        for part in query.split(separator: "&", omittingEmptySubsequences: true) {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let rawKey = String(pair[0])
            let key = rawKey.removingPercentEncoding ?? rawKey
            let cleaned = DevLogSanitizer.note(key)
            guard !cleaned.isEmpty, cleaned.lowercased() != "token" else { continue }
            if !keys.contains(cleaned) { keys.append(cleaned) }
        }
        return keys.sorted()
    }

    static func strippingQueryKey(_ name: String, from query: String) -> String {
        guard !query.isEmpty else { return "" }
        let kept = query.split(separator: "&", omittingEmptySubsequences: true).compactMap { part -> String? in
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let rawKey = String(pair[0])
            let key = rawKey.removingPercentEncoding ?? rawKey
            return key == name ? nil : String(part)
        }
        return kept.joined(separator: "&")
    }
}

// MARK: - 本机网络地址

enum DevServerNetwork {
    static func isLoopback(_ host: String) -> Bool {
        let value = host.split(separator: "%").first.map(String.init) ?? host
        return value == "::1" || value == "127.0.0.1" || value.hasPrefix("127.")
    }

    static func isPrivateIPv4(_ ip: String) -> Bool {
        let pieces = ip.split(separator: ".").compactMap { Int($0) }
        guard pieces.count == 4, pieces.allSatisfy({ (0...255).contains($0) }) else { return false }
        let a = pieces[0]
        let b = pieces[1]
        if a == 127 || a == 10 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 169 && b == 254 { return true }
        return false
    }

    static func isAllowedRemote(_ host: String) -> Bool {
        let value = host.split(separator: "%").first.map(String.init) ?? host
        if isLoopback(value) { return true }
        if isPrivateIPv4(value) { return true }
        let lower = value.lowercased()
        if lower.hasPrefix("fe80:") || lower.hasPrefix("fc") || lower.hasPrefix("fd") { return true }
        return false
    }

    /// 仅枚举 Wi-Fi / 桥接等本地接口上的私有 IPv4，排除蜂窝公网地址。
    static func privateIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let p = pointer {
            defer { pointer = p.pointee.ifa_next }
            let flags = Int32(p.pointee.ifa_flags)
            guard let addr = p.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: p.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(addr.pointee.sa_len)
            guard getnameinfo(addr, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if isPrivateIPv4(ip), !result.contains(ip) {
                result.append(ip)
            }
        }
        return result.sorted()
    }
}

// MARK: - 服务器

final class DevHTTPServer {
    static let shared = DevHTTPServer()

    static let defaultPort = 8080
    static let sitesFolderName = "Sites"
    static let siteRootLabel = "work/Sites"
    static let defaultMaxConcurrency = 6
    static let defaultHeaderTimeout: TimeInterval = 8
    static let defaultSendTimeout: TimeInterval = 30
    /// 等待有限请求体到齐的最长时间（秒）。
    static let defaultBodyTimeout: TimeInterval = 5
    static let defaultChunkSize = 256 * 1024
    static let defaultMaxLogs = 200
    /// 重启时等待旧 listener 真正释放监听套接字的最长时间（秒）。
    static let listenerReleaseTimeout: TimeInterval = 2.5
    /// 启动等待 listener 就绪的最长时间（秒）。
    static let startupTimeout: TimeInterval = 4

    let workRoot: URL
    let siteRoot: URL
    let maxConcurrency: Int
    let headerTimeout: TimeInterval
    let sendTimeout: TimeInterval
    let chunkSize: Int
    let maxLogs: Int
    let bodyTimeout: TimeInterval

    /// 主线程回调；每次状态、日志或统计变化时发送快照。
    var onChange: ((DevServerSnapshot) -> Void)?

    private let queue = DispatchQueue(label: "miniskit.devserver.state")
    private let mainNotify = DispatchQueue.main

    private var listener: NWListener?
    /// 当前 listener 的生命周期标记：被取消后由状态回调标记释放，重启时等待它。
    private var currentLifecycle: ListenerLifecycle?
    /// 已请求取消、但仍可能在释放中的旧 listener。
    private var retiredLifecycle: ListenerLifecycle?
    private var listenerIssue: String?
    private var portConflict = false
    private var records: [ObjectIdentifier: ConnRecord] = [:]
    private var running = false
    private var port: UInt16 = 0
    private var lanEnabled = false
    private var lanIPs: [String] = []
    private var token = ""
    private var startedAt: Date?
    private var lastError: String?
    private var logs: [DevServerLogEntry] = []
    private var totalRequests = 0
    private var bytesSent = 0
    private var streamedFiles = 0
    private var chunkedFiles = 0
    private var echoRequests = 0
    private var stateUpdates = 0
    /// /api/state 的内存存储：只在状态队列访问，不落盘。
    private var state = DevStateStore()

    init(workRoot: URL? = nil,
         maxConcurrency: Int = 6,
         headerTimeout: TimeInterval = 8,
         sendTimeout: TimeInterval = 30,
         chunkSize: Int = 256 * 1024,
         maxLogs: Int = 200,
         bodyTimeout: TimeInterval = DevHTTPServer.defaultBodyTimeout) {
        let root = workRoot ?? DevHTTPServer.defaultWorkRoot()
        self.workRoot = root
        self.siteRoot = root.appendingPathComponent(DevHTTPServer.sitesFolderName, isDirectory: true)
        self.maxConcurrency = max(1, min(maxConcurrency, 32))
        self.headerTimeout = max(0.2, headerTimeout)
        self.sendTimeout = max(1, sendTimeout)
        self.chunkSize = max(4 * 1024, chunkSize)
        self.maxLogs = max(1, maxLogs)
        self.bodyTimeout = max(0.2, bodyTimeout)
    }

    static func defaultWorkRoot() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("work", isDirectory: true)
    }

    // MARK: 状态读取

    func snapshot() -> DevServerSnapshot {
        queue.sync { makeSnapshotOnQueue() }
    }

    private func makeSnapshotOnQueue() -> DevServerSnapshot {
        var value = DevServerSnapshot()
        value.isRunning = running
        value.port = port
        value.lanEnabled = lanEnabled
        value.localURL = running ? "http://127.0.0.1:\(port)" : nil
        value.lanURLs = (running && lanEnabled) ? lanIPs.map { "http://\($0):\(port)" } : []
        value.token = (running && lanEnabled) ? token : nil
        value.siteRootLabel = DevHTTPServer.siteRootLabel
        value.siteRootReady = DevSiteResolver.checkSiteRoot(siteRoot) == nil
        value.activeConnections = records.count
        value.maxConcurrency = maxConcurrency
        value.totalRequests = totalRequests
        value.bytesSent = bytesSent
        value.streamedFiles = streamedFiles
        value.chunkedFiles = chunkedFiles
        value.chunkBytes = chunkSize
        value.startedAt = startedAt
        value.lastError = lastError
        value.listenerIssue = listenerIssue
        value.portConflict = portConflict
        value.logs = logs
        return value
    }

    private func publishOnQueue() {
        let snap = makeSnapshotOnQueue()
        mainNotify.async { [weak self] in
            self?.onChange?(snap)
        }
    }

    func clearLogs() {
        queue.sync {
            logs.removeAll()
            publishOnQueue()
        }
    }

    // MARK: 启停

    /// 用户主动调用才开始监听。`port` 为 0 时由系统分配；默认 8080。
    /// 局域网模式必须传 `.lan(confirmed: true)`（视图每次启动前弹窗确认）。
    @discardableResult
    func start(port requestedPort: Int = 8080,
               exposure: DevServerExposure = .loopbackOnly) throws -> UInt16 {
        var wantsLAN = false
        switch exposure {
        case .loopbackOnly:
            wantsLAN = false
        case .lan(let confirmed):
            guard confirmed else {
                throw recordFailure(.lanRequiresConfirmation)
            }
            wantsLAN = true
        }
        guard requestedPort == 0 || (1024...65535).contains(requestedPort) else {
            throw recordFailure(.invalidPort)
        }
        stop()
        // 重启竞态：先等上一次的 listener 真正释放监听套接字，再绑定新端口。
        awaitRetiredListenerRelease()
        do {
            try prepareSiteRoot()
        } catch let error as DevServerError {
            throw recordFailure(error)
        } catch {
            throw recordFailure(.siteRootUnavailable("无法准备 work/Sites"))
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.includePeerToPeer = false
        let nwPort: NWEndpoint.Port = requestedPort == 0 ? .any : (NWEndpoint.Port(rawValue: UInt16(requestedPort)) ?? .any)
        let newListener: NWListener
        do {
            if wantsLAN {
                newListener = try NWListener(using: params, on: nwPort)
            } else {
                params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: nwPort)
                newListener = try NWListener(using: params)
            }
        } catch {
            throw recordFailure(.listenerFailed("无法绑定端口 \(requestedPort)"))
        }

        let gate = StartGate()
        newListener.newConnectionHandler = { [weak self] connection in
            self?.acceptOnQueue(connection)
        }
        newListener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                gate.signalReady()
            case .waiting(let error):
                // 端口被占用时系统会先进入 waiting；必须立刻给出明确提示，而不是等超时。
                if DevHTTPServer.isAddressInUse(error) {
                    gate.signalPortConflict()
                }
            case .failed(let error):
                if DevHTTPServer.isAddressInUse(error) {
                    gate.signalPortConflict()
                } else {
                    gate.signalFailure(String(describing: error))
                }
            case .cancelled:
                gate.signalCancelled()
            default:
                break
            }
        }
        newListener.start(queue: queue)
        let waitResult = gate.wait(timeout: DevHTTPServer.startupTimeout)
        if gate.portConflict {
            newListener.stateUpdateHandler = nil
            newListener.newConnectionHandler = nil
            newListener.cancel()
            throw recordFailure(.portInUse(UInt16(clamping: requestedPort)))
        }
        if case .timedOut = waitResult {
            newListener.stateUpdateHandler = nil
            newListener.newConnectionHandler = nil
            newListener.cancel()
            throw recordFailure(.timedOut)
        }
        if let failure = gate.failureText {
            newListener.stateUpdateHandler = nil
            newListener.newConnectionHandler = nil
            newListener.cancel()
            throw recordFailure(.listenerFailed(failure))
        }
        guard gate.ready, let actualPort = newListener.port?.rawValue, actualPort > 0 else {
            newListener.stateUpdateHandler = nil
            newListener.newConnectionHandler = nil
            newListener.cancel()
            throw recordFailure(.listenerFailed("未能获取监听端口"))
        }

        let newToken = wantsLAN ? DevServerCrypto.randomHex(byteCount: 16) : ""
        let newIPs = wantsLAN ? DevServerNetwork.privateIPv4Addresses() : []
        queue.sync {
            self.listener = newListener
            self.running = true
            self.port = actualPort
            self.lanEnabled = wantsLAN
            self.lanIPs = newIPs
            self.token = newToken
            self.startedAt = Date()
            self.lastError = nil
            self.listenerIssue = nil
            self.portConflict = false
            self.totalRequests = 0
            self.bytesSent = 0
            self.streamedFiles = 0
            self.chunkedFiles = 0
            self.echoRequests = 0
            self.stateUpdates = 0
            self.state = DevStateStore()
            self.logs.removeAll()
            // 运行期状态：只把 ready/waiting/failed 反映到快照，不因短暂 waiting 就丢弃用户的服务意图。
            let lifecycle = ListenerLifecycle()
            self.currentLifecycle = lifecycle
            newListener.stateUpdateHandler = { [weak self, weak lifecycle] state in
                switch state {
                case .ready:
                    self?.listenerDidRecoverOnQueue()
                case .waiting(let error):
                    self?.listenerDidWaitOnQueue(error)
                case .failed(let error):
                    lifecycle?.markReleased()
                    self?.handleUnexpectedListenerFailureOnQueue(String(describing: error))
                case .cancelled:
                    lifecycle?.markReleased()
                default:
                    break
                }
            }
            self.publishOnQueue()
        }
        return actualPort
    }

    /// 供界面停止按钮与单例调用：`DevHTTPServer.shared.stop()`。幂等，可在任意线程调用。
    func stop() {
        queue.sync {
            stopInternalOnQueue(reason: nil)
        }
    }

    private func stopInternalOnQueue(reason: String?) {
        let wasRunning = running
        if let old = listener {
            old.newConnectionHandler = nil
            if let lifecycle = currentLifecycle {
                // 安装只负责「标记已释放」的回调：start() 会等待它，避免同端口重启竞态。
                old.stateUpdateHandler = { [weak lifecycle] state in
                    switch state {
                    case .cancelled, .failed:
                        lifecycle?.markReleased()
                    default:
                        break
                    }
                }
                retiredLifecycle = lifecycle
            } else {
                old.stateUpdateHandler = nil
            }
            old.cancel()
            listener = nil
            currentLifecycle = nil
        }
        let active = Array(records.values)
        records.removeAll()
        for rec in active {
            closeResources(rec)
        }
        running = false
        port = 0
        lanEnabled = false
        lanIPs = []
        token = ""
        startedAt = nil
        listenerIssue = nil
        if let reason = reason {
            lastError = reason
        }
        if wasRunning || reason != nil {
            publishOnQueue()
        }
    }

    private func handleUnexpectedListenerFailureOnQueue(_ reason: String) {
        stopInternalOnQueue(reason: "监听中断：\(reason)")
    }

    /// 等待上一次停止的 listener 真正释放端口。
    /// 等待发生在调用线程（而不是状态队列），所以旧 listener 的取消回调仍能正常到达。
    private func awaitRetiredListenerRelease(timeout: TimeInterval = DevHTTPServer.listenerReleaseTimeout) {
        guard let lifecycle = queue.sync(execute: { retiredLifecycle }) else { return }
        lifecycle.waitForRelease(timeout: timeout)
        queue.sync {
            if retiredLifecycle === lifecycle {
                retiredLifecycle = nil
            }
        }
    }

    /// 运行期恢复 ready：清掉暂不可用的提示。
    private func listenerDidRecoverOnQueue() {
        guard running else { return }
        guard listenerIssue != nil || portConflict else { return }
        listenerIssue = nil
        portConflict = false
        publishOnQueue()
    }

    /// 运行期进入 waiting（例如 App 被系统挂起，或端口暂时被占用）：保留运行意图，只把原因写进快照。
    private func listenerDidWaitOnQueue(_ error: NWError) {
        guard running else { return }
        let conflict = DevHTTPServer.isAddressInUse(error)
        let issue: String
        if conflict {
            issue = "监听暂不可用：端口 \(port) 被占用或尚未释放"
        } else {
            issue = "监听暂不可用：\(error.localizedDescription)（系统可能已挂起本服务）"
        }
        guard listenerIssue != issue || portConflict != conflict else { return }
        listenerIssue = issue
        portConflict = conflict
        publishOnQueue()
    }

    /// 是否为「地址已在使用」类错误（端口冲突）。
    static func isAddressInUse(_ error: NWError) -> Bool {
        if case let .posix(code) = error {
            return code == .EADDRINUSE
        }
        return false
    }

    /// work/Sites 里的文件对应的持久回环地址。
    /// · 服务已在运行时复用当前端口（保持运行，直到用户在面板手动停止）；
    /// · 未运行时在默认端口（8080）启动持久回环服务；
    /// · 端口被占用时抛出 `.portInUse`，由调用方明确提示，不伪装成连接成功。
    func siteURL(relativePath: String) throws -> URL {
        let existing: (port: UInt16, lan: Bool, token: String)? = queue.sync {
            running ? (port, lanEnabled, token) : nil
        }
        let actualPort: UInt16
        var lan = false
        var sessionToken = ""
        if let existing, existing.port > 0 {
            actualPort = existing.port
            lan = existing.lan
            sessionToken = existing.token
        } else {
            actualPort = try start(port: DevHTTPServer.defaultPort, exposure: .loopbackOnly)
        }
        let raw = relativePath.isEmpty ? "/" : relativePath
        let path = raw.hasPrefix("/") ? raw : "/" + raw
        var text = "http://127.0.0.1:\(actualPort)\(path)"
        if lan && !sessionToken.isEmpty {
            // 局域网模式下回环请求也要令牌：交给服务端 303 换取 HttpOnly 会话 Cookie。
            text += (path.contains("?") ? "&" : "?") + "token=" + sessionToken
        }
        if let url = URL(string: text) { return url }
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "/"
        var fallback = "http://127.0.0.1:\(actualPort)\(encoded)"
        if lan && !sessionToken.isEmpty {
            fallback += "?token=" + sessionToken
        }
        guard let url = URL(string: fallback) else {
            throw recordFailure(.listenerFailed("无法生成站点地址"))
        }
        return url
    }

    private func recordFailure(_ error: DevServerError) -> DevServerError {
        let text = error.errorDescription ?? "启动失败"
        queue.sync {
            lastError = text
            if case .portInUse = error {
                portConflict = true
            } else {
                portConflict = false
            }
            publishOnQueue()
        }
        return error
    }

    private func prepareSiteRoot() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: siteRoot.path) {
            if DevSiteResolver.isSymlink(siteRoot.path) {
                throw DevServerError.siteRootUnavailable("work/Sites 不能是符号链接")
            }
            var isDirectory: ObjCBool = false
            _ = fm.fileExists(atPath: siteRoot.path, isDirectory: &isDirectory)
            guard isDirectory.boolValue else {
                throw DevServerError.siteRootUnavailable("work/Sites 不是文件夹")
            }
            return
        }
        if fm.fileExists(atPath: workRoot.path) {
            if DevSiteResolver.isSymlink(workRoot.path) {
                throw DevServerError.siteRootUnavailable("work 不能是符号链接")
            }
            var isDirectory: ObjCBool = false
            _ = fm.fileExists(atPath: workRoot.path, isDirectory: &isDirectory)
            guard isDirectory.boolValue else {
                throw DevServerError.siteRootUnavailable("work 不是文件夹")
            }
        }
        do {
            try fm.createDirectory(at: siteRoot, withIntermediateDirectories: true)
        } catch {
            throw DevServerError.siteRootUnavailable("无法创建 work/Sites")
        }
        if DevSiteResolver.isSymlink(siteRoot.path) {
            throw DevServerError.siteRootUnavailable("work/Sites 不能是符号链接")
        }
    }

    // MARK: 连接接收与限制

    private func acceptOnQueue(_ connection: NWConnection) {
        guard running else {
            connection.cancel()
            return
        }
        let remote = Self.remoteHost(of: connection.endpoint)
        if lanEnabled {
            guard DevServerNetwork.isAllowedRemote(remote) else {
                connection.cancel()
                appendLog(method: "-", path: "/", status: 0, bytes: 0, ms: 0, note: "拒绝非私有来源地址")
                publishOnQueue()
                return
            }
        } else {
            guard DevServerNetwork.isLoopback(remote) else {
                connection.cancel()
                appendLog(method: "-", path: "/", status: 0, bytes: 0, ms: 0, note: "拒绝非回环来源地址")
                publishOnQueue()
                return
            }
        }
        guard records.count < maxConcurrency else {
            rejectBusy(connection)
            return
        }
        let rec = ConnRecord(conn: connection)
        records[ObjectIdentifier(connection)] = rec
        connection.stateUpdateHandler = { [weak self, weak rec] state in
            guard let self = self, let rec = rec else { return }
            switch state {
            case .failed, .cancelled:
                self.closeRecordOnQueue(rec)
            default:
                break
            }
        }
        connection.start(queue: queue)
        let timer = DispatchWorkItem { [weak self, weak rec] in
            guard let self = self, let rec = rec else { return }
            self.headerDidTimeOutOnQueue(rec)
        }
        rec.headerTimer = timer
        queue.asyncAfter(deadline: .now() + headerTimeout, execute: timer)
        receiveOnQueue(rec)
        publishOnQueue()
    }

    private static func remoteHost(of endpoint: NWEndpoint) -> String {
        if case let .hostPort(host, _) = endpoint {
            return "\(host)"
        }
        return ""
    }

    private func rejectBusy(_ connection: NWConnection) {
        let body = Data("503 Service Unavailable：并发连接已达上限\n".utf8)
        let head = buildHead(status: 503, contentType: "text/plain; charset=utf-8", length: Int64(body.count), extra: ["Cache-Control": "no-store"])
        var out = Data(head.utf8)
        out.append(body)
        appendLog(method: "-", path: "/", status: 503, bytes: out.count, ms: 0, note: "并发上限 \(maxConcurrency)")
        publishOnQueue()
        connection.start(queue: queue)
        connection.send(content: out, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func headerDidTimeOutOnQueue(_ rec: ConnRecord) {
        guard !rec.closed, !rec.headerDone else { return }
        rec.logged = true
        appendLog(method: "-", path: "/", status: 0, bytes: 0, ms: Int(Date().timeIntervalSince(rec.startedAt) * 1000), note: "请求头超时")
        closeRecordOnQueue(rec)
    }

    // MARK: 读取请求头与（有限）请求体

    private func receiveOnQueue(_ rec: ConnRecord) {
        rec.conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self, weak rec] data, _, isComplete, error in
            guard let self = self, let rec = rec, !rec.closed else { return }
            if error != nil {
                self.closeRecordOnQueue(rec)
                return
            }
            if let data = data {
                rec.buffer.append(data)
            }
            if let marker = rec.buffer.range(of: Data("\r\n\r\n".utf8)) {
                // 只有请求头部分计入 16KB 上限；同包到达的请求体字节交给下面的有限解析。
                guard marker.lowerBound <= DevRequestParser.maxHeaderBytes else {
                    self.respondErrorOnQueue(rec, status: 431, message: "请求头过大", extra: [:], note: "请求头过大")
                    return
                }
                let head = rec.buffer.subdata(in: 0..<marker.lowerBound)
                let leftover = rec.buffer.subdata(in: marker.upperBound..<rec.buffer.count)
                rec.buffer = Data()
                self.handleHeadOnQueue(rec, headData: head, leftover: leftover)
                return
            }
            if rec.buffer.count > DevRequestParser.maxHeaderBytes {
                self.respondErrorOnQueue(rec, status: 431, message: "请求头过大", extra: [:], note: "请求头过大")
                return
            }
            if isComplete {
                self.closeRecordOnQueue(rec)
                return
            }
            self.receiveOnQueue(rec)
        }
    }

    private func handleHeadOnQueue(_ rec: ConnRecord, headData: Data, leftover: Data) {
        rec.headerDone = true
        rec.headerTimer?.cancel()
        rec.headerTimer = nil

        let request: DevHTTPRequest
        do {
            request = try DevRequestParser.parse(headData)
        } catch let reject as DevHTTPReject {
            rec.method = DevLogSanitizer.method(reject.method)
            rec.path = DevLogSanitizer.path(reject.path)
            respondErrorOnQueue(rec, status: reject.status, message: reject.message, extra: [:], note: reject.note)
            return
        } catch {
            respondErrorOnQueue(rec, status: 400, message: "请求格式错误", extra: [:], note: "请求格式错误")
            return
        }
        rec.method = request.method
        rec.path = request.target.normalizedPath
        totalRequests += 1

        guard let host = request.headers["host"], DevHostPolicy.isAllowed(hostHeader: host, lanIPs: lanIPs, lanEnabled: lanEnabled) else {
            respondErrorOnQueue(rec, status: 403, message: "拒绝的 Host", extra: [:], note: "Host 不在允许列表")
            return
        }
        // CORS：只对白名单内的回环源回显；其它源一律不发送任何 CORS 头（局域网模式恒为 nil）。
        if let origin = request.headers["origin"] {
            rec.corsOrigin = DevCORSPolicy.allowedOrigin(origin, lanEnabled: lanEnabled)
        }
        if lanEnabled {
            switch authorizeOnQueue(request) {
            case .denied:
                respondErrorOnQueue(rec, status: 401, message: "需要局域网访问令牌", extra: ["WWW-Authenticate": "Bearer realm=\"MinisKit DevServer\""], note: "未授权")
                return
            case .queryToken:
                if request.target.isAPI || request.method == "OPTIONS" {
                    rec.setCookie = sessionCookieOnQueue()
                } else {
                    let cleaned = DevServerCrypto.strippingQueryKey("token", from: request.target.query)
                    let location = request.target.normalizedPath + (cleaned.isEmpty ? "" : "?" + cleaned)
                    respondRedirectOnQueue(rec, status: 303, location: location, setCookie: sessionCookieOnQueue(), note: "令牌换取会话 Cookie")
                    return
                }
            case .ok:
                break
            }
        }
        if request.method == "OPTIONS" {
            respondPreflightOnQueue(rec, request: request)
            return
        }
        guard DevMethodPolicy.methodAllowed(request.method, for: request.target) else {
            if request.target.isAPI && !DevMethodPolicy.isKnownAPI(request.target) {
                let payload: [String: Any] = ["ok": false, "error": "not_found", "endpoints": DevMethodPolicy.knownEndpoints]
                respondDataOnQueue(rec, status: 404, body: jsonData(payload), contentType: "application/json; charset=utf-8", extra: [:], note: "未知接口")
                return
            }
            if request.target.isAPI {
                let allow = DevMethodPolicy.allowedMethods(for: request.target).joined(separator: ", ")
                respondErrorOnQueue(rec, status: 405, message: "该接口不支持 \(request.method)", extra: ["Allow": allow], note: "方法不允许")
            } else {
                respondErrorOnQueue(rec, status: 405, message: "静态站点只支持 GET / HEAD / OPTIONS", extra: ["Allow": "GET, HEAD, OPTIONS"], note: "方法不允许")
            }
            return
        }
        guard DevMethodPolicy.acceptsBody(request.method) else {
            guard request.contentLength == 0 else {
                respondErrorOnQueue(rec, status: 400, message: "不接受请求体", extra: [:], note: "方法不接受请求体")
                return
            }
            dispatchOnQueue(rec, request: request, body: nil)
            return
        }
        guard request.contentLength > 0 else {
            respondErrorOnQueue(rec, status: 400, message: "请求体为空，需要 JSON 对象", extra: [:], note: "缺少请求体")
            return
        }
        startBodyOnQueue(rec, request: request, leftover: leftover)
    }

    // MARK: 读取有限请求体

    private func startBodyOnQueue(_ rec: ConnRecord, request: DevHTTPRequest, leftover: Data) {
        let expected = request.contentLength
        guard leftover.count <= expected else {
            respondErrorOnQueue(rec, status: 400, message: "请求体超出 Content-Length", extra: [:], note: "请求体长度不符")
            return
        }
        rec.pendingRequest = request
        rec.bodyExpected = expected
        rec.bodyBuffer = leftover
        if rec.bodyBuffer.count >= expected {
            handleBodyOnQueue(rec)
            return
        }
        let timer = DispatchWorkItem { [weak self, weak rec] in
            guard let self = self, let rec = rec, !rec.closed, !rec.bodyDone else { return }
            rec.logged = true
            self.appendLog(method: rec.method, path: rec.path, status: 0, bytes: rec.responseBytesSent, ms: Int(Date().timeIntervalSince(rec.startedAt) * 1000), note: "请求体超时")
            self.closeRecordOnQueue(rec)
        }
        rec.bodyTimer = timer
        queue.asyncAfter(deadline: .now() + bodyTimeout, execute: timer)
        receiveBodyOnQueue(rec)
    }

    private func receiveBodyOnQueue(_ rec: ConnRecord) {
        rec.conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self, weak rec] data, _, isComplete, error in
            guard let self = self, let rec = rec, !rec.closed, !rec.bodyDone else { return }
            if error != nil {
                self.closeRecordOnQueue(rec)
                return
            }
            if let data = data {
                if rec.bodyBuffer.count + data.count > rec.bodyExpected {
                    // 超出行声明长度的字节一律拒绝，不读入内存。
                    rec.bodyTimer?.cancel()
                    rec.bodyTimer = nil
                    self.respondErrorOnQueue(rec, status: 400, message: "请求体超出 Content-Length", extra: [:], note: "请求体长度不符")
                    return
                }
                rec.bodyBuffer.append(data)
            }
            if rec.bodyBuffer.count >= rec.bodyExpected {
                self.handleBodyOnQueue(rec)
                return
            }
            if isComplete {
                rec.bodyTimer?.cancel()
                rec.bodyTimer = nil
                self.respondErrorOnQueue(rec, status: 400, message: "请求体不完整", extra: [:], note: "请求体不完整")
                return
            }
            self.receiveBodyOnQueue(rec)
        }
    }

    private func handleBodyOnQueue(_ rec: ConnRecord) {
        guard !rec.bodyDone else { return }
        rec.bodyDone = true
        rec.bodyTimer?.cancel()
        rec.bodyTimer = nil
        guard let request = rec.pendingRequest else {
            closeRecordOnQueue(rec)
            return
        }
        let body = rec.bodyBuffer
        rec.bodyBuffer = Data()
        let object: [String: Any]
        do {
            object = try DevBodyPolicy.parseJSONObject(body: body, contentType: request.contentType)
        } catch let failure as DevBodyError {
            respondErrorOnQueue(rec, status: failure.status, message: failure.message, extra: [:], note: failure.note)
            return
        } catch {
            respondErrorOnQueue(rec, status: 400, message: "JSON 解析失败", extra: [:], note: "JSON 解析失败")
            return
        }
        let parsed = DevParsedBody(
            object: object,
            byteCount: body.count,
            contentType: DevBodyPolicy.baseContentType(request.contentType)
        )
        dispatchOnQueue(rec, request: request, body: parsed)
    }

    private func dispatchOnQueue(_ rec: ConnRecord, request: DevHTTPRequest, body: DevParsedBody?) {
        if request.target.isAPI {
            routeAPIOnQueue(rec, request: request, body: body)
        } else {
            routeSiteOnQueue(rec, request: request)
        }
    }

    // MARK: CORS 预检

    private func respondPreflightOnQueue(_ rec: ConnRecord, request: DevHTTPRequest) {
        let allowed = DevMethodPolicy.allowedMethods(for: request.target)
        let allow = allowed.joined(separator: ", ")
        if let origin = request.headers["origin"] {
            guard let checked = DevCORSPolicy.allowedOrigin(origin, lanEnabled: lanEnabled) else {
                rec.corsOrigin = nil
                respondErrorOnQueue(rec, status: 403, message: "CORS 源不在本机允许列表", extra: ["Allow": allow], note: "CORS 源被拒")
                return
            }
            rec.corsOrigin = checked
        }
        var extra: [String: String] = ["Allow": allow]
        if rec.corsOrigin != nil {
            extra["Access-Control-Allow-Methods"] = allow
            extra["Access-Control-Allow-Headers"] = DevCORSPolicy.allowHeaders
            extra["Access-Control-Max-Age"] = "\(DevCORSPolicy.maxAgeSeconds)"
        }
        let head = buildHead(status: 204, contentType: nil, length: 0, extra: extra, corsOrigin: rec.corsOrigin)
        sendOnceOnQueue(rec, data: Data(head.utf8), status: 204, note: "预检")
    }

    // MARK: 鉴权

    private enum AuthResult {
        case ok
        case denied
        case queryToken
    }

    private func authorizeOnQueue(_ request: DevHTTPRequest) -> AuthResult {
        guard lanEnabled, !token.isEmpty else { return .ok }
        if let header = request.headers["x-devserver-token"],
           DevServerCrypto.constantTimeEquals(header.trimmingCharacters(in: .whitespaces), token) {
            return .ok
        }
        if let auth = request.headers["authorization"] {
            let lower = auth.lowercased()
            if lower.hasPrefix("bearer ") {
                let supplied = String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                if DevServerCrypto.constantTimeEquals(supplied, token) { return .ok }
            }
        }
        if let cookieHeader = request.headers["cookie"],
           let supplied = DevServerCrypto.cookieValue(cookieHeader, name: "devsrv_session"),
           DevServerCrypto.constantTimeEquals(supplied, token) {
            return .ok
        }
        if let queryToken = DevServerCrypto.queryValue("token", in: request.target.query),
           DevServerCrypto.constantTimeEquals(queryToken, token) {
            return .queryToken
        }
        return .denied
    }

    private func sessionCookieOnQueue() -> String {
        "devsrv_session=\(token); Path=/; HttpOnly; SameSite=Strict; Max-Age=28800"
    }

    // MARK: 路由：静态站点

    static func isHomeFallback(_ target: DevRequestTarget) -> Bool {
        !target.trailingSlash && (target.segments.isEmpty || target.segments == ["index.html"] || target.segments == ["lumo-home"])
    }
    private static let lumoHome: Data? = {
        guard let url = Bundle.main.url(forResource:"LumoHome", withExtension:"html"),
              let data = try? Data(contentsOf:url,options:.mappedIfSafe), !data.isEmpty,
              data.count <= 512 * 1024 else { return nil }
        return data
    }()
    private func routeSiteOnQueue(_ rec: ConnRecord, request: DevHTTPRequest) {
        switch DevSiteResolver.resolve(target: request.target, siteRoot: siteRoot) {
        case .file(let url):
            streamFileOnQueue(rec, url: url, headOnly: request.method == "HEAD")
        case .redirect(let location):
            respondRedirectOnQueue(rec, status: 301, location: location, setCookie: nil, note: "目录补全斜杠")
        case .notFound(let reason):
            // Only fill in an absent landing page. The normal route has already
            // checked Host, exposure, method, origin and the LAN token. Never
            // substitute a page for a forbidden target or a user file.
            if Self.isHomeFallback(request.target),
               DevSiteResolver.lstatKind(siteRoot.appendingPathComponent(request.target.segments.first ?? "index.html").path) == nil,
               let html = Self.lumoHome {
                let policy = "default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
                respondDataOnQueue(rec, status:200, body:html, contentType:"text/html; charset=utf-8", extra:["Content-Security-Policy":policy], note:"Lumo 内置首页")
                return
            }
            respondErrorOnQueue(rec, status: 404, message: reason, extra: [:], note: "未找到")
        case .forbidden(let reason):
            respondErrorOnQueue(rec, status: 403, message: reason, extra: [:], note: "已拒绝")
        case .unavailable(let reason):
            respondErrorOnQueue(rec, status: 503, message: reason, extra: [:], note: "站点目录不可用")
        }
    }

    // MARK: 路由：/api

    private func routeAPIOnQueue(_ rec: ConnRecord, request: DevHTTPRequest, body: DevParsedBody?) {
        let segments = request.target.segments
        if segments == ["api", "health"] {
            let now = Date()
            let uptime = startedAt.map { max(0, Int(now.timeIntervalSince($0))) } ?? 0
            let payload: [String: Any] = [
                "ok": true,
                "server": "MinisKit DevServer",
                "version": 2,
                "interactive": true,
                "time": Int(now.timeIntervalSince1970),
                "uptimeSeconds": uptime,
                "port": Int(port),
                "bind": lanEnabled ? "lan" : "loopback",
                "lanEnabled": lanEnabled,
                "loopbackURL": "http://127.0.0.1:\(port)",
                "siteRoot": DevHTTPServer.siteRootLabel,
                "siteReady": DevSiteResolver.checkSiteRoot(siteRoot) == nil,
                "activeConnections": records.count,
                "maxConcurrency": maxConcurrency,
                "totalRequests": totalRequests,
                "bytesSent": bytesSent,
                "streamedFiles": streamedFiles,
                "chunkedFiles": chunkedFiles,
                "chunkBytes": chunkSize,
                "bodyLimitBytes": DevBodyPolicy.maxBodyBytes,
                "stateRevision": state.revision,
                "stateUpdates": stateUpdates,
                "echoRequests": echoRequests,
                "corsOriginPolicy": "loopback-only"
            ]
            respondDataOnQueue(rec, status: 200, body: jsonData(payload), contentType: "application/json; charset=utf-8", extra: [:], note: "健康检查")
            return
        }
        if segments == ["api", "files"] {
            let listing = DevSiteListing.list(siteRoot: siteRoot, maxEntries: 500)
            if !listing.available {
                let payload: [String: Any] = [
                    "ok": false,
                    "root": DevHTTPServer.siteRootLabel,
                    "available": false,
                    "error": "site_root_unavailable",
                    "count": 0,
                    "truncated": false,
                    "entries": [] as [Any]
                ]
                respondDataOnQueue(rec, status: 503, body: jsonData(payload), contentType: "application/json; charset=utf-8", extra: [:], note: "站点目录不可用")
                return
            }
            let entries: [[String: Any]] = listing.entries.map { entry in
                [
                    "path": entry.path,
                    "type": entry.type,
                    "size": entry.size,
                    "modified": entry.modified
                ]
            }
            let payload: [String: Any] = [
                "ok": true,
                "root": DevHTTPServer.siteRootLabel,
                "available": true,
                "generatedAt": Int(Date().timeIntervalSince1970),
                "count": entries.count,
                "truncated": listing.truncated,
                "entries": entries
            ]
            respondDataOnQueue(rec, status: 200, body: jsonData(payload), contentType: "application/json; charset=utf-8", extra: [:], note: "目录状态")
            return
        }
        if segments == ["api", "state"] {
            routeStateOnQueue(rec, request: request, body: body)
            return
        }
        if segments == ["api", "echo"] {
            routeEchoOnQueue(rec, request: request, body: body)
            return
        }
        let payload: [String: Any] = ["ok": false, "error": "not_found", "endpoints": DevMethodPolicy.knownEndpoints]
        respondDataOnQueue(rec, status: 404, body: jsonData(payload), contentType: "application/json; charset=utf-8", extra: [:], note: "未知接口")
    }

    // MARK: 路由：/api/state（仅内存的动态状态）

    private func routeStateOnQueue(_ rec: ConnRecord, request: DevHTTPRequest, body: DevParsedBody?) {
        switch request.method {
        case "GET", "HEAD":
            respondDataOnQueue(rec, status: 200, body: jsonData(statePayload()), contentType: "application/json; charset=utf-8", extra: [:], note: "内存状态")
        case "POST", "PUT", "PATCH":
            guard let body = body else {
                respondErrorOnQueue(rec, status: 400, message: "请求体为空，需要 JSON 对象", extra: [:], note: "缺少请求体")
                return
            }
            let replaceAll = request.method == "PUT"
            let onlyExisting = request.method == "PATCH"
            let result: DevStateStore.ApplyResult
            do {
                result = try state.merge(body.object, replaceAll: replaceAll, onlyExisting: onlyExisting)
            } catch let failure as DevBodyError {
                respondErrorOnQueue(rec, status: failure.status, message: failure.message, extra: [:], note: failure.note)
                return
            } catch {
                respondErrorOnQueue(rec, status: 400, message: "状态更新失败", extra: [:], note: "状态更新失败")
                return
            }
            stateUpdates += 1
            var payload = statePayload()
            payload["applied"] = result.applied
            payload["ignored"] = result.ignored
            payload["removed"] = result.removed
            payload["bodyBytes"] = body.byteCount
            let note: String
            switch request.method {
            case "POST": note = "状态合并"
            case "PUT": note = "状态替换"
            default: note = "状态更新"
            }
            respondDataOnQueue(rec, status: 200, body: jsonData(payload), contentType: "application/json; charset=utf-8", extra: [:], note: note)
        case "DELETE":
            let removed = state.clear()
            stateUpdates += 1
            var payload = statePayload()
            payload["removed"] = removed
            respondDataOnQueue(rec, status: 200, body: jsonData(payload), contentType: "application/json; charset=utf-8", extra: [:], note: "状态清空")
        default:
            let allow = DevMethodPolicy.allowedMethods(for: request.target).joined(separator: ", ")
            respondErrorOnQueue(rec, status: 405, message: "该接口不支持 \(request.method)", extra: ["Allow": allow], note: "方法不允许")
        }
    }

    private func statePayload() -> [String: Any] {
        let now = Date()
        let uptime = startedAt.map { max(0, Int(now.timeIntervalSince($0))) } ?? 0
        var payload: [String: Any] = [
            "ok": true,
            "endpoint": "/api/state",
            "revision": state.revision,
            "count": state.count,
            "values": state.jsonValues,
            "storage": "memory",
            "maxKeys": DevStateStore.maxKeys,
            "maxValueLength": DevBodyPolicy.maxStateValueLength,
            "methods": DevMethodPolicy.apiInteractive,
            "time": Int(now.timeIntervalSince1970),
            "uptimeSeconds": uptime,
            "port": Int(port),
            "bind": lanEnabled ? "lan" : "loopback",
            "stateUpdates": stateUpdates,
            "totalRequests": totalRequests
        ]
        if let updatedAt = state.updatedAt {
            payload["updatedAt"] = Int(updatedAt.timeIntervalSince1970)
        } else {
            payload["updatedAt"] = NSNull()
        }
        return payload
    }

    // MARK: 路由：/api/echo（回显方法/请求头名/JSON 请求体）

    private func routeEchoOnQueue(_ rec: ConnRecord, request: DevHTTPRequest, body: DevParsedBody?) {
        echoRequests += 1
        let queryKeys = DevServerCrypto.queryKeys(in: request.target.query)
        let headerNames = request.headers.keys.sorted()
        var payload: [String: Any] = [
            "ok": true,
            "endpoint": "/api/echo",
            "server": "MinisKit DevServer",
            "method": request.method,
            "path": request.target.normalizedPath,
            "queryKeys": queryKeys,
            "headerNames": headerNames,
            "headerCount": headerNames.count,
            "bodyLimitBytes": DevBodyPolicy.maxBodyBytes,
            "methods": DevMethodPolicy.apiInteractive,
            "time": Int(Date().timeIntervalSince1970),
            "stateRevision": state.revision
        ]
        if let body = body {
            payload["json"] = true
            payload["contentType"] = body.contentType
            payload["bodyBytes"] = body.byteCount
            payload["body"] = body.object
        } else {
            payload["json"] = false
            payload["bodyBytes"] = 0
            payload["body"] = NSNull()
        }
        let note: String
        switch request.method {
        case "POST": note = "回显 POST"
        case "PUT": note = "回显 PUT"
        case "PATCH": note = "回显 PATCH"
        case "DELETE": note = "回显 DELETE"
        default: note = "回显接口说明"
        }
        respondDataOnQueue(rec, status: 200, body: jsonData(payload), contentType: "application/json; charset=utf-8", extra: [:], note: note)
    }

    private func jsonData(_ object: Any) -> Data {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
            return data
        }
        return Data("{\"ok\":false}".utf8)
    }

    // MARK: 响应构造

    private func reasonPhrase(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 301: return "Moved Permanently"
        case 303: return "See Other"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 503: return "Service Unavailable"
        default: return "Status"
        }
    }

    private func buildHead(status: Int, contentType: String?, length: Int64, extra: [String: String], corsOrigin: String? = nil) -> String {
        var headers: [String: String] = [
            "Content-Length": "\(length)",
            "Connection": "close",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
            "Referrer-Policy": "no-referrer",
            "Cross-Origin-Resource-Policy": "same-origin"
        ]
        // CORS 只回显白名单内的回环源（绝不通配、不带 Allow-Credentials）。
        if let origin = corsOrigin {
            headers["Access-Control-Allow-Origin"] = origin
            headers["Vary"] = "Origin"
            headers["Cross-Origin-Resource-Policy"] = "cross-origin"
        }
        if let contentType = contentType {
            headers["Content-Type"] = contentType
        }
        for (key, value) in extra {
            headers[key] = value
        }
        var text = "HTTP/1.1 \(status) \(reasonPhrase(status))\r\n"
        for key in headers.keys.sorted() {
            if let value = headers[key] {
                text += "\(key): \(value)\r\n"
            }
        }
        text += "\r\n"
        return text
    }

    private func respondDataOnQueue(_ rec: ConnRecord, status: Int, body: Data, contentType: String, extra: [String: String], note: String) {
        var merged = extra
        if let cookie = rec.setCookie {
            merged["Set-Cookie"] = cookie
        }
        let head = buildHead(status: status, contentType: contentType, length: Int64(body.count), extra: merged, corsOrigin: rec.corsOrigin)
        var out = Data(head.utf8)
        if rec.method != "HEAD" {
            out.append(body)
        }
        sendOnceOnQueue(rec, data: out, status: status, note: note)
    }

    private func respondErrorOnQueue(_ rec: ConnRecord, status: Int, message: String, extra: [String: String], note: String) {
        let body = Data("\(status) \(reasonPhrase(status))\n\(message)\n".utf8)
        respondDataOnQueue(rec, status: status, body: body, contentType: "text/plain; charset=utf-8", extra: extra, note: note)
    }

    private func respondRedirectOnQueue(_ rec: ConnRecord, status: Int, location: String, setCookie: String?, note: String) {
        var extra: [String: String] = ["Location": location]
        if let cookie = setCookie {
            extra["Set-Cookie"] = cookie
        }
        let head = buildHead(status: status, contentType: nil, length: 0, extra: extra, corsOrigin: rec.corsOrigin)
        sendOnceOnQueue(rec, data: Data(head.utf8), status: status, note: note)
    }

    // MARK: 发送（小响应 / 大文件分块）

    private func armSendTimerOnQueue(_ rec: ConnRecord, head: String) -> DispatchWorkItem {
        let timer = DispatchWorkItem { [weak self, weak rec] in
            guard let self = self, let rec = rec, !rec.closed else { return }
            rec.logged = true
            self.appendLog(method: rec.method, path: rec.path, status: 0, bytes: rec.responseBytesSent, ms: Int(Date().timeIntervalSince(rec.startedAt) * 1000), note: "\(head)超时")
            self.closeRecordOnQueue(rec)
        }
        rec.sendTimer?.cancel()
        rec.sendTimer = timer
        queue.asyncAfter(deadline: .now() + sendTimeout, execute: timer)
        return timer
    }

    private func sendOnceOnQueue(_ rec: ConnRecord, data: Data, status: Int, note: String) {
        _ = armSendTimerOnQueue(rec, head: "发送")
        rec.conn.send(content: data, completion: .contentProcessed { [weak self, weak rec] _ in
            guard let self = self, let rec = rec, !rec.closed else { return }
            rec.sendTimer?.cancel()
            rec.sendTimer = nil
            rec.responseBytesSent += data.count
            self.bytesSent += data.count
            rec.logged = true
            self.appendLog(method: rec.method, path: rec.path, status: status, bytes: rec.responseBytesSent, ms: Int(Date().timeIntervalSince(rec.startedAt) * 1000), note: note)
            self.closeRecordOnQueue(rec)
        })
    }

    private func streamFileOnQueue(_ rec: ConnRecord, url: URL, headOnly: Bool) {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            respondErrorOnQueue(rec, status: 404, message: "文件不存在", extra: [:], note: "打开失败")
            return
        }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            respondErrorOnQueue(rec, status: 403, message: "只提供普通文件", extra: [:], note: "非普通文件")
            return
        }
        let size = Int64(st.st_size)
        let head = buildHead(status: 200, contentType: DevMIME.type(for: url), length: size, extra: ["Cache-Control": "no-cache", "Accept-Ranges": "none"], corsOrigin: rec.corsOrigin)
        if headOnly {
            Darwin.close(fd)
            let out = Data(head.utf8)
            sendOnceOnQueue(rec, data: out, status: 200, note: "HEAD 文件")
            return
        }
        rec.fd = fd
        rec.fileSize = size
        rec.remaining = size
        // 先发响应头，再逐块发送文件内容；每块完成后才读取下一块（背压）。
        _ = armSendTimerOnQueue(rec, head: "发送")
        rec.conn.send(content: Data(head.utf8), completion: .contentProcessed { [weak self, weak rec] _ in
            guard let self = self, let rec = rec, !rec.closed else { return }
            rec.sendTimer?.cancel()
            rec.sendTimer = nil
            rec.responseBytesSent += head.utf8.count
            self.bytesSent += head.utf8.count
            if size == 0 {
                self.finishFileOnQueue(rec)
            } else {
                self.sendNextFileChunkOnQueue(rec)
            }
        })
    }

    private func sendNextFileChunkOnQueue(_ rec: ConnRecord) {
        guard !rec.closed else { return }
        guard rec.fd >= 0 else {
            finishFileOnQueue(rec)
            return
        }
        if rec.remaining <= 0 {
            finishFileOnQueue(rec)
            return
        }
        let want = Int(min(Int64(chunkSize), rec.remaining))
        var buffer = [UInt8](repeating: 0, count: want)
        let count = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.read(rec.fd, base, want)
        }
        if count < 0 {
            if errno == EINTR {
                sendNextFileChunkOnQueue(rec)
                return
            }
            rec.logged = true
            appendLog(method: rec.method, path: rec.path, status: 0, bytes: rec.responseBytesSent, ms: Int(Date().timeIntervalSince(rec.startedAt) * 1000), note: "读取文件失败")
            closeRecordOnQueue(rec)
            return
        }
        if count == 0 {
            rec.logged = true
            appendLog(method: rec.method, path: rec.path, status: 0, bytes: rec.responseBytesSent, ms: Int(Date().timeIntervalSince(rec.startedAt) * 1000), note: "文件在发送中变短")
            closeRecordOnQueue(rec)
            return
        }
        rec.remaining -= Int64(count)
        let chunk = Data(buffer.prefix(count))
        _ = armSendTimerOnQueue(rec, head: "发送")
        rec.conn.send(content: chunk, completion: .contentProcessed { [weak self, weak rec] _ in
            guard let self = self, let rec = rec, !rec.closed else { return }
            rec.sendTimer?.cancel()
            rec.sendTimer = nil
            rec.responseBytesSent += chunk.count
            self.bytesSent += chunk.count
            if rec.remaining <= 0 {
                self.finishFileOnQueue(rec)
            } else {
                self.sendNextFileChunkOnQueue(rec)
            }
        })
    }

    private func finishFileOnQueue(_ rec: ConnRecord) {
        guard !rec.closed, !rec.logged else { return }
        rec.logged = true
        streamedFiles += 1
        let big = rec.fileSize > Int64(chunkSize)
        if big { chunkedFiles += 1 }
        appendLog(method: rec.method, path: rec.path, status: 200, bytes: rec.responseBytesSent, ms: Int(Date().timeIntervalSince(rec.startedAt) * 1000), note: big ? "大文件分块流式传输" : "文件")
        closeRecordOnQueue(rec)
    }

    // MARK: 清理

    private func closeResources(_ rec: ConnRecord) {
        rec.closed = true
        rec.headerTimer?.cancel()
        rec.headerTimer = nil
        rec.sendTimer?.cancel()
        rec.sendTimer = nil
        rec.bodyTimer?.cancel()
        rec.bodyTimer = nil
        if rec.fd >= 0 {
            Darwin.close(rec.fd)
            rec.fd = -1
        }
        rec.conn.stateUpdateHandler = nil
        rec.conn.cancel()
    }

    private func closeRecordOnQueue(_ rec: ConnRecord) {
        guard !rec.closed else { return }
        closeResources(rec)
        records.removeValue(forKey: ObjectIdentifier(rec.conn))
        publishOnQueue()
    }

    // MARK: 日志

    private func appendLog(method: String, path: String, status: Int, bytes: Int, ms: Int, note: String) {
        let entry = DevServerLogEntry(
            id: UUID(),
            time: Date(),
            method: DevLogSanitizer.method(method),
            path: DevLogSanitizer.path(path),
            status: status,
            bytes: max(0, bytes),
            ms: max(0, ms),
            note: DevLogSanitizer.note(note)
        )
        logs.append(entry)
        if logs.count > maxLogs {
            logs.removeFirst(logs.count - maxLogs)
        }
    }

    // MARK: 内部类型

    private final class ConnRecord {
        let conn: NWConnection
        let startedAt = Date()
        var buffer = Data()
        var headerTimer: DispatchWorkItem?
        var sendTimer: DispatchWorkItem?
        var bodyTimer: DispatchWorkItem?
        var headerDone = false
        var bodyDone = false
        var pendingRequest: DevHTTPRequest?
        var bodyExpected = 0
        var bodyBuffer = Data()
        var corsOrigin: String?
        var method = "-"
        var path = "/"
        var logged = false
        var closed = false
        var setCookie: String?
        var responseBytesSent = 0
        var fd: Int32 = -1
        var fileSize: Int64 = 0
        var remaining: Int64 = 0

        init(conn: NWConnection) {
            self.conn = conn
        }
    }

    /// 标记一个 listener 是否已经真正释放（进入 cancelled / failed）。
    private final class ListenerLifecycle {
        private let lock = NSLock()
        private var released = false
        private let semaphore = DispatchSemaphore(value: 0)

        var isReleased: Bool {
            lock.lock()
            defer { lock.unlock() }
            return released
        }

        func markReleased() {
            lock.lock()
            let first = !released
            released = true
            lock.unlock()
            if first { semaphore.signal() }
        }

        func waitForRelease(timeout: TimeInterval) {
            if isReleased { return }
            _ = semaphore.wait(timeout: .now() + timeout)
        }
    }

    private final class StartGate {
        private let semaphore = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var readyFlag = false
        private var failureFlag: String?
        private var conflictFlag = false

        func signalPortConflict() {
            lock.lock()
            conflictFlag = true
            lock.unlock()
            semaphore.signal()
        }

        var portConflict: Bool {
            lock.lock()
            defer { lock.unlock() }
            return conflictFlag
        }

        func signalReady() {
            lock.lock()
            readyFlag = true
            lock.unlock()
            semaphore.signal()
        }

        func signalFailure(_ text: String) {
            lock.lock()
            failureFlag = text
            lock.unlock()
            semaphore.signal()
        }

        func signalCancelled() {
            semaphore.signal()
        }

        var ready: Bool {
            lock.lock()
            defer { lock.unlock() }
            return readyFlag
        }

        var failureText: String? {
            lock.lock()
            defer { lock.unlock() }
            return failureFlag
        }

        func wait(timeout: TimeInterval) -> DispatchTimeoutResult {
            semaphore.wait(timeout: .now() + timeout)
        }
    }
}
