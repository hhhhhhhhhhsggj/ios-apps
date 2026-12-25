import Foundation
import Combine
import CryptoKit

// ============================================================================
// Lumo · 本地手机量化模型市场（数据层）
//
// 范围：只负责「目录 / 下载 / 断点续传 / 校验 / 导入 / 删除 / 重启恢复」。
// 不包含推理逻辑，也不启动推理进程；装好后的文件路径交给调用方（open 回调）。
//
// 目录条目全部经过真实验证（Tests/ModelStore/verify_catalog.py）：
//   · 只做元数据（HF API）+ HTTP Range: bytes=0-3 探测，不下载完整模型；
//   · 固定 revision（commit sha）→ 直链永久不可变；
//   · 文件大小、SHA-256 取自官方 LFS 元数据，并与响应头 x-linked-etag 对齐；
//   · 每个条目实测 HTTP 206 + 前 4 字节 == "GGUF"。
//
// 内存建议是「理论估算」：权重体积 + 上下文 KV 缓存 + 运行时开销，
// 用来筛掉装不下的机型，**不是真机实测结果**，真机表现还受系统占用 / 热降频影响。
// ============================================================================

// MARK: - 目录条目

// MARK: - 下载源（官方 Hugging Face / 用户自定义镜像）

/// 下载源只影响「从哪里取字节」，不改变目录固定的 revision、字节数与 SHA-256。
/// 自定义镜像必须沿用 Hugging Face 的路径结构 `/<repo>/resolve/<revision>/<file>`，
/// 落盘前仍按目录里的固定 SHA-256 与字节数校验，不一致的镜像内容一律丢弃。
enum LocalModelDownloadSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case huggingFace
    case customMirror

    var id: String { rawValue }

    var title: String {
        switch self {
        case .huggingFace: return "Hugging Face 官方"
        case .customMirror: return "自定义镜像"
        }
    }
}

struct LocalModelSpec: Identifiable, Codable, Hashable, Sendable {
    /// 稳定标识（同时是已安装记录的主键）
    let id: String
    /// 模型家族，如 "Qwen2.5"
    let family: String
    /// 展示名
    let displayName: String
    /// 发布方 / 量化方
    let publisher: String
    /// Hugging Face 仓库（公开、无 gate）
    let repoID: String
    /// 固定提交（不可变版本）
    let revision: String
    /// 仓库内相对文件名（也是本地保存的文件名）
    let fileName: String
    /// 精确字节数（LFS 元数据 + Range 响应 Content-Range 双向核对）
    let byteCount: Int64
    /// 文件 SHA-256（64 位小写十六进制，LFS oid）
    let sha256: String
    /// 量化格式，如 Q4_K_M / Q8_0
    let quantization: String
    /// 参数量（展示用）
    let parameterCount: String
    /// 训练上下文长度（token）
    let contextLength: Int
    /// 许可名称
    let license: String
    /// 许可要点（中文提示）
    let licenseNote: String
    /// 一句话说明
    let summary: String
    /// 运行期内存峰值建议（MB，理论估算：权重 + KV 缓存 + 运行时）
    let peakMemoryMB: Int
    /// 建议设备物理内存下限（GB）
    let recommendedDeviceRAMGB: Int
    /// 标签
    let tags: [String]

    /// 固定版本的官方下载直链（不可变，可断点续传）
    var downloadURL: URL {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "huggingface.co"
        comps.path = "/\(repoID)/resolve/\(revision)/\(fileName)"
        return comps.url ?? URL(string: "https://huggingface.co/\(repoID)/resolve/\(revision)/\(fileName)")!
    }

    /// 按当前下载源生成直链：官方源固定 huggingface.co；自定义镜像只替换根地址，
    /// 仓库路径、固定 revision 与文件名保持不变。镜像根地址无效时返回 nil（绝不静默回退官方）。
    func downloadURL(for source: LocalModelDownloadSource, mirrorBaseURL: String?) -> URL? {
        switch source {
        case .huggingFace:
            return downloadURL
        case .customMirror:
            guard let base = LocalModelKit.normalizedMirrorBaseURL(mirrorBaseURL),
                  var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
                return nil
            }
            let prefix = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
            comps.path = prefix + "/\(repoID)/resolve/\(revision)/\(fileName)"
            return comps.url
        }
    }

    var humanSize: String { LocalModelKit.formatBytes(byteCount) }
    var peakMemoryText: String { "约 \(LocalModelKit.formatBytes(Int64(peakMemoryMB) * 1_000_000))" }
}

// MARK: - 目录（5 个已实测的公开无门槛 GGUF）

enum LocalModelCatalog {
    /// 最近一次实测时间（UTC，由 verify_catalog.py 输出）
    static let verifiedAt = "2026-12-20T12:22:40Z"

    /// 验证方法说明（UI 展示，避免被误解成真机跑分）
    static let methodology = """
    目录里的下载直链均固定到具体提交版本，只用 Hugging Face 官方 API 读取大小 / SHA-256，\
    再用 Range: bytes=0-3 探测响应（HTTP 206、总长度一致、前 4 字节为 GGUF），没有下载完整模型。\
    内存建议是按模型体积与上下文 KV 缓存做的理论估算，未在真机上逐台实测。
    """

    static let all: [LocalModelSpec] = [
        LocalModelSpec(
            id: "qwen2.5-0.5b-instruct-q4_k_m",
            family: "Qwen2.5",
            displayName: "Qwen2.5 0.5B Instruct",
            publisher: "Qwen（阿里云通义千问官方）",
            repoID: "Qwen/Qwen2.5-0.5B-Instruct-GGUF",
            revision: "9217f5db79a29953eb74d5343926648285ec7e67",
            fileName: "qwen2.5-0.5b-instruct-q4_k_m.gguf",
            byteCount: 491_400_032,
            sha256: "74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db",
            quantization: "Q4_K_M",
            parameterCount: "0.5B",
            contextLength: 32768,
            license: "Apache-2.0",
            licenseNote: "可商用；分发时保留版权与许可声明。",
            summary: "体积最小的入门档：短问答、改写、翻译够用，弱网或老机型首选。",
            peakMemoryMB: 1100,
            recommendedDeviceRAMGB: 4,
            tags: ["最省内存", "响应最快", "入门"]
        ),
        LocalModelSpec(
            id: "qwen3-0.6b-q8_0",
            family: "Qwen3",
            displayName: "Qwen3 0.6B（Q8_0）",
            publisher: "Qwen（阿里云通义千问官方）",
            repoID: "Qwen/Qwen3-0.6B-GGUF",
            revision: "23749fefcc72300e3a2ad315e1317431b06b590a",
            fileName: "Qwen3-0.6B-Q8_0.gguf",
            byteCount: 639_446_688,
            sha256: "9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031",
            quantization: "Q8_0",
            parameterCount: "0.6B",
            contextLength: 32768,
            license: "Apache-2.0",
            licenseNote: "可商用；分发时保留版权与许可声明。",
            summary: "官方唯一现成的 Q8 高精度小模型，支持思考模式（输出更啰嗦，首字延迟略高）。",
            peakMemoryMB: 1400,
            recommendedDeviceRAMGB: 4,
            tags: ["思考模式", "Q8 高精度", "官方目录"]
        ),
        LocalModelSpec(
            id: "deepseek-r1-distill-qwen-1.5b-q4_k_m",
            family: "DeepSeek-R1 蒸馏",
            displayName: "DeepSeek-R1-Distill-Qwen 1.5B",
            publisher: "DeepSeek 权重 · Unsloth 量化",
            repoID: "unsloth/DeepSeek-R1-Distill-Qwen-1.5B-GGUF",
            revision: "3cb4d15544a2a5e07439592b9a0965b6445fbd34",
            fileName: "DeepSeek-R1-Distill-Qwen-1.5B-Q4_K_M.gguf",
            byteCount: 1_117_321_312,
            sha256: "f3bdf9cf31dee4b57ae4e455a1cb0d01b5c2c1b50d72d3112141c195506c2840",
            quantization: "Q4_K_M",
            parameterCount: "1.5B",
            contextLength: 32768,
            license: "Apache-2.0（量化仓库）/ MIT（DeepSeek 基座）",
            licenseNote: "基座 deepseek-ai/DeepSeek-R1-Distill-Qwen-1.5B 为 MIT；本 GGUF 量化仓库卡片标注 Apache-2.0。",
            summary: "带思维链的蒸馏模型，数学与代码题更强；会先输出推理过程，适合不赶时间的场景。",
            peakMemoryMB: 2200,
            recommendedDeviceRAMGB: 6,
            tags: ["数学/代码", "思维链", "社区量化"]
        ),
        LocalModelSpec(
            id: "qwen2.5-1.5b-instruct-q4_k_m",
            family: "Qwen2.5",
            displayName: "Qwen2.5 1.5B Instruct",
            publisher: "Qwen（阿里云通义千问官方）",
            repoID: "Qwen/Qwen2.5-1.5B-Instruct-GGUF",
            revision: "91cad51170dc346986eccefdc2dd33a9da36ead9",
            fileName: "qwen2.5-1.5b-instruct-q4_k_m.gguf",
            byteCount: 1_117_320_736,
            sha256: "6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e",
            quantization: "Q4_K_M",
            parameterCount: "1.5B",
            contextLength: 32768,
            license: "Apache-2.0",
            licenseNote: "可商用；分发时保留版权与许可声明。",
            summary: "手机上的均衡款：中文通顺度与速度平衡，日常对话、总结、长文摘录都合适。",
            peakMemoryMB: 2200,
            recommendedDeviceRAMGB: 6,
            tags: ["均衡", "中文友好", "官方目录"]
        ),
        LocalModelSpec(
            id: "qwen2.5-3b-instruct-q4_k_m",
            family: "Qwen2.5",
            displayName: "Qwen2.5 3B Instruct",
            publisher: "Qwen（阿里云通义千问官方）",
            repoID: "Qwen/Qwen2.5-3B-Instruct-GGUF",
            revision: "7dabda4d13d513e3e842b20f0d435c732f172cbe",
            fileName: "qwen2.5-3b-instruct-q4_k_m.gguf",
            byteCount: 2_104_932_768,
            sha256: "626b4a6678b86442240e33df819e00132d3ba7dddfe1cdc4fbb18e0a9615c62d",
            quantization: "Q4_K_M",
            parameterCount: "3B",
            contextLength: 32768,
            license: "Qwen Research License（非商用）",
            licenseNote: "官方仓库标注 qwen-research：仅限研究 / 非商业用途，商用需另行向阿里云申请授权。",
            summary: "目录里最强的 3B，写作与推理明显更好；文件与内存占用都偏大，建议 8GB 机型。",
            peakMemoryMB: 3300,
            recommendedDeviceRAMGB: 8,
            tags: ["质量最高", "大体积", "仅非商用"]
        ),
    ]

    static func spec(id: String) -> LocalModelSpec? {
        all.first { $0.id == id }
    }

    static func spec(sha256: String) -> LocalModelSpec? {
        let wanted = sha256.lowercased()
        return all.first { $0.sha256.lowercased() == wanted }
    }
}

// MARK: - 错误

enum LocalModelError: LocalizedError, Equatable {
    case invalidFileName(String)
    case unsupportedFile(String)
    case notGGUF(String)
    case emptyFile(String)
    case insufficientSpace(needed: Int64, available: Int64)
    case destinationExists(String)
    case duplicate(String)
    case notInstalled(String)
    case checksumMismatch(expected: String, actual: String)
    case sizeMismatch(expected: Int64, actual: Int64)
    case pathEscape
    case ioFailure(String)

    var errorDescription: String? {
        switch self {
        case .invalidFileName(let name):
            return "文件名不安全，已拒绝：\(name)"
        case .unsupportedFile(let name):
            return "只支持导入 .gguf 文件：\(name)"
        case .notGGUF(let name):
            return "不是有效的 GGUF 文件（缺少 GGUF 魔数）：\(name)"
        case .emptyFile(let name):
            return "文件为空或读取失败：\(name)"
        case .insufficientSpace(let needed, let available):
            return "存储空间不足：需要 \(LocalModelKit.formatBytes(needed))，当前可用 \(LocalModelKit.formatBytes(available))"
        case .destinationExists(let name):
            return "目标位置已有同名文件 \(name)，为避免误覆盖已停止；请先删除或改名后再导入"
        case .duplicate(let name):
            return "相同内容的模型已在本地（\(name)），无需重复导入"
        case .notInstalled(let id):
            return "该模型未安装或不完整：\(id)"
        case .checksumMismatch(let expected, let actual):
            return "SHA-256 校验失败：期望 \(expected.prefix(16))…，实际 \(actual.prefix(16))…；文件可能被修改或下载不完整"
        case .sizeMismatch(let expected, let actual):
            return "文件大小不符：期望 \(expected) 字节，实际 \(actual) 字节"
        case .pathEscape:
            return "路径越界：目标不在本地模型目录内，已拒绝操作"
        case .ioFailure(let message):
            return "读写失败：\(message)"
        }
    }
}

// MARK: - 纯工具（可在 Tests/ModelStore 里独立编译测试）

enum LocalModelKit {
    /// 下载中的临时后缀：`<fileName>.part`
    static let partExtension = "part"
    /// 导入暂存前缀：`.import-<uuid>.part`（隐藏文件，重启时清理）
    static let stagingPrefix = ".import-"
    /// 预留磁盘余量，避免写满用户还在使用的空间
    static let diskSafetyMargin: Int64 = 64 * 1024 * 1024
    /// 流式读写块大小（1 MiB）→ 全程峰值内存与模型大小无关
    static let chunkSize = 1 << 20
    /// 资源占用说明（UI 展示）
    static let resourceNote = "默认同时只跑 1 个下载（可设 2），每个下载单连接、数据块直接写盘；SHA-256 校验与导入都按 1 MiB 分块流式计算，额外内存不到几 MB，与模型体积无关。"
    /// GGUF 魔数
    static let ggufMagic: [UInt8] = [0x47, 0x47, 0x55, 0x46]
    /// 支持的扩展名
    static let allowedExtension = "gguf"

    // MARK: 目录

    static func defaultModelsDirectory() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("LocalModels", isDirectory: true)
    }

    /// 规范化并校验用户填写的镜像根地址：只接受 https、无账号/查询/片段、路径不含 `..`；
    /// 去掉末尾 `/`，返回可直接拼接 `/<repo>/resolve/<revision>/<file>` 的根 URL。
    static func normalizedMirrorBaseURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard var comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(), scheme == "https",
              let host = comps.host, !host.isEmpty,
              comps.user == nil, comps.password == nil,
              comps.query == nil, comps.fragment == nil else {
            return nil
        }
        var path = comps.path
        if path.contains("..") { return nil }
        while path.hasSuffix("/") { path.removeLast() }
        comps.scheme = "https"
        comps.path = path
        guard let url = comps.url, url.host != nil else { return nil }
        let text = url.absoluteString
        if text.hasSuffix("/") {
            return URL(string: String(text.dropLast()))
        }
        return url
    }

    static func partURL(for finalURL: URL) -> URL {
        finalURL.appendingPathExtension(partExtension)
    }

    // MARK: 文件名与路径安全

    /// 只接受「单个文件名」：不含分隔符、控制字符、`..`，不以 `.` 开头，长度受限。
    static func isSafeFileName(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 160 else { return false }
        if raw == "." || raw == ".." { return false }
        if raw.hasPrefix(".") { return false }
        if raw.contains("/") || raw.contains("\\") { return false }
        if raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return false }
        if raw.contains("..") { return false }
        if raw.contains(":") { return false }
        return true
    }

    /// 去掉首尾空白后校验，失败返回 nil。
    static func sanitizeFileName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isSafeFileName(trimmed) ? trimmed : nil
    }

    /// 在指定目录下解析一个安全子路径；任何越界 / 绝对路径 / 符号链接逃逸都返回 nil。
    static func safeChild(named name: String, in directory: URL) -> URL? {
        guard isSafeFileName(name) else { return nil }
        let root = directory.standardizedFileURL
        let candidate = root.appendingPathComponent(name, isDirectory: false).standardizedFileURL
        // 字面层面：父目录必须就是 root
        guard candidate.deletingLastPathComponent().path == root.path else { return nil }
        guard isContained(candidate, in: root) else { return nil }
        return candidate
    }

    /// `url` 是否位于 `directory` 之内（同时比对字面路径与符号链接解析后的真实路径）。
    /// 注意 iOS / macOS 的 `/var` 实际指向 `/private/var`，所以两种写法都要认。
    static func isContained(_ url: URL, in directory: URL) -> Bool {
        let rootRaw = prefixPath(directory.standardizedFileURL.path)
        let rootResolved = prefixPath(directory.standardizedFileURL.resolvingSymlinksInPath().path)
        func within(_ candidate: String) -> Bool {
            candidate.hasPrefix(rootRaw) || candidate.hasPrefix(rootResolved)
        }
        let lexical = url.standardizedFileURL.path
        guard within(lexical) else { return false }
        // 目标文件存在时，解析后的真实路径也必须仍在目录内（防符号链接逃逸）
        if FileManager.default.fileExists(atPath: url.path) {
            return within(url.standardizedFileURL.resolvingSymlinksInPath().path)
        }
        return true
    }

    private static func prefixPath(_ path: String) -> String {
        path.hasSuffix("/") ? path : path + "/"
    }

    /// 目标路径已存在且是符号链接 → 拒绝写入（避免借链接覆盖目录外文件）
    static func isSymlink(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return (attrs[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    // MARK: 大小 / 格式化

    static func fileSize(_ url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType, type == .typeRegular,
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    static func freeSpace(at url: URL) -> Int64? {
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage {
            return available
        }
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let available = values.volumeAvailableCapacity {
            return Int64(available)
        }
        return nil
    }

    /// 十进制（1000 进制）格式化，与 iOS 存储显示一致：491400032 → "491.4 MB"
    static func formatBytes(_ bytes: Int64) -> String {
        let value = max(0, bytes)
        if value < 1000 { return "\(value) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var number = Double(value) / 1000.0
        var index = 0
        while number >= 1000.0 && index < units.count - 1 {
            number /= 1000.0
            index += 1
        }
        return String(format: "%.1f %@", number, units[index])
    }

    static func formatSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "—" }
        return formatBytes(Int64(bytesPerSecond)) + "/s"
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) 秒" }
        if total < 3600 { return "\(total / 60) 分 \(total % 60) 秒" }
        return "\(total / 3600) 小时 \((total % 3600) / 60) 分"
    }

    // MARK: 校验与哈希

    static func isHexSHA256(_ text: String) -> Bool {
        guard text.count == 64 else { return false }
        return text.unicodeScalars.allSatisfy { s in
            (s.value >= 48 && s.value <= 57) || (s.value >= 97 && s.value <= 102)
        }
    }

    static func sha256Hex(_ data: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: data)
        return hex(hasher.finalize())
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 读取文件前 4 字节是否为 GGUF 魔数
    static func hasGGUFMagic(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        return Array(head) == ggufMagic
    }

    /// 流式 SHA-256（1 MiB 块，峰值内存与文件大小无关）
    static func sha256Hex(of url: URL, chunkSize: Int = LocalModelKit.chunkSize) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }

    /// 校验下载完成的 .part 并原子发布为最终文件。
    /// 规则：大小必须精确一致；SHA-256 必须一致；**绝不覆盖**已存在的最终文件。
    /// 返回最终文件的 SHA-256；校验失败会删除损坏的 .part，避免继续续传脏数据。
    @discardableResult
    static func verifyAndPublish(partURL: URL,
                                 finalURL: URL,
                                 expectedSize: Int64?,
                                 expectedSHA256: String?,
                                 modelsDirectory: URL? = nil) throws -> String {
        let fm = FileManager.default
        guard let size = fileSize(partURL), size > 0 else {
            throw LocalModelError.emptyFile(partURL.lastPathComponent)
        }
        if let expectedSize, expectedSize > 0, size != expectedSize {
            try? fm.removeItem(at: partURL)
            throw LocalModelError.sizeMismatch(expected: expectedSize, actual: size)
        }
        let actual = try sha256Hex(of: partURL)
        if let expectedSHA256 {
            let expected = expectedSHA256.lowercased()
            if actual != expected {
                try? fm.removeItem(at: partURL)
                throw LocalModelError.checksumMismatch(expected: expected, actual: actual)
            }
        }
        if fm.fileExists(atPath: finalURL.path) || isSymlink(finalURL) {
            throw LocalModelError.destinationExists(finalURL.lastPathComponent)
        }
        if let root = modelsDirectory, !isContained(finalURL, in: root) {
            throw LocalModelError.pathEscape
        }
        guard ggufMagicIfAvailable(partURL) else {
            try? fm.removeItem(at: partURL)
            throw LocalModelError.notGGUF(partURL.lastPathComponent)
        }
        do {
            try fm.moveItem(at: partURL, to: finalURL)
        } catch {
            // move 不覆盖已有目标；竞态下目标被创建 → 明确报冲突
            if fm.fileExists(atPath: finalURL.path) {
                throw LocalModelError.destinationExists(finalURL.lastPathComponent)
            }
            throw LocalModelError.ioFailure(error.localizedDescription)
        }
        return actual
    }

    /// 对下载产物做一次魔数检查（只在文件 >= 4 字节时）
    static func ggufMagicIfAvailable(_ url: URL) -> Bool {
        return hasGGUFMagic(url)
    }

    // MARK: 导入

    struct ImportCandidate: Equatable {
        let fileName: String
        let size: Int64
    }

    /// 导入前的静态校验（不复制、不改动源文件）
    static func validateImportCandidate(url: URL, modelsDirectory: URL) throws -> ImportCandidate {
        let fm = FileManager.default
        let name = url.lastPathComponent
        guard let safeName = sanitizeFileName(name) else {
            throw LocalModelError.invalidFileName(name)
        }
        let ext = (safeName as NSString).pathExtension.lowercased()
        guard ext == allowedExtension else {
            throw LocalModelError.unsupportedFile(safeName)
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            throw LocalModelError.emptyFile(safeName)
        }
        // 源文件已在模型目录里 → 不需要再复制一份
        if isContained(url, in: modelsDirectory) {
            throw LocalModelError.destinationExists(safeName)
        }
        guard let size = fileSize(url), size > 0 else {
            throw LocalModelError.emptyFile(safeName)
        }
        guard size > 64, hasGGUFMagic(url) else {
            throw LocalModelError.notGGUF(safeName)
        }
        if let free = freeSpace(at: modelsDirectory), free < size + diskSafetyMargin {
            throw LocalModelError.insufficientSpace(needed: size + diskSafetyMargin, available: free)
        }
        return ImportCandidate(fileName: safeName, size: size)
    }

    /// 复制 + 流式计算 SHA-256（1 MiB 块）；源文件保持不变。
    /// progress 在后台线程按约 0.2 秒节流回调，参数为已写入字节数。
    @discardableResult
    static func copyAndHash(source: URL,
                            destination: URL,
                            total: Int64,
                            chunkSize: Int = LocalModelKit.chunkSize,
                            progress: ((Int64) -> Void)? = nil) throws -> String {
        let fm = FileManager.default
        try? fm.removeItem(at: destination)
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw LocalModelError.ioFailure("无法创建暂存文件")
        }
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        var hasher = SHA256()
        var done: Int64 = 0
        var lastReport = CFAbsoluteTimeGetCurrent()
        while true {
            let chunk = try reader.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            try writer.write(contentsOf: chunk)
            hasher.update(data: chunk)
            done += Int64(chunk.count)
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastReport >= 0.2 {
                lastReport = now
                progress?(done)
            }
        }
        progress?(done)
        if total > 0, done != total {
            throw LocalModelError.sizeMismatch(expected: total, actual: done)
        }
        return hex(hasher.finalize())
    }

    /// 导入完成后的发布：根据 SHA-256 去重、定位最终文件名，**不覆盖任何已有文件**。
    /// 返回 (最终文件名, 条目 id, 是否命中目录条目)。
    static func resolveImportDestination(sha256: String,
                                         originalName: String,
                                         modelsDirectory: URL,
                                         existingRecords: [LocalModelRecord]) throws -> (fileName: String, id: String, matchedSpec: LocalModelSpec?) {
        let sha = sha256.lowercased()
        // 1. 与目录条目同内容 → 归到目录条目下（文件名用目录的固定名）
        if let spec = LocalModelCatalog.spec(sha256: sha) {
            let finalURL = safeChild(named: spec.fileName, in: modelsDirectory)
            guard let finalURL else { throw LocalModelError.pathEscape }
            if FileManager.default.fileExists(atPath: finalURL.path)
                || existingRecords.contains(where: { $0.id == spec.id }) {
                throw LocalModelError.duplicate(spec.fileName)
            }
            return (spec.fileName, spec.id, spec)
        }
        // 2. 任意 GGUF：按原名保存
        guard let safeName = sanitizeFileName(originalName) else {
            throw LocalModelError.invalidFileName(originalName)
        }
        guard let finalURL = safeChild(named: safeName, in: modelsDirectory) else {
            throw LocalModelError.pathEscape
        }
        if FileManager.default.fileExists(atPath: finalURL.path)
            || existingRecords.contains(where: { $0.fileName.lowercased() == safeName.lowercased() }) {
            throw LocalModelError.destinationExists(safeName)
        }
        let id = "import-\(sha.prefix(16))"
        if existingRecords.contains(where: { $0.id == id || ($0.actualSHA256?.lowercased() == sha) }) {
            throw LocalModelError.duplicate(safeName)
        }
        return (safeName, id, nil)
    }
}

// MARK: - 安装记录（持久化到 state.json）

struct LocalModelRecord: Codable, Equatable, Identifiable {
    var id: String
    var fileName: String
    /// 命中目录条目时为条目 id；导入的任意 GGUF 为 nil
    var specID: String?
    var displayName: String
    var byteCount: Int64
    var expectedSHA256: String?
    var actualSHA256: String?
    var verified: Bool
    var isImported: Bool
    var sourceURL: String?
    var installedAt: Date
}

struct LocalModelPersistedState: Codable {
    var version: Int = 1
    var records: [LocalModelRecord] = []
    /// 新增字段用可选类型：旧版 state.json 没有这两个键时仍能正常解码，不会被当成损坏而丢记录。
    var downloadSource: LocalModelDownloadSource? = nil
    var mirrorBaseURL: String? = nil
}

// MARK: - 运行期状态

enum LocalModelStatus: Equatable {
    case available
    case queued
    case downloading
    case paused
    case verifying
    case installed(verified: Bool)
    case failed(String)

    var isInstalled: Bool {
        if case .installed = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .queued, .downloading, .verifying: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .available: return "未下载"
        case .queued: return "排队中"
        case .downloading: return "下载中"
        case .paused: return "已暂停"
        case .verifying: return "校验中"
        case .installed(let verified): return verified ? "已安装 · 已校验" : "已安装 · 待校验"
        case .failed: return "下载失败"
        }
    }
}

struct LocalModelEntry: Identifiable, Equatable {
    let id: String
    /// nil 表示用户自行导入的任意 GGUF
    let spec: LocalModelSpec?
    var fileName: String
    var status: LocalModelStatus
    var bytesDone: Int64
    var totalBytes: Int64
    var bytesPerSecond: Double
    var installedAt: Date?
    var verified: Bool
    var actualSHA256: String?
    var errorMessage: String?

    var isImported: Bool { spec == nil }

    var title: String {
        if let spec { return spec.displayName }
        if fileName.lowercased().hasSuffix(".gguf") {
            return String(fileName.dropLast(5))
        }
        return fileName
    }

    var subtitle: String {
        if let spec {
            return "\(spec.family) · \(spec.parameterCount) · \(spec.quantization) · \(spec.humanSize)"
        }
        return "导入的 GGUF · \(LocalModelKit.formatBytes(totalBytes))"
    }

    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(bytesDone) / Double(totalBytes)))
    }

    var remainingBytes: Int64 { max(0, totalBytes - bytesDone) }

    var remainingSeconds: TimeInterval? {
        guard case .downloading = status, bytesPerSecond > 1 else { return nil }
        return Double(remainingBytes) / bytesPerSecond
    }
}

// MARK: - 下载 / 导入前告知（网络流量 + 本地存储）

struct LocalModelDisclosure: Identifiable, Equatable {
    enum Kind: String {
        case download
        case importFile
    }

    let id: String
    let kind: Kind
    let title: String
    /// 本次将消耗的网络流量（续传时只算剩余部分；导入为 0）
    let networkBytes: Int64
    /// 本次在本地占用的存储
    let localBytes: Int64
    let freeSpaceBytes: Int64?
    let confirmTitle: String
    let lines: [String]

    var message: String { lines.joined(separator: "\n\n") }
    var usesNetwork: Bool { networkBytes > 0 }
}

// MARK: - 单个传输（后台队列写盘，峰值内存恒定）

/// 一个模型的下载任务：默认 URLSession + Range 续传 + 256 KiB 级流式写盘。
/// 只负责把字节可靠地写入 `.part` 文件；SHA-256 校验在落盘后单独进行（可承受暂停/重启）。
final class LocalModelTransfer: NSObject, URLSessionDataDelegate {
    enum Event {
        case progress(done: Int64, total: Int64, bytesPerSecond: Double)
        case paused(bytesDone: Int64)
        case cancelled
        case failed(String)
        case completed(bytesWritten: Int64)
    }

    private enum StopReason {
        case none
        case pause
        case cancel
    }

    struct ContentRange {
        let start: Int64
        let end: Int64?
        let total: Int64?
    }

    private let sourceURL: URL
    private let partURL: URL
    private let expectedBytes: Int64?
    private let startOffset: Int64
    private let lock = NSLock()
    private var stopReason: StopReason = .none
    private var failureMessage: String?
    private var delivered = false
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var expectedTotal: Int64 = 0
    private var startedAt: CFAbsoluteTime = 0
    private var lastReport: CFAbsoluteTime = 0
    /// 事件回调在 URLSession 的串行 delegate 队列上触发，调用方自行切回主线程
    var onEvent: ((Event) -> Void)?

    init(sourceURL: URL, partURL: URL, expectedBytes: Int64?, existingBytes: Int64) {
        self.sourceURL = sourceURL
        self.partURL = partURL
        self.expectedBytes = expectedBytes
        self.startOffset = max(0, existingBytes)
        self.written = max(0, existingBytes)
        super.init()
    }

    // MARK: 控制

    func start() {
        startedAt = CFAbsoluteTimeGetCurrent()
        lastReport = startedAt
        var request = URLRequest(url: sourceURL)
        request.httpMethod = "GET"
        request.setValue("LumoMinisKit/1.5 (iOS; LumoLocalModelMarket)", forHTTPHeaderField: "User-Agent")
        // 关闭压缩编码，保证 Range 字节偏移与磁盘上的 GGUF 字节一一对应
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if startOffset > 0 {
            request.setValue("bytes=\(startOffset)-", forHTTPHeaderField: "Range")
        }
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        // 单连接：不并发分片，既省流量也避免多份缓冲抬高内存
        config.httpMaximumConnectionsPerHost = 1
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 60 * 60
        config.waitsForConnectivity = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "lumo.localmodel.transfer"
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        self.session = session
        let task = session.dataTask(with: request)
        self.task = task
        task.resume()
    }

    /// 暂停：保留 `.part`，可断点继续
    func pause() { requestStop(.pause) }

    /// 取消：删除 `.part`
    func cancel() { requestStop(.cancel) }

    private func requestStop(_ reason: StopReason) {
        lock.lock()
        if stopReason == .none { stopReason = reason }
        lock.unlock()
        task?.cancel()
    }

    private var currentStopReason: StopReason {
        lock.lock()
        defer { lock.unlock() }
        return stopReason
    }

    private var currentFailure: String? {
        lock.lock()
        defer { lock.unlock() }
        return failureMessage
    }

    private func rememberFailure(_ message: String) {
        lock.lock()
        if failureMessage == nil { failureMessage = message }
        lock.unlock()
    }

    private func closeHandle() {
        try? handle?.close()
        handle = nil
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            rememberFailure("服务器返回了非 HTTP 响应")
            return
        }
        let status = http.statusCode
        var offset: Int64 = 0
        var total: Int64 = expectedBytes ?? 0

        if status == 206 {
            guard let header = http.value(forHTTPHeaderField: "Content-Range"),
                  let range = LocalModelTransfer.parseContentRange(header) else {
                completionHandler(.cancel)
                rememberFailure("续传响应缺少合法的 Content-Range")
                return
            }
            if range.start != startOffset {
                completionHandler(.cancel)
                rememberFailure("续传位置不一致（本地已下载 \(startOffset) 字节，服务器从 \(range.start) 开始）")
                return
            }
            offset = range.start
            if let serverTotal = range.total {
                if let expectedBytes, serverTotal != expectedBytes {
                    completionHandler(.cancel)
                    rememberFailure("文件大小与目录固定值不一致：服务器 \(serverTotal) 字节，期望 \(expectedBytes) 字节")
                    return
                }
                total = serverTotal
            }
        } else if status == 200 {
            offset = 0
            if let lengthText = http.value(forHTTPHeaderField: "Content-Length"), let length = Int64(lengthText) {
                if let expectedBytes, length != expectedBytes {
                    completionHandler(.cancel)
                    rememberFailure("文件大小与目录固定值不一致：服务器 \(length) 字节，期望 \(expectedBytes) 字节")
                    return
                }
                total = length
            }
        } else if status == 416 {
            completionHandler(.cancel)
            rememberFailure("服务器拒绝续传范围（HTTP 416），请取消后重新开始下载")
            return
        } else {
            completionHandler(.cancel)
            rememberFailure("下载服务器返回 HTTP \(status)")
            return
        }

        expectedTotal = total
        let fm = FileManager.default
        do {
            if offset == 0 {
                // 服务器忽略 Range（或本来就是新下载）→ 从 0 开始，截断旧内容
                try? fm.removeItem(at: partURL)
                guard fm.createFile(atPath: partURL.path, contents: nil) else {
                    completionHandler(.cancel)
                    rememberFailure("无法在模型目录创建临时下载文件")
                    return
                }
                handle = try FileHandle(forWritingTo: partURL)
                written = 0
            } else {
                if !fm.fileExists(atPath: partURL.path) {
                    guard fm.createFile(atPath: partURL.path, contents: nil) else {
                        completionHandler(.cancel)
                        rememberFailure("续传所需的临时文件丢失，且无法重建")
                        return
                    }
                }
                let fileHandle = try FileHandle(forWritingTo: partURL)
                handle = fileHandle
                try fileHandle.truncate(atOffset: UInt64(offset))
                try fileHandle.seek(toOffset: UInt64(offset))
                written = offset
            }
        } catch {
            completionHandler(.cancel)
            rememberFailure("写入临时文件失败：\(error.localizedDescription)")
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            rememberFailure("写入下载数据失败：\(error.localizedDescription)")
            dataTask.cancel()
            return
        }
        written += Int64(data.count)
        emitProgress(throttled: true)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        closeHandle()
        session.finishTasksAndInvalidate()
        self.session = nil
        guard !delivered else { return }
        delivered = true
        let reason = currentStopReason
        if reason == .cancel {
            try? FileManager.default.removeItem(at: partURL)
            onEvent?(.cancelled)
            return
        }
        if reason == .pause {
            onEvent?(.paused(bytesDone: written))
            return
        }
        if let message = currentFailure {
            onEvent?(.failed(message))
            return
        }
        if let error {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
                // 系统取消（非用户主动）也当暂停处理，保留已下载部分
                onEvent?(.paused(bytesDone: written))
            } else {
                onEvent?(.failed(LocalModelTransfer.friendlyMessage(for: error)))
            }
            return
        }
        let expected = expectedTotal > 0 ? expectedTotal : (expectedBytes ?? written)
        if let expectedBytes, written != expectedBytes {
            onEvent?(.failed("下载大小不符：期望 \(expectedBytes) 字节，实际 \(written) 字节"))
            return
        }
        if written != expected {
            onEvent?(.failed("下载大小不符：期望 \(expected) 字节，实际 \(written) 字节"))
            return
        }
        onEvent?(.completed(bytesWritten: written))
    }

    // MARK: 解析与提示

    /// 解析 `Content-Range: bytes 0-3/491400032`
    static func parseContentRange(_ value: String) -> ContentRange? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let rest = trimmed.dropFirst(6)
        let halves = rest.split(separator: "/", maxSplits: 1)
        guard let rangePart = halves.first else { return nil }
        let bounds = rangePart.split(separator: "-", maxSplits: 1)
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]) else { return nil }
        var total: Int64?
        if halves.count == 2 {
            let text = String(halves[1]).trimmingCharacters(in: .whitespaces)
            if text != "*" { total = Int64(text) }
        }
        return ContentRange(start: start, end: end, total: total)
    }

    static func friendlyMessage(for error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else {
            return "下载失败：\(error.localizedDescription)"
        }
        switch ns.code {
        case NSURLErrorNotConnectedToInternet:
            return "网络不可用；已下载的部分已保留，联网后点「继续」即可"
        case NSURLErrorTimedOut:
            return "网络超时；已下载的部分已保留，可点「继续」续传"
        case NSURLErrorNetworkConnectionLost:
            return "网络中断；已下载的部分已保留，可点「继续」续传"
        case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed:
            return "无法连接下载服务器，请检查网络后重试"
        case NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
            return "当前网络策略不允许下载（低数据模式 / 漫游限制）"
        case NSURLErrorNoPermissionsToReadFile:
            return "没有写入模型目录的权限"
        default:
            return "下载失败（URLError \(ns.code)）：\(ns.localizedDescription)"
        }
    }

    private func emitProgress(throttled: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        if throttled, now - lastReport < 0.25 { return }
        lastReport = now
        let elapsed = now - startedAt
        let moved = Double(written - startOffset)
        let bps = (elapsed > 0.3 && moved > 0) ? moved / elapsed : 0
        let total = max(expectedTotal, expectedBytes ?? 0, written)
        onEvent?(.progress(done: written, total: total, bytesPerSecond: bps))
    }
}

// MARK: - 本地模型存储（下载 / 断点续传 / 校验 / 导入 / 删除 / 重启恢复）

/// 本地 GGUF 模型仓库。文件统一放在 `Application Support/LocalModels/`（不参与 iCloud 备份）：
///   · 下载中：`<fileName>.part`，记录在 `state.json` 的旁路由文件存在性推导，重启后可续传；
///   · 完成后：按固定 SHA-256 校验，再原子重命名到 `<fileName>`；
///   · 导入：流式复制到隐藏暂存 `.import-<uuid>.part` 并计算 SHA-256，校验后原子发布；
///   · 任何情况下都不覆盖已有文件；所有路径都限制在模型目录内（防越界 / 符号链接逃逸）。
///
/// 并发与内存：默认同时只跑 1 个传输（`maxConcurrentDownloads` 可设为 2），每个传输单连接、
/// 直接把 URLSession 回调块写入磁盘，校验 / 导入按 1 MiB 分块流式计算，峰值内存与模型大小无关。
@MainActor
final class LocalModelStore: ObservableObject {
    static let shared = LocalModelStore()

    let modelsDirectory: URL
    let maxConcurrentDownloads: Int

    @Published private(set) var entries: [LocalModelEntry] = []
    @Published private(set) var lastError: String?
    @Published private(set) var isImporting = false
    @Published private(set) var importBytesDone: Int64 = 0
    @Published private(set) var importTotalBytes: Int64 = 0
    /// 当前下载源：只决定从官方 HF 还是用户自定义镜像取字节；校验值始终来自目录固定常量。
    @Published private(set) var downloadSource: LocalModelDownloadSource = .huggingFace
    @Published private(set) var mirrorBaseURL: String = ""

    private var records: [String: LocalModelRecord] = [:]
    private var transfers: [String: LocalModelTransfer] = [:]
    private var queue: [String] = []
    /// 正在进行的传输实际使用的下载地址（写入安装记录时用，避免把镜像下载记成官方地址）。
    private var activeSourceURLs: [String: URL] = [:]

    // MARK: 初始化

    init(directory: URL? = nil, maxConcurrentDownloads: Int = 1, loadDiskState: Bool = true) {
        self.modelsDirectory = directory ?? LocalModelKit.defaultModelsDirectory()
        self.maxConcurrentDownloads = min(max(1, maxConcurrentDownloads), 2)
        if loadDiskState {
            prepareDirectory()
            reloadFromDisk()
        }
    }

    private var stateURL: URL {
        modelsDirectory.appendingPathComponent("state.json", isDirectory: false)
    }

    private var recordsArray: [LocalModelRecord] { Array(records.values) }

    private func prepareDirectory() {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
            var url = modelsDirectory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true // 模型可重新下载，不占 iCloud 备份
            try? url.setResourceValues(values)
        } catch {
            lastError = "无法创建模型目录：\(error.localizedDescription)"
        }
    }

    // MARK: 查询

    func entry(for id: String) -> LocalModelEntry? {
        entries.first { $0.id == id }
    }

    /// 已安装且文件仍在目录内 → 返回可直接交给推理页的文件 URL；否则 nil。
    func fileURL(for id: String) -> URL? {
        guard let entry = entry(for: id) else { return nil }
        guard case .installed = entry.status else { return nil }
        guard let url = LocalModelKit.safeChild(named: entry.fileName, in: modelsDirectory) else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard LocalModelKit.isContained(url, in: modelsDirectory) else { return nil }
        return url
    }

    func isInstalledAndUsable(_ id: String) -> Bool { fileURL(for: id) != nil }

    /// 目录条目（按目录顺序）
    var catalogEntries: [LocalModelEntry] {
        entries.filter { $0.spec != nil }
    }

    /// 用户导入的任意 GGUF
    var importedEntries: [LocalModelEntry] {
        entries.filter { $0.isImported }
    }

    var installedBytes: Int64 {
        entries.reduce(0) { sum, entry in
            if case .installed = entry.status { return sum + entry.totalBytes }
            return sum
        }
    }

    var partialBytes: Int64 {
        entries.reduce(0) { sum, entry in
            switch entry.status {
            case .downloading, .paused, .queued, .failed, .verifying:
                return sum + (entry.status.isInstalled ? 0 : entry.bytesDone)
            default:
                return sum
            }
        }
    }

    var freeDiskBytes: Int64? { LocalModelKit.freeSpace(at: modelsDirectory) }

    var deviceMemoryGB: Int {
        let bytes = Double(ProcessInfo.processInfo.physicalMemory)
        return max(1, Int((bytes / 1_073_741_824.0).rounded()))
    }

    /// 设备内存低于建议值时的提醒（只提醒，不阻止下载）
    func memoryWarning(for spec: LocalModelSpec) -> String? {
        let device = deviceMemoryGB
        if device < spec.recommendedDeviceRAMGB {
            return "本机内存约 \(device) GB，低于该模型的建议值 \(spec.recommendedDeviceRAMGB) GB；加载后可能被系统回收，建议先试更小的量化版本。"
        }
        return nil
    }

    /// 重新扫描磁盘（有传输 / 导入进行中时不打断）
    func refresh() {
        guard transfers.isEmpty, queue.isEmpty, !isImporting else { return }
        prepareDirectory()
        reloadFromDisk()
    }

    // MARK: 下载源切换

    /// 当前源对指定模型解析出的下载地址；自定义镜像无效时为 nil（下载会明确报错，不偷偷换回官方）。
    func downloadURL(for spec: LocalModelSpec) -> URL? {
        spec.downloadURL(for: downloadSource, mirrorBaseURL: mirrorBaseURL)
    }

    /// 当前源的主机名（界面展示用）。
    var downloadSourceHost: String {
        switch downloadSource {
        case .huggingFace:
            return "huggingface.co"
        case .customMirror:
            return LocalModelKit.normalizedMirrorBaseURL(mirrorBaseURL)?.host ?? mirrorBaseURL
        }
    }

    /// 当前是否有传输正在运行（切换下载源时用于给出准确提示）。
    var activeTransferCount: Int { transfers.count }

    /// 切换下载源。切到自定义镜像时校验并规范化地址；失败返回错误文案且不改动当前选择。
    /// 已经开始的传输保持原地址；暂停后继续、或新发起的下载使用新源，最终都以固定 SHA-256 为准。
    @discardableResult
    func setDownloadSource(_ source: LocalModelDownloadSource, mirrorBaseURL: String? = nil) -> String? {
        switch source {
        case .huggingFace:
            downloadSource = .huggingFace
            if let mirrorBaseURL {
                self.mirrorBaseURL = mirrorBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            lastError = nil
            persist()
            return nil
        case .customMirror:
            let raw = mirrorBaseURL ?? self.mirrorBaseURL
            guard let normalized = LocalModelKit.normalizedMirrorBaseURL(raw) else {
                return "镜像地址无效：请填写 https:// 开头的根地址（例如 https://hf-mirror.com），不要带账号、查询参数或片段。"
            }
            self.mirrorBaseURL = normalized.absoluteString
            downloadSource = .customMirror
            lastError = nil
            persist()
            return nil
        }
    }

    // MARK: 下载 / 导入前告知

    /// 下载确认文案：明确网络流量、下载源、本地存储、内存建议与许可
    func disclosure(for spec: LocalModelSpec) -> LocalModelDisclosure {
        let part = rawPartBytes(for: spec)
        let already = min(part, spec.byteCount)
        let remaining = max(0, spec.byteCount - already)
        let free = freeDiskBytes
        let sourceText: String
        switch downloadSource {
        case .huggingFace:
            sourceText = "来源是 Hugging Face 官方直链、固定版本 \(spec.revision.prefix(10))…"
        case .customMirror:
            sourceText = "来源是用户自定义镜像 \(downloadSourceHost)、固定版本 \(spec.revision.prefix(10))…（目录固定的字节数与 SHA-256 不变）"
        }
        var lines: [String] = []
        if remaining > 0 {
            let prefix = already > 0 ? "（将从 \(LocalModelKit.formatBytes(already)) 处断点继续）" : ""
            lines.append("网络流量：约 \(LocalModelKit.formatBytes(remaining))\(prefix)。\(sourceText)；若未连 Wi-Fi，这部分流量会计入蜂窝数据，建议在 Wi-Fi 下下载。")
        } else {
            lines.append("网络流量：不需要。临时文件已下载完整，只做本地 SHA-256 校验后落盘。")
        }
        lines.append("本地存储：约 \(LocalModelKit.formatBytes(spec.byteCount))。先写入同目录的临时 `.part` 文件，校验通过后原子重命名为 \(spec.fileName)，两者不重复占用。")
        lines.append("内存建议：运行期峰值约 \(LocalModelKit.formatBytes(Int64(spec.peakMemoryMB) * 1_000_000))（理论估算：权重 + 上下文 \(spec.contextLength) token 的 KV 缓存 + 运行时开销，并非真机实测），建议设备内存 ≥ \(spec.recommendedDeviceRAMGB) GB。")
        lines.append("校验与保护：无论使用官方直链还是自定义镜像，下载完成后都按目录固定的字节数与 SHA-256 校验；不一致会丢弃临时文件、绝不落盘。已存在的同名模型不会被覆盖。可随时暂停 / 继续 / 取消，已下载的部分会保留以便续传。")
        if let free {
            let enough = free >= remaining + LocalModelKit.diskSafetyMargin
            lines.append("当前可用存储：约 \(LocalModelKit.formatBytes(free))" + (enough ? "，空间充足。" : "，空间不足，请先清理后再下载。"))
        }
        if let warning = memoryWarning(for: spec) {
            lines.append("注意：\(warning)")
        }
        lines.append("许可：\(spec.license)。\(spec.licenseNote)")
        let title = downloadSource == .customMirror
            ? "从自定义镜像下载 \(spec.displayName)？"
            : "下载 \(spec.displayName)？"
        return LocalModelDisclosure(id: "download:\(spec.id)",
                                    kind: .download,
                                    title: title,
                                    networkBytes: remaining,
                                    localBytes: spec.byteCount,
                                    freeSpaceBytes: free,
                                    confirmTitle: "开始下载",
                                    lines: lines)
    }

    /// 导入确认文案：明确本地复制占用，不消耗网络
    func importDisclosure(for url: URL) -> Result<LocalModelDisclosure, LocalModelError> {
        do {
            let candidate = try LocalModelKit.validateImportCandidate(url: url, modelsDirectory: modelsDirectory)
            let free = freeDiskBytes
            var lines: [String] = []
            lines.append("网络流量：不消耗。导入只在本机复制文件，不联网。")
            lines.append("本地存储：约 \(LocalModelKit.formatBytes(candidate.size))。会在 Application Support/LocalModels 里保存一份副本，原文件保持不动（之后可在「文件」App 里自行删除）。")
            lines.append("校验：复制时按 1 MiB 分块流式计算 SHA-256，并检查 GGUF 魔数与文件大小；若内容与市场里的某个模型完全一致，会自动归到该模型下并标记为已校验。")
            lines.append("保护：目标目录已有同名或同内容的文件时不会覆盖，会直接报错并保留原样。")
            if let free {
                lines.append("当前可用存储：约 \(LocalModelKit.formatBytes(free))" + (free >= candidate.size + LocalModelKit.diskSafetyMargin ? "，空间充足。" : "，空间不足。"))
            }
            let disclosure = LocalModelDisclosure(id: "import:\(candidate.fileName)",
                                                  kind: .importFile,
                                                  title: "导入 \(candidate.fileName)？",
                                                  networkBytes: 0,
                                                  localBytes: candidate.size,
                                                  freeSpaceBytes: free,
                                                  confirmTitle: "开始导入",
                                                  lines: lines)
            return .success(disclosure)
        } catch let error as LocalModelError {
            return .failure(error)
        } catch {
            return .failure(.ioFailure(error.localizedDescription))
        }
    }

    // MARK: 下载控制

    /// 开始下载（首次或从断点继续）。空间不足 / 已安装 / 正在传输时直接返回。
    func startDownload(_ spec: LocalModelSpec) {
        guard let index = entries.firstIndex(where: { $0.id == spec.id }) else { return }
        if entries[index].status.isInstalled { return }
        if transfers[spec.id] != nil || queue.contains(spec.id) { return }
        if case .verifying = entries[index].status { return }
        lastError = nil
        if downloadURL(for: spec) == nil {
            let message = "当前下载源地址无效：请在下载源设置里填写 https:// 开头的镜像根地址，或切回 Hugging Face 官方。"
            entries[index].status = .failed(message)
            entries[index].errorMessage = message
            lastError = message
            return
        }

        // 磁盘空间检查（已有断点只算剩余部分 + 余量）
        let existing = rawPartBytes(for: spec)
        let remaining = max(0, spec.byteCount - existing)
        if remaining > 0, let free = freeDiskBytes, free < remaining + LocalModelKit.diskSafetyMargin {
            let message = LocalModelError.insufficientSpace(needed: remaining + LocalModelKit.diskSafetyMargin, available: free).errorDescription ?? "存储空间不足"
            entries[index].status = .failed(message)
            entries[index].errorMessage = message
            lastError = message
            return
        }

        entries[index].errorMessage = nil
        entries[index].totalBytes = spec.byteCount
        entries[index].bytesDone = min(existing, spec.byteCount)
        entries[index].bytesPerSecond = 0
        entries[index].status = .queued
        queue.append(spec.id)
        pump()
    }

    /// 暂停：保留 `.part`，可稍后继续
    func pause(_ id: String) {
        if queue.contains(id) {
            queue.removeAll { $0 == id }
            guard let index = entries.firstIndex(where: { $0.id == id }), let spec = entries[index].spec else { return }
            entries[index].status = .paused
            entries[index].bytesDone = min(rawPartBytes(for: spec), spec.byteCount)
            entries[index].bytesPerSecond = 0
            return
        }
        if let transfer = transfers[id] {
            transfer.pause()
        }
    }

    /// 继续：从断点续传
    func resume(_ id: String) {
        guard let entry = entry(for: id), let spec = entry.spec else { return }
        if case .installed = entry.status { return }
        if transfers[id] != nil || queue.contains(id) { return }
        startDownload(spec)
    }

    /// 取消：停止并删除已下载的临时文件
    func cancel(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if case .verifying = entries[index].status { return } // 校验中不打断（只读文件，很快结束）
        lastError = nil
        queue.removeAll { $0 == id }
        if let transfer = transfers[id] {
            transfer.cancel() // 传输结束时回调 .cancelled，由 handle 收尾并删除 .part
            return
        }
        if let spec = entries[index].spec,
           let finalURL = LocalModelKit.safeChild(named: spec.fileName, in: modelsDirectory) {
            let partURL = LocalModelKit.partURL(for: finalURL)
            if LocalModelKit.isContained(partURL, in: modelsDirectory) {
                try? FileManager.default.removeItem(at: partURL)
            }
        }
        entries[index].status = .available
        entries[index].bytesDone = 0
        entries[index].bytesPerSecond = 0
        entries[index].errorMessage = nil
    }

    /// 失败后重试（有断点则继续，无断点则重新下载）
    func retry(_ id: String) {
        guard let entry = entry(for: id), let spec = entry.spec else { return }
        startDownload(spec)
    }

    /// 删除已安装的模型（含同名断点）。文件只在模型目录内才删除。
    func delete(_ id: String) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if transfers[id] != nil || queue.contains(id) {
            cancel(id)
        }
        let entry = entries[index]
        guard case .installed = entry.status else { return }
        guard let url = LocalModelKit.safeChild(named: entry.fileName, in: modelsDirectory) else {
            throw LocalModelError.pathEscape
        }
        guard LocalModelKit.isContained(url, in: modelsDirectory) else {
            throw LocalModelError.pathEscape
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            // removeItem 删除的是链接本身（若为符号链接），不会动到目录外目标
            try fm.removeItem(at: url)
        }
        try? fm.removeItem(at: LocalModelKit.partURL(for: url))
        records.removeValue(forKey: id)
        if entry.spec != nil {
            entries[index].status = .available
            entries[index].bytesDone = 0
            entries[index].totalBytes = entry.spec?.byteCount ?? 0
            entries[index].bytesPerSecond = 0
            entries[index].installedAt = nil
            entries[index].verified = false
            entries[index].actualSHA256 = nil
            entries[index].errorMessage = nil
        } else {
            entries.remove(at: index)
        }
        persist()
    }

    // MARK: 校验

    /// 重新计算已安装文件的 SHA-256（目录条目同时比对固定值与大小）
    func verifyInstalled(_ id: String) async {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        guard case .installed = entries[index].status else { return }
        guard let url = LocalModelKit.safeChild(named: entries[index].fileName, in: modelsDirectory),
              FileManager.default.fileExists(atPath: url.path) else {
            lastError = LocalModelError.notInstalled(id).errorDescription
            return
        }
        let expected = entries[index].spec?.sha256
            ?? records[id]?.expectedSHA256
            ?? records[id]?.actualSHA256
        entries[index].status = .verifying
        entries[index].bytesPerSecond = 0
        entries[index].errorMessage = nil
        let result: Result<String, Error> = await Task.detached(priority: .utility) { () -> Result<String, Error> in
            do {
                let digest = try LocalModelKit.sha256Hex(of: url)
                return .success(digest)
            } catch {
                return .failure(error)
            }
        }.value
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        switch result {
        case .failure(let error):
            entries[idx].status = .installed(verified: false)
            entries[idx].verified = false
            entries[idx].errorMessage = "校验读取失败：\(error.localizedDescription)"
            lastError = entries[idx].errorMessage
        case .success(let actual):
            let size = LocalModelKit.fileSize(url) ?? 0
            var ok = true
            var message: String?
            if let expected, expected.lowercased() != actual {
                ok = false
                message = LocalModelError.checksumMismatch(expected: expected, actual: actual).errorDescription
            } else if let spec = entries[idx].spec, size != spec.byteCount {
                ok = false
                message = LocalModelError.sizeMismatch(expected: spec.byteCount, actual: size).errorDescription
            }
            entries[idx].status = .installed(verified: ok)
            entries[idx].verified = ok
            entries[idx].actualSHA256 = actual
            entries[idx].errorMessage = ok ? nil : message
            lastError = ok ? nil : message
            if var record = records[id] {
                if record.expectedSHA256 == nil { record.expectedSHA256 = expected ?? record.actualSHA256 }
                record.actualSHA256 = actual
                record.verified = ok
                records[id] = record
                persist()
            }
        }
    }

    // MARK: 导入 GGUF

    /// 导入一个外部 GGUF。调用方需自行持有安全作用域访问
    /// （`url.startAccessingSecurityScopedResource()`，例如来自 `.fileImporter`）。
    /// 返回条目 id；失败抛出 `LocalModelError`，不会留下半成品或覆盖已有文件。
    @discardableResult
    func importModel(from url: URL) async throws -> String {
        let candidate = try LocalModelKit.validateImportCandidate(url: url, modelsDirectory: modelsDirectory)
        let staging = modelsDirectory.appendingPathComponent("\(LocalModelKit.stagingPrefix)\(UUID().uuidString).part", isDirectory: false)
        let total = candidate.size
        isImporting = true
        importBytesDone = 0
        importTotalBytes = total
        // 轮询暂存文件大小刷新进度（不把任何回调/对象传进后台线程，避免并发问题）
        let poller = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self else { return }
                guard self.isImporting else { continue }
                let done = LocalModelKit.fileSize(staging) ?? 0
                self.importBytesDone = min(done, total)
            }
        }
        defer {
            poller.cancel()
            isImporting = false
            importBytesDone = 0
            importTotalBytes = 0
        }
        do {
            let sha: String = try await Task.detached(priority: .utility) { () throws -> String in
                try LocalModelKit.copyAndHash(source: url, destination: staging, total: total)
            }.value
            return try publishImport(staging: staging, candidate: candidate, sha256: sha)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    private func publishImport(staging: URL, candidate: LocalModelKit.ImportCandidate, sha256: String) throws -> String {
        let fm = FileManager.default
        let destination = try LocalModelKit.resolveImportDestination(sha256: sha256,
                                                                     originalName: candidate.fileName,
                                                                     modelsDirectory: modelsDirectory,
                                                                     existingRecords: recordsArray)
        guard let finalURL = LocalModelKit.safeChild(named: destination.fileName, in: modelsDirectory),
              LocalModelKit.isContained(finalURL, in: modelsDirectory) else {
            throw LocalModelError.pathEscape
        }
        do {
            try fm.moveItem(at: staging, to: finalURL)
        } catch {
            if fm.fileExists(atPath: finalURL.path) {
                throw LocalModelError.destinationExists(destination.fileName)
            }
            throw LocalModelError.ioFailure(error.localizedDescription)
        }
        let size = LocalModelKit.fileSize(finalURL) ?? candidate.size
        let record = LocalModelRecord(id: destination.id,
                                      fileName: destination.fileName,
                                      specID: destination.matchedSpec?.id,
                                      displayName: destination.matchedSpec?.displayName ?? candidate.fileName,
                                      byteCount: size,
                                      expectedSHA256: destination.matchedSpec?.sha256 ?? sha256.lowercased(),
                                      actualSHA256: sha256.lowercased(),
                                      verified: true,
                                      isImported: destination.matchedSpec == nil,
                                      sourceURL: "import:\(candidate.fileName)",
                                      installedAt: Date())
        records[destination.id] = record
        upsertEntry(from: record)
        lastError = nil
        persist()
        return destination.id
    }

    private func upsertEntry(from record: LocalModelRecord) {
        if let specID = record.specID, LocalModelCatalog.spec(id: specID) != nil,
           let index = entries.firstIndex(where: { $0.id == record.id }) {
            entries[index].fileName = record.fileName
            entries[index].status = .installed(verified: record.verified)
            entries[index].bytesDone = record.byteCount
            entries[index].totalBytes = record.byteCount
            entries[index].bytesPerSecond = 0
            entries[index].installedAt = record.installedAt
            entries[index].verified = record.verified
            entries[index].actualSHA256 = record.actualSHA256
            entries[index].errorMessage = nil
            return
        }
        let entry = LocalModelEntry(id: record.id,
                                    spec: nil,
                                    fileName: record.fileName,
                                    status: .installed(verified: record.verified),
                                    bytesDone: record.byteCount,
                                    totalBytes: record.byteCount,
                                    bytesPerSecond: 0,
                                    installedAt: record.installedAt,
                                    verified: record.verified,
                                    actualSHA256: record.actualSHA256,
                                    errorMessage: nil)
        entries.insert(entry, at: min(LocalModelCatalog.all.count, entries.count))
    }

    // MARK: 队列与传输

    private func rawPartBytes(for spec: LocalModelSpec) -> Int64 {
        guard let finalURL = LocalModelKit.safeChild(named: spec.fileName, in: modelsDirectory) else { return 0 }
        return max(0, LocalModelKit.fileSize(LocalModelKit.partURL(for: finalURL)) ?? 0)
    }

    private func pump() {
        while transfers.count < maxConcurrentDownloads {
            guard let nextID = queue.first(where: { transfers[$0] == nil && LocalModelCatalog.spec(id: $0) != nil }) else { break }
            queue.removeAll { $0 == nextID }
            guard let spec = LocalModelCatalog.spec(id: nextID) else { continue }
            beginTransfer(spec)
        }
    }

    private func beginTransfer(_ spec: LocalModelSpec) {
        guard let index = entries.firstIndex(where: { $0.id == spec.id }) else { return }
        guard let finalURL = LocalModelKit.safeChild(named: spec.fileName, in: modelsDirectory) else {
            failEntry(spec.id, message: LocalModelError.pathEscape.errorDescription ?? "路径越界")
            return
        }
        let partURL = LocalModelKit.partURL(for: finalURL)
        guard let sourceURL = downloadURL(for: spec) else {
            failEntry(spec.id, message: "当前下载源地址无效：请填写 https:// 开头的镜像根地址，或切回 Hugging Face 官方。")
            return
        }
        var existing = LocalModelKit.fileSize(partURL) ?? 0
        if existing > spec.byteCount {
            // 脏断点，丢弃重来
            try? FileManager.default.removeItem(at: partURL)
            existing = 0
        }
        if existing >= spec.byteCount, spec.byteCount > 0 {
            // 上次已下载完整但校验被中断 → 直接进入校验（仍按目录固定 SHA-256，不信任已有字节）
            entries[index].status = .verifying
            entries[index].bytesDone = existing
            entries[index].bytesPerSecond = 0
            activeSourceURLs[spec.id] = sourceURL
            Task { await self.finishDownload(spec.id, sourceURL: sourceURL) }
            return
        }
        entries[index].status = .downloading
        entries[index].bytesDone = existing
        entries[index].bytesPerSecond = 0
        entries[index].errorMessage = nil
        activeSourceURLs[spec.id] = sourceURL
        let transfer = LocalModelTransfer(sourceURL: sourceURL,
                                          partURL: partURL,
                                          expectedBytes: spec.byteCount,
                                          existingBytes: existing)
        transfer.onEvent = { [weak self] event in
            Task { @MainActor in
                self?.handle(event, for: spec.id)
            }
        }
        transfers[spec.id] = transfer
        transfer.start()
    }

    private func handle(_ event: LocalModelTransfer.Event, for id: String) {
        switch event {
        case .progress(let done, let total, let bps):
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            entries[index].bytesDone = done
            entries[index].totalBytes = max(total, done)
            entries[index].bytesPerSecond = bps
        case .paused(let done):
            transfers.removeValue(forKey: id)
            activeSourceURLs.removeValue(forKey: id)
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            entries[index].status = .paused
            entries[index].bytesDone = done
            entries[index].bytesPerSecond = 0
            pump()
        case .cancelled:
            transfers.removeValue(forKey: id)
            activeSourceURLs.removeValue(forKey: id)
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            entries[index].status = .available
            entries[index].bytesDone = 0
            entries[index].bytesPerSecond = 0
            entries[index].errorMessage = nil
            pump()
        case .failed(let message):
            transfers.removeValue(forKey: id)
            activeSourceURLs.removeValue(forKey: id)
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            let kept = entries[index].spec.map { min(rawPartBytes(for: $0), $0.byteCount) } ?? entries[index].bytesDone
            entries[index].status = .failed(message)
            entries[index].bytesDone = kept
            entries[index].bytesPerSecond = 0
            entries[index].errorMessage = message
            lastError = message
            pump()
        case .completed(let written):
            transfers.removeValue(forKey: id)
            let usedSource = activeSourceURLs.removeValue(forKey: id)
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            entries[index].status = .verifying
            entries[index].bytesDone = written
            entries[index].bytesPerSecond = 0
            Task { await self.finishDownload(id, sourceURL: usedSource) }
        }
    }

    private func failEntry(_ id: String, message: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].status = .failed(message)
        entries[index].bytesPerSecond = 0
        entries[index].errorMessage = message
        lastError = message
    }

    /// 落盘后的校验与发布（后台线程读盘，不阻塞主线程）
    private func finishDownload(_ id: String, sourceURL: URL?) async {
        guard let index = entries.firstIndex(where: { $0.id == id }), let spec = entries[index].spec else { return }
        guard let finalURL = LocalModelKit.safeChild(named: spec.fileName, in: modelsDirectory) else {
            failEntry(id, message: LocalModelError.pathEscape.errorDescription ?? "路径越界")
            return
        }
        let partURL = LocalModelKit.partURL(for: finalURL)
        entries[index].status = .verifying
        let root = modelsDirectory
        let result: Result<String, Error> = await Task.detached(priority: .utility) { () -> Result<String, Error> in
            do {
                let digest = try LocalModelKit.verifyAndPublish(partURL: partURL,
                                                                finalURL: finalURL,
                                                                expectedSize: spec.byteCount,
                                                                expectedSHA256: spec.sha256,
                                                                modelsDirectory: root)
                return .success(digest)
            } catch {
                return .failure(error)
            }
        }.value
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        switch result {
        case .success(let digest):
            let size = LocalModelKit.fileSize(finalURL) ?? spec.byteCount
            let verified = digest.lowercased() == spec.sha256
            let now = Date()
            let usedSource = sourceURL ?? downloadURL(for: spec) ?? spec.downloadURL
            records[id] = LocalModelRecord(id: id,
                                           fileName: spec.fileName,
                                           specID: id,
                                           displayName: spec.displayName,
                                           byteCount: size,
                                           expectedSHA256: spec.sha256,
                                           actualSHA256: digest,
                                           verified: verified,
                                           isImported: false,
                                           sourceURL: usedSource.absoluteString,
                                           installedAt: now)
            entries[idx].status = .installed(verified: verified)
            entries[idx].verified = verified
            entries[idx].actualSHA256 = digest
            entries[idx].installedAt = now
            entries[idx].bytesDone = size
            entries[idx].totalBytes = size
            entries[idx].bytesPerSecond = 0
            entries[idx].errorMessage = nil
            lastError = nil
            persist()
        case .failure(let error):
            let message = (error as? LocalModelError)?.errorDescription ?? error.localizedDescription
            entries[idx].status = .failed(message)
            entries[idx].bytesDone = min(rawPartBytes(for: spec), spec.byteCount)
            entries[idx].bytesPerSecond = 0
            entries[idx].errorMessage = message
            lastError = message
        }
        pump()
    }

    // MARK: 重启恢复

    /// 扫描模型目录与 state.json，重建条目（已安装 / 可续传断点 / 待清理临时文件）
    private func reloadFromDisk() {
        let fm = FileManager.default
        let persisted = loadPersistedState()

        // 恢复用户选择的下载源；旧版 state.json 没有这两个键 → 保持官方源。
        if let storedMirror = persisted.mirrorBaseURL {
            mirrorBaseURL = storedMirror
        }
        if let storedSource = persisted.downloadSource {
            switch storedSource {
            case .huggingFace:
                downloadSource = .huggingFace
            case .customMirror:
                if LocalModelKit.normalizedMirrorBaseURL(mirrorBaseURL) != nil {
                    downloadSource = .customMirror
                } else {
                    downloadSource = .huggingFace
                    lastError = "已保存的自定义镜像地址无效，已回到 Hugging Face 官方源。"
                }
            }
        }

        // 清理上次崩溃残留的导入暂存文件（导入不可续，需重新选文件）
        if let names = try? fm.contentsOfDirectory(atPath: modelsDirectory.path) {
            for name in names where name.hasPrefix(LocalModelKit.stagingPrefix) {
                let url = modelsDirectory.appendingPathComponent(name, isDirectory: false)
                if LocalModelKit.isContained(url, in: modelsDirectory) {
                    try? fm.removeItem(at: url)
                }
            }
        }

        var newRecords: [String: LocalModelRecord] = [:]
        var catalogEntries: [LocalModelEntry] = []

        for spec in LocalModelCatalog.all {
            guard let finalURL = LocalModelKit.safeChild(named: spec.fileName, in: modelsDirectory) else { continue }
            let partURL = LocalModelKit.partURL(for: finalURL)
            let old = persisted.records.first { $0.id == spec.id }
            var entry = LocalModelEntry(id: spec.id,
                                        spec: spec,
                                        fileName: spec.fileName,
                                        status: .available,
                                        bytesDone: 0,
                                        totalBytes: spec.byteCount,
                                        bytesPerSecond: 0,
                                        installedAt: nil,
                                        verified: false,
                                        actualSHA256: nil,
                                        errorMessage: nil)
            if fm.fileExists(atPath: finalURL.path), let size = LocalModelKit.fileSize(finalURL), size > 0 {
                // 已落盘：只有当记录里的校验结果与固定 SHA-256 / 大小都吻合时才算「已校验」
                let verified = old?.verified == true && old?.actualSHA256?.lowercased() == spec.sha256 && size == spec.byteCount
                let stamp = old?.installedAt ?? Date()
                entry.status = .installed(verified: verified)
                entry.bytesDone = size
                entry.totalBytes = size
                entry.installedAt = stamp
                entry.verified = verified
                entry.actualSHA256 = verified ? spec.sha256 : old?.actualSHA256
                catalogEntries.append(entry)
                newRecords[spec.id] = LocalModelRecord(id: spec.id,
                                                       fileName: spec.fileName,
                                                       specID: spec.id,
                                                       displayName: spec.displayName,
                                                       byteCount: size,
                                                       expectedSHA256: spec.sha256,
                                                       actualSHA256: entry.actualSHA256,
                                                       verified: verified,
                                                       isImported: false,
                                                       sourceURL: old?.sourceURL ?? spec.downloadURL.absoluteString,
                                                       installedAt: stamp)
                try? fm.removeItem(at: partURL)
            } else if let partSize = LocalModelKit.fileSize(partURL), partSize > 0 {
                if partSize > spec.byteCount {
                    try? fm.removeItem(at: partURL) // 损坏的断点
                } else {
                    entry.status = .paused
                    entry.bytesDone = partSize
                }
                catalogEntries.append(entry)
            } else {
                catalogEntries.append(entry)
            }
        }

        // 用户导入的 GGUF（不在目录里的）
        var importedEntries: [LocalModelEntry] = []
        for record in persisted.records where record.isImported && record.specID == nil {
            guard !LocalModelCatalog.all.contains(where: { $0.fileName == record.fileName }) else { continue }
            guard let finalURL = LocalModelKit.safeChild(named: record.fileName, in: modelsDirectory),
                  let size = LocalModelKit.fileSize(finalURL), size > 0 else { continue }
            // 导入时记下的 SHA-256 / 大小就是这台机器的校验锚点：
            // 文件在外部被改过（大小变化）就不能再显示「已校验」；旧记录没有 expectedSHA256 时用当时算出的哈希补锚点。
            let sizeOK = record.byteCount <= 0 || size == record.byteCount
            let verified = record.verified && record.actualSHA256 != nil && sizeOK
            var fixed = record
            if fixed.expectedSHA256 == nil { fixed.expectedSHA256 = record.actualSHA256 }
            fixed.byteCount = size
            fixed.verified = verified
            newRecords[record.id] = fixed
            importedEntries.append(LocalModelEntry(id: record.id,
                                                   spec: nil,
                                                   fileName: record.fileName,
                                                   status: .installed(verified: verified),
                                                   bytesDone: size,
                                                   totalBytes: size,
                                                   bytesPerSecond: 0,
                                                   installedAt: record.installedAt,
                                                   verified: verified,
                                                   actualSHA256: record.actualSHA256,
                                                   errorMessage: verified ? nil : (sizeOK ? nil : "文件大小与导入时不一致，请重新校验或重新导入")))
        }
        importedEntries.sort { ($0.installedAt ?? .distantPast) > ($1.installedAt ?? .distantPast) }

        entries = catalogEntries + importedEntries
        records = newRecords
        // 队列只保留仍然存在的条目
        queue.removeAll { id in !entries.contains { $0.id == id } }
        persist()
    }

    private func loadPersistedState() -> LocalModelPersistedState {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(LocalModelPersistedState.self, from: data) else {
            return LocalModelPersistedState()
        }
        return state
    }

    private func persist() {
        let state = LocalModelPersistedState(version: 1,
                                             records: recordsArray.sorted { $0.id < $1.id },
                                             downloadSource: downloadSource,
                                             mirrorBaseURL: mirrorBaseURL.isEmpty ? nil : mirrorBaseURL)
        do {
            try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(state)
            try data.write(to: stateURL, options: [.atomic])
        } catch {
            lastError = "保存安装状态失败：\(error.localizedDescription)"
        }
    }
}
