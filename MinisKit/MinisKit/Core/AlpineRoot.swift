//
//  AlpineRoot.swift
//  MinisKit / Lumo
//
//  内嵌 Alpine aarch64 根文件系统（iSH fakefs 格式）的「受校验首次安装」。
//
//  流程（全部离线、只做文件/数据库 I/O，绝不执行任何 guest 代码）：
//    1. 读 bundle 资源 Resources/Alpine/manifest.json + alpine-rootfs.zip；
//    2. 用钉死的上游 Alpine tarball SHA256 + manifest 校验 zip 的 SHA256 / 大小；
//    3. 自实现的极简 ZIP 读取器解包到临时 staging 目录（只接受
//       alpine-rootfs/ 前缀、普通文件与目录；校验 CRC32 与解压后大小；
//       限制条目数 / 总体积，拒绝加密、符号链接、软链接型条目、路径穿越）；
//    4. 校验解包结果：meta.db（SQLite 头、大小）、/bin/sh、/bin/busybox
//       （AArch64 ELF）、/etc/alpine-release、/etc/passwd root shell、
//       /etc/apk/arch、必需目录，以及解包出的文件数是否等于 manifest 记录；
//    5. 写入 stamp 文件后，用 rename(2) 原子发布到
//       <root>/alpine-rootfs/{data,meta.db}；返回 <root>/alpine-rootfs/data。
//
//  设计约束：
//    - 绝不覆盖已有数据：已有且校验通过的安装直接复用；已有但不完整/不属于
//      本安装器的目录整体改名为 alpine-rootfs.stale-<ts>（只改目录项），
//      永不删除、永不合并写入。
//    - 原子性：解包/校验都在 staging 内完成，失败只清理自己的 staging，
//      正式目录不受影响，可反复重试。
//    - 并发：进程内 NSLock + 跨进程 flock（<root>/.install.lock）串行化；
//      非 MainActor，可安全地从后台线程同步调用。
//    - 返回值符合 iSH mount_root() 的约定：source 必须以 "/data" 结尾
//      （fs/fakefs.c fakefs_mount 会 assert basename=="data"，并从
//      <dirname(source)>/meta.db 打开元数据库）。
//

import Foundation
import Darwin
import Compression
import CryptoKit

// MARK: - 错误

enum AlpineRootError: Error, LocalizedError {
    /// bundle 中缺少 Resources/Alpine 的 manifest 或 zip。
    case resourceMissing(String)
    /// manifest.json 内容非法或与钉死的上游不一致。
    case manifestInvalid(String)
    /// zip 的 SHA256/大小与 manifest 不符。
    case artifactDigestMismatch(String)
    /// ZIP 结构损坏或使用了不支持的格式。
    case archiveUnreadable(String)
    /// ZIP 含不安全/不允许的条目。
    case archiveRejected(String)
    /// 解包失败（磁盘、写入、CRC/大小不符）。
    case unpackFailed(String)
    /// 解包结果未通过语义校验。
    case verificationFailed(String)
    /// 发布安装失败。
    case installFailed(String)
    /// 通用 I/O 失败。
    case ioFailure(String)

    var errorDescription: String? {
        switch self {
        case .resourceMissing(let m): return "Alpine 根文件系统资源缺失：\(m)"
        case .manifestInvalid(let m): return "Alpine manifest 非法：\(m)"
        case .artifactDigestMismatch(let m): return "Alpine 根文件系统校验失败：\(m)"
        case .archiveUnreadable(let m): return "Alpine 根文件系统归档损坏：\(m)"
        case .archiveRejected(let m): return "Alpine 根文件系统归档被拒绝：\(m)"
        case .unpackFailed(let m): return "解包 Alpine 根文件系统失败：\(m)"
        case .verificationFailed(let m): return "Alpine 根文件系统校验未通过：\(m)"
        case .installFailed(let m): return "安装 Alpine 根文件系统失败：\(m)"
        case .ioFailure(let m): return "Alpine 根文件系统 I/O 失败：\(m)"
        }
    }

    /// 是否值得原样重试（临时性错误 true；确定性失败 false —— 后者重试也不会好，
    /// 但调用方仍可无条件重试 prepare()，不会破坏已有状态）。
    var isRetryable: Bool {
        switch self {
        case .unpackFailed, .installFailed, .ioFailure: return true
        case .resourceMissing, .manifestInvalid, .artifactDigestMismatch,
             .archiveUnreadable, .archiveRejected, .verificationFailed: return false
        }
    }
}

// MARK: - AlpineRoot

enum AlpineRoot {

    // MARK: 常量（与 MinisKit/ISHBuild/prepare-rootfs.sh 保持一致）

    /// manifest.json 的结构版本。
    static let manifestSchema = 1
    /// 安装 stamp 文件的结构版本。
    static let stampSchema = 1
    /// bundle 内资源目录名（folder reference：Resources/Alpine）。
    static let resourceDirectoryName = "Alpine"
    static let manifestFileName = "manifest.json"
    static let artifactFileName = "alpine-rootfs.zip"
    /// 安装后的 fakefs 根目录名（其下为 data/ 与 meta.db）。
    static let rootDirectoryName = "alpine-rootfs"
    static let dataDirectoryName = "data"
    static let metaDatabaseName = "meta.db"
    static let stampFileName = ".lumo-alpine-rootfs.json"

    /// 固定上游 Alpine aarch64 minirootfs 的 SHA256（Alpine 3.21.3）。
    /// manifest 里记录的上游 SHA256 必须等于它，否则拒绝安装 —— 这样即使 bundle
    /// 被换成另一份 rootfs，也会因为上游 tarball 身份不符而失败。
    static let pinnedUpstreamSHA256 =
        "ead8a4b37867bd19e7417dd078748e2312c0aea364403d96758d63ea8ff261ea"
    /// 固定上游 iSH commit（仅用于 stamp 记录 / 诊断）。
    static let pinnedISHCommit = "8a61cd5d3a6e226d6a56cfd556123b8658225f69"

    // 解包上限（防止异常/恶意归档耗尽磁盘；合法产物约 425 文件 / 9 MB）。
    private static let maxEntries = 20_000
    private static let maxEntryUncompressed = 128 * 1024 * 1024
    private static let maxTotalUncompressed = 512 * 1024 * 1024
    private static let minBusyboxSize = 100 * 1024
    private static let minMetaDatabaseSize = 512

    /// 进程内串行锁（同一进程内多个后台线程同时首次安装时只解包一次）。
    private static let processLock = NSLock()

    // MARK: 公开接口

    /// 默认安装根目录：Library/Application Support/alpine-rootfs
    /// （不进 iCloud 备份；可由调用方用 `prepare(in:)` 覆盖）。
    static var defaultRootDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent(rootDirectoryName, isDirectory: true)
    }

    /// 准备（首次安装 / 复用）内嵌 Alpine 根文件系统。
    ///
    /// - Returns: 可直接传给 `mount_root(&fakefs, path)` 的目录 URL
    ///   （绝对路径，形如 `.../alpine-rootfs/data`，不以 "/" 结尾）。
    /// - Throws: `AlpineRootError`；失败不会留下半成品，也不会改动已有数据，可重试。
    ///
    /// 线程：同步、阻塞（首次约 0.3-1s），可在任意后台线程调用；不要在主线程调用。
    static func prepare() throws -> URL {
        try prepare(in: defaultRootDirectory)
    }

    /// 与 `prepare()` 相同，但可指定安装根目录（测试 / 多实例用）。
    static func prepare(in rootDirectory: URL) throws -> URL {
        let fm = FileManager.default
        let root = rootDirectory.standardizedFileURL

        processLock.lock()
        defer { processLock.unlock() }

        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: nil)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw AlpineRootError.installFailed("安装根目录不可用：\(root.path)")
            }
            excludeFromBackup(root)

            let lockFD = try acquireFileLock(root.appendingPathComponent(".install.lock"))
            defer {
                _ = flock(lockFD, LOCK_UN)
                close(lockFD)
            }

            // 1) 已有可用安装 -> 直接复用（绝不覆盖用户数据 / 已装的 guest 文件）
            if let dataURL = installedDataURLLocked(in: root) {
                return dataURL
            }

            // 清理上次崩溃遗留的 staging（只动我们自己命名的目录，best-effort）
            removeStaleStaging(in: root)

            // 2) 定位并校验 bundle 资源
            let resources = try locateResources()
            let manifest = try parseManifest(at: resources.manifest)
            guard let zipData = try? Data(contentsOf: resources.artifact, options: .mappedIfSafe) else {
                throw AlpineRootError.ioFailure("读取 \(resources.artifact.lastPathComponent) 失败")
            }
            let digest = sha256Hex(of: zipData)
            guard digest == manifest.artifactSHA256 else {
                throw AlpineRootError.artifactDigestMismatch(
                    "zip sha256 不匹配（manifest \(manifest.artifactSHA256.prefix(16))…，实际 \(digest.prefix(16))…）")
            }
            guard zipData.count == manifest.artifactBytes else {
                throw AlpineRootError.artifactDigestMismatch(
                    "zip 大小不匹配（manifest \(manifest.artifactBytes) 字节，实际 \(zipData.count) 字节）")
            }

            // 3) 解包到 staging（与正式目录同卷，便于 rename 原子发布）
            let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
            do {
                try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                throw AlpineRootError.installFailed("无法创建临时目录：\(error.localizedDescription)")
            }
            defer { try? fm.removeItem(at: staging) }

            let stagedRoot = staging.appendingPathComponent(rootDirectoryName, isDirectory: true)
            let zip = try ZipArchive(data: zipData)
            let stats = try extract(zip: zip, into: stagedRoot)

            // 4) 语义校验
            try validateExtractedRoot(stagedRoot, manifest: manifest, stats: stats)

            // 5) stamp + 原子发布
            try writeStamp(to: stagedRoot, manifest: manifest, stats: stats)
            let finalRoot = root.appendingPathComponent(rootDirectoryName, isDirectory: true)
            if fm.fileExists(atPath: finalRoot.path) {
                // 双检：可能是另一个进程刚装好
                if let dataURL = installedDataURLLocked(in: root) {
                    return dataURL
                }
                // 已有目录但不可用：改名让位，不删除、不合并
                let aside = root.appendingPathComponent(
                    "\(rootDirectoryName).stale-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
                do {
                    try fm.moveItem(at: finalRoot, to: aside)
                } catch {
                    throw AlpineRootError.installFailed(
                        "已有 \(rootDirectoryName) 既不可用又无法改名让位：\(error.localizedDescription)")
                }
                NSLog("[AlpineRoot] moved unusable %@ aside to %@", finalRoot.lastPathComponent, aside.lastPathComponent)
            }
            let rc: Int32 = stagedRoot.path.withCString { (oldPath: UnsafePointer<CChar>) -> Int32 in
                finalRoot.path.withCString { (newPath: UnsafePointer<CChar>) -> Int32 in
                    rename(oldPath, newPath)
                }
            }
            guard rc == 0 else {
                throw AlpineRootError.installFailed("rename 发布失败 errno=\(errno)")
            }
            fsyncDirectory(root)

            let dataURL = finalRoot.appendingPathComponent(dataDirectoryName, isDirectory: true)
            var dataIsDir: ObjCBool = false
            guard fm.fileExists(atPath: dataURL.path, isDirectory: &dataIsDir), dataIsDir.boolValue else {
                throw AlpineRootError.installFailed("发布后未找到 \(dataURL.path)")
            }
            // 防御：iSH fakefs_mount 断言 source 以 "/data" 结尾
            guard dataURL.path.hasSuffix("/\(dataDirectoryName)") else {
                throw AlpineRootError.installFailed("挂载路径不符合 iSH 约定：\(dataURL.path)")
            }
            NSLog("[AlpineRoot] installed alpine-rootfs (%@) at %@", manifest.alpineRelease, finalRoot.path)
            return dataURL
        } catch let error as AlpineRootError {
            NSLog("[AlpineRoot] prepare failed: %@", error.localizedDescription)
            throw error
        } catch {
            let wrapped = AlpineRootError.ioFailure(error.localizedDescription)
            NSLog("[AlpineRoot] prepare failed: %@", wrapped.localizedDescription)
            throw wrapped
        }
    }

    /// 若 rootDirectory 下已有完整安装则返回其 `data` 目录（不创建、不修改任何文件）。
    static func installedDataURL(in rootDirectory: URL) -> URL? {
        let root = rootDirectory.standardizedFileURL
        processLock.lock()
        defer { processLock.unlock() }
        let lockPath = root.appendingPathComponent(".install.lock")
        var lockFD: Int32 = -1
        if FileManager.default.fileExists(atPath: lockPath.path) {
            lockFD = open(lockPath.path, O_RDONLY)
            if lockFD >= 0 { _ = flock(lockFD, LOCK_EX) }
        }
        defer {
            if lockFD >= 0 {
                _ = flock(lockFD, LOCK_UN)
                close(lockFD)
            }
        }
        return installedDataURLLocked(in: root)
    }

    // MARK: 已有安装检测

    /// 调用方已持有 processLock（+ 文件锁）。
    private static func installedDataURLLocked(in root: URL) -> URL? {
        let fm = FileManager.default
        let finalRoot = root.appendingPathComponent(rootDirectoryName, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: finalRoot.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        // stamp：必须是我们写过的完整安装
        let stampURL = finalRoot.appendingPathComponent(stampFileName)
        guard let stampData = try? Data(contentsOf: stampURL),
              let stamp = (try? JSONSerialization.jsonObject(with: stampData)) as? [String: Any],
              (stamp["schema"] as? Int) == stampSchema else {
            return nil
        }
        guard let dataURL = existingDataURL(in: finalRoot, fileManager: fm) else { return nil }
        return dataURL
    }

    /// 轻量结构检查（供复用判定）：data/、meta.db、/bin/sh、/etc/alpine-release 都在。
    private static func existingDataURL(in finalRoot: URL, fileManager fm: FileManager) -> URL? {
        var isDirectory: ObjCBool = false
        let dataURL = finalRoot.appendingPathComponent(dataDirectoryName, isDirectory: true)
        guard fm.fileExists(atPath: dataURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        let metaURL = finalRoot.appendingPathComponent(metaDatabaseName)
        guard let metaAttrs = try? fm.attributesOfItem(atPath: metaURL.path),
              (metaAttrs[.type] as? FileAttributeType) == .typeRegular,
              ((metaAttrs[.size] as? NSNumber)?.intValue ?? 0) >= minMetaDatabaseSize else {
            return nil
        }
        guard fm.fileExists(atPath: dataURL.appendingPathComponent("bin/sh").path) else { return nil }
        guard let releaseData = try? Data(contentsOf: dataURL.appendingPathComponent("etc/alpine-release")),
              !releaseData.isEmpty else {
            return nil
        }
        return dataURL
    }

    private static func removeStaleStaging(in root: URL) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where name.hasPrefix(".staging-") {
            try? fm.removeItem(at: root.appendingPathComponent(name, isDirectory: true))
        }
    }

    private static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try target.setResourceValues(values)
        } catch {
            // best-effort：备份排除失败不影响安装
        }
    }

    private static func acquireFileLock(_ url: URL) throws -> Int32 {
        let fd = open(url.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else {
            throw AlpineRootError.installFailed("无法创建锁文件 \(url.lastPathComponent) errno=\(errno)")
        }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            let code = errno
            close(fd)
            throw AlpineRootError.installFailed("无法获取安装锁 errno=\(code)")
        }
        return fd
    }

    private static func fsyncDirectory(_ url: URL) {
        let fd = open(url.path, O_RDONLY)
        if fd >= 0 {
            _ = fsync(fd)
            close(fd)
        }
    }

    // MARK: bundle 资源定位 / manifest

    private struct ResourceLocation {
        let manifest: URL
        let artifact: URL
    }

    private static func locateResources() throws -> ResourceLocation {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["LUMO_ALPINE_RESOURCE_DIR"], !override.isEmpty {
            candidates.append(URL(fileURLWithPath: override, isDirectory: true))
        }
        if let dir = Bundle.main.url(forResource: resourceDirectoryName, withExtension: nil) {
            candidates.append(dir)
        }
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent(resourceDirectoryName, isDirectory: true))
        }
        if let manifestURL = Bundle.main.url(
            forResource: "manifest", withExtension: "json", subdirectory: resourceDirectoryName) {
            candidates.append(manifestURL.deletingLastPathComponent())
        }
        var tried: [String] = []
        for dir in candidates {
            let manifestURL = dir.appendingPathComponent(manifestFileName)
            let artifactURL = dir.appendingPathComponent(artifactFileName)
            tried.append(dir.path)
            if fm.fileExists(atPath: manifestURL.path) && fm.fileExists(atPath: artifactURL.path) {
                return ResourceLocation(manifest: manifestURL, artifact: artifactURL)
            }
        }
        throw AlpineRootError.resourceMissing(
            "bundle 中未找到 \(resourceDirectoryName)/{\(manifestFileName),\(artifactFileName)}；"
            + "请确认 project.yml 以 folder reference 引入 MinisKit/Resources/\(resourceDirectoryName) "
            + "且 CI 已运行 ISHBuild/prepare-rootfs.sh（已尝试：\(tried.joined(separator: ", "))）")
    }

    private struct RootfsManifest {
        let alpineRelease: String
        let upstreamSHA256: String
        let artifactSHA256: String
        let artifactBytes: Int
        let fileCount: Int
        let ishCommit: String
        let packer: String
    }

    private static func parseManifest(at url: URL) throws -> RootfsManifest {
        guard let raw = try? Data(contentsOf: url) else {
            throw AlpineRootError.manifestInvalid("无法读取 \(manifestFileName)")
        }
        guard let object = try? JSONSerialization.jsonObject(with: raw) else {
            throw AlpineRootError.manifestInvalid("无法解析 \(manifestFileName)（不是合法 JSON）")
        }
        guard let root = object as? [String: Any] else {
            throw AlpineRootError.manifestInvalid("顶层不是对象")
        }
        guard let schema = root["schema"] as? Int, schema == manifestSchema else {
            throw AlpineRootError.manifestInvalid("不支持的 schema（期望 \(manifestSchema)）")
        }
        guard let upstream = root["upstream"] as? [String: Any] else {
            throw AlpineRootError.manifestInvalid("缺少 upstream")
        }
        guard let upstreamSHA = (upstream["sha256"] as? String)?.lowercased() else {
            throw AlpineRootError.manifestInvalid("缺少 upstream.sha256")
        }
        guard upstreamSHA == pinnedUpstreamSHA256 else {
            throw AlpineRootError.manifestInvalid(
                "upstream.sha256 与内置钉定值不一致（manifest \(upstreamSHA.prefix(16))…）")
        }
        guard let artifact = root["artifact"] as? [String: Any] else {
            throw AlpineRootError.manifestInvalid("缺少 artifact")
        }
        guard let artifactFile = artifact["file"] as? String, artifactFile == artifactFileName else {
            throw AlpineRootError.manifestInvalid("artifact.file 必须为 \(artifactFileName)")
        }
        guard let artifactSHA = artifact["sha256"] as? String, isHex(artifactSHA, length: 64) else {
            throw AlpineRootError.manifestInvalid("artifact.sha256 不是 64 位十六进制")
        }
        guard let artifactBytes = artifact["bytes"] as? Int, artifactBytes > 0 else {
            throw AlpineRootError.manifestInvalid("artifact.bytes 非法")
        }
        guard let fileCount = artifact["fileCount"] as? Int, fileCount > 0, fileCount <= maxEntries else {
            throw AlpineRootError.manifestInvalid("artifact.fileCount 非法")
        }
        guard let release = root["alpineRelease"] as? String, isDottedVersion(release) else {
            throw AlpineRootError.manifestInvalid("alpineRelease 非法")
        }
        let ish = root["ish"] as? [String: Any]
        let commit = (ish?["commit"] as? String) ?? ""
        let packer = (root["packer"] as? String) ?? "unknown"
        return RootfsManifest(
            alpineRelease: release,
            upstreamSHA256: upstreamSHA,
            artifactSHA256: artifactSHA.lowercased(),
            artifactBytes: artifactBytes,
            fileCount: fileCount,
            ishCommit: commit.isEmpty ? pinnedISHCommit : commit,
            packer: packer)
    }

    private static func isHex(_ s: String, length: Int) -> Bool {
        guard s.count == length else { return false }
        for ch in s.unicodeScalars {
            switch ch {
            case "0"..."9", "a"..."f", "A"..."F": continue
            default: return false
            }
        }
        return true
    }

    private static func isDottedVersion(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        for p in parts {
            guard !p.isEmpty, p.count <= 4, p.allSatisfy({ $0.isNumber }) else { return false }
        }
        return true
    }

    private static func sha256Hex(of data: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: data)
        let digest = hasher.finalize()
        var out = ""
        out.reserveCapacity(digest.count * 2)
        for byte in digest {
            out += String(format: "%02x", byte)
        }
        return out
    }

    // MARK: 解包

    private struct ExtractStats {
        var entries = 0          // zip 中的全部条目（含目录）
        var directories = 0
        var payloadFiles = 0     // data/ 下的文件（含伪符号链接），不含 meta.db
        var payloadBytes = 0
        var metaDatabaseBytes = 0
    }

    private static func extract(zip: ZipArchive, into stagedRoot: URL) throws -> ExtractStats {
        let fm = FileManager.default
        var stats = ExtractStats()
        guard zip.entries.count <= maxEntries else {
            throw AlpineRootError.archiveRejected("条目过多（\(zip.entries.count) > \(maxEntries)）")
        }
        do {
            try fm.createDirectory(at: stagedRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        } catch {
            throw AlpineRootError.unpackFailed("无法创建 staging 根目录：\(error.localizedDescription)")
        }
        var totalUncompressed = 0
        for entry in zip.entries {
            stats.entries += 1
            if entry.isDirectory {
                let dirURL = try targetURL(for: entry, in: stagedRoot)
                do {
                    try fm.createDirectory(at: dirURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
                } catch {
                    throw AlpineRootError.unpackFailed("创建目录 \(entry.relativePath) 失败：\(error.localizedDescription)")
                }
                stats.directories += 1
                continue
            }
            guard !entry.relativePath.isEmpty else {
                throw AlpineRootError.archiveRejected("条目不是目录却占用了根名：\(entry.name)")
            }
            guard entry.uncompressedSize >= 0, entry.uncompressedSize <= maxEntryUncompressed else {
                throw AlpineRootError.archiveRejected("条目 \(entry.name) 体积异常（\(entry.uncompressedSize) 字节）")
            }
            totalUncompressed += entry.uncompressedSize
            guard totalUncompressed <= maxTotalUncompressed else {
                throw AlpineRootError.archiveRejected("解压总量超过上限")
            }
            let payload = try zip.payload(for: entry)
            guard payload.count == entry.uncompressedSize else {
                throw AlpineRootError.unpackFailed(
                    "条目 \(entry.name) 解压后大小不符（期望 \(entry.uncompressedSize)，实际 \(payload.count)）")
            }
            guard crc32(payload) == entry.crc32 else {
                throw AlpineRootError.unpackFailed("条目 \(entry.name) CRC32 校验失败")
            }
            let fileURL = try targetURL(for: entry, in: stagedRoot)
            let parent = fileURL.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
                try payload.write(to: fileURL, options: [])
                try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
            } catch {
                throw AlpineRootError.unpackFailed("写入 \(entry.relativePath) 失败：\(error.localizedDescription)")
            }
            if entry.relativePath == metaDatabaseName {
                stats.metaDatabaseBytes = payload.count
            } else {
                stats.payloadFiles += 1
                stats.payloadBytes += payload.count
            }
        }
        return stats
    }

    private static func targetURL(for entry: AlpineZipEntry, in stagedRoot: URL) throws -> URL {
        var url = stagedRoot
        for component in entry.components {
            url.appendPathComponent(component)
        }
        // 纵深防御：解析后的路径必须仍在 stagedRoot 内
        let prefix = stagedRoot.standardizedFileURL.path
        let full = url.standardizedFileURL.path
        guard full == prefix || full.hasPrefix(prefix + "/") else {
            throw AlpineRootError.archiveRejected("条目逃出 staging：\(entry.name)")
        }
        return url
    }

    // MARK: 语义校验

    private static func validateExtractedRoot(_ stagedRoot: URL, manifest: RootfsManifest, stats: ExtractStats) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: stagedRoot.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw AlpineRootError.verificationFailed("解包后缺少 \(rootDirectoryName)/ 目录")
        }
        let dataRoot = stagedRoot.appendingPathComponent(dataDirectoryName, isDirectory: true)
        guard fm.fileExists(atPath: dataRoot.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw AlpineRootError.verificationFailed("解包后缺少 \(dataDirectoryName)/ 目录")
        }

        // meta.db：不存在 -wal/-shm 旁路文件；SQLite 头正确；大小合理
        let metaURL = stagedRoot.appendingPathComponent(metaDatabaseName)
        for suffix in ["-wal", "-shm", "-journal"] {
            if fm.fileExists(atPath: metaURL.path + suffix) {
                throw AlpineRootError.verificationFailed("meta.db 带有 \(suffix) 旁路文件")
            }
        }
        let metaAttrs = try fileAttributes(metaURL, what: "meta.db")
        guard metaAttrs.size >= minMetaDatabaseSize else {
            throw AlpineRootError.verificationFailed("meta.db 过小（\(metaAttrs.size) 字节）")
        }
        let metaMagic = Array("SQLite format 3".utf8) + [0]
        let metaHeader = try readPrefix(of: metaURL, count: 16)
        guard Array(metaHeader) == metaMagic else {
            throw AlpineRootError.verificationFailed("meta.db 不是合法的 SQLite 数据库")
        }

        // /bin/sh：伪符号链接（内容为 "/bin/busybox"）或真实 ELF
        let shURL = dataRoot.appendingPathComponent("bin/sh")
        let shData = try readPrefix(of: shURL, count: 4096)
        guard !shData.isEmpty else {
            throw AlpineRootError.verificationFailed("/bin/sh 为空")
        }
        if shData.count >= 4 && Array(shData.prefix(4)) == [0x7F, 0x45, 0x4C, 0x46] {
            guard shData.count >= 20, Array(shData)[18] == 0xB7, Array(shData)[4] == 2 else {
                throw AlpineRootError.verificationFailed("/bin/sh 不是 AArch64 ELF")
            }
        } else {
            let target = String(decoding: shData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard target == "/bin/busybox" || target == "busybox" else {
                throw AlpineRootError.verificationFailed("/bin/sh 指向意外目标：\(target.prefix(64))")
            }
        }

        // /bin/busybox：AArch64 ELF，大小合理
        let busyboxURL = dataRoot.appendingPathComponent("bin/busybox")
        let busyboxAttrs = try fileAttributes(busyboxURL, what: "bin/busybox")
        guard busyboxAttrs.size >= minBusyboxSize else {
            throw AlpineRootError.verificationFailed("/bin/busybox 疑似被截断（\(busyboxAttrs.size) 字节）")
        }
        let elfHeader = try readPrefix(of: busyboxURL, count: 20)
        guard elfHeader.count == 20,
              Array(elfHeader.prefix(4)) == [0x7F, 0x45, 0x4C, 0x46],
              Array(elfHeader)[4] == 2, Array(elfHeader)[5] == 1,
              Array(elfHeader)[18] == 0xB7, Array(elfHeader)[19] == 0x00 else {
            throw AlpineRootError.verificationFailed("/bin/busybox 不是 64 位小端 AArch64 ELF")
        }

        // /etc/alpine-release == manifest.alpineRelease
        let releaseURL = dataRoot.appendingPathComponent("etc/alpine-release")
        guard let releaseData = try? Data(contentsOf: releaseURL) else {
            throw AlpineRootError.verificationFailed("缺少 /etc/alpine-release")
        }
        let release = String(decoding: releaseData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard release == manifest.alpineRelease, isDottedVersion(release) else {
            throw AlpineRootError.verificationFailed(
                "/etc/alpine-release（\(release)）与 manifest（\(manifest.alpineRelease)）不一致")
        }

        // /usr/lib/os-release 交叉校验
        let osReleaseURL = dataRoot.appendingPathComponent("usr/lib/os-release")
        guard let osReleaseData = try? Data(contentsOf: osReleaseURL) else {
            throw AlpineRootError.verificationFailed("缺少 /usr/lib/os-release")
        }
        let osRelease = String(decoding: osReleaseData, as: UTF8.self)
        guard osRelease.contains("VERSION_ID=\(manifest.alpineRelease)") else {
            throw AlpineRootError.verificationFailed("/usr/lib/os-release 未报告 VERSION_ID=\(manifest.alpineRelease)")
        }

        // /etc/passwd：root shell == /bin/sh
        let passwdURL = dataRoot.appendingPathComponent("etc/passwd")
        guard let passwdData = try? Data(contentsOf: passwdURL) else {
            throw AlpineRootError.verificationFailed("缺少 /etc/passwd")
        }
        let passwd = String(decoding: passwdData, as: UTF8.self)
        let rootLine = passwd.split(separator: "\n", omittingEmptySubsequences: true)
            .first(where: { $0.hasPrefix("root:") })
        guard let rootFields = rootLine?.split(separator: ":", omittingEmptySubsequences: false),
              rootFields.count >= 7, rootFields[6] == "/bin/sh" else {
            throw AlpineRootError.verificationFailed("/etc/passwd 中 root 的 shell 不是 /bin/sh")
        }

        // /etc/apk/arch（存在时必须为 aarch64）
        let archURL = dataRoot.appendingPathComponent("etc/apk/arch")
        if fm.fileExists(atPath: archURL.path) {
            let arch = (String(decoding: (try? Data(contentsOf: archURL)) ?? Data(), as: UTF8.self))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard arch == "aarch64" else {
                throw AlpineRootError.verificationFailed("/etc/apk/arch=\(arch)，期望 aarch64")
            }
        }

        // 必需目录
        for rel in ["dev", "proc", "sys", "tmp", "run", "root", "home", "var", "bin", "etc", "usr"] {
            let url = dataRoot.appendingPathComponent(rel, isDirectory: true)
            var dirFlag: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &dirFlag), dirFlag.boolValue else {
                throw AlpineRootError.verificationFailed("缺少必需目录 /\(rel)")
            }
        }

        // 载荷文件数必须等于 manifest 记录（把 zip 与 manifest 绑死）
        guard stats.payloadFiles == manifest.fileCount else {
            throw AlpineRootError.verificationFailed(
                "解包出 \(stats.payloadFiles) 个文件，manifest 记录 \(manifest.fileCount) 个")
        }
        guard stats.metaDatabaseBytes > 0 else {
            throw AlpineRootError.verificationFailed("zip 内未解出 meta.db")
        }
    }

    private struct FileAttributes {
        let size: Int
    }

    private static func fileAttributes(_ url: URL, what: String) throws -> FileAttributes {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw AlpineRootError.verificationFailed("缺少 \(what)")
        }
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else {
            throw AlpineRootError.verificationFailed("无法读取 \(what) 的属性")
        }
        guard (attrs[.type] as? FileAttributeType) == .typeRegular else {
            throw AlpineRootError.verificationFailed("\(what) 不是普通文件")
        }
        return FileAttributes(size: (attrs[.size] as? NSNumber)?.intValue ?? 0)
    }

    private static func readPrefix(of url: URL, count: Int) throws -> Data {
        guard let handle = FileHandle(forReadingAtPath: url.path) else {
            throw AlpineRootError.verificationFailed("无法打开 \(url.lastPathComponent)")
        }
        defer { try? handle.close() }
        do {
            let data = try handle.read(upToCount: count) ?? Data()
            return data
        } catch {
            throw AlpineRootError.verificationFailed("读取 \(url.lastPathComponent) 失败：\(error.localizedDescription)")
        }
    }

    // MARK: stamp

    private static func writeStamp(to stagedRoot: URL, manifest: RootfsManifest, stats: ExtractStats) throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let stamp: [String: Any] = [
            "schema": stampSchema,
            "installedAt": formatter.string(from: Date()),
            "alpineRelease": manifest.alpineRelease,
            "upstreamSHA256": manifest.upstreamSHA256,
            "artifactSHA256": manifest.artifactSHA256,
            "artifactBytes": manifest.artifactBytes,
            "fileCount": manifest.fileCount,
            "payloadBytes": stats.payloadBytes,
            "metaDatabaseBytes": stats.metaDatabaseBytes,
            "packer": manifest.packer,
            "ishCommit": manifest.ishCommit,
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: stamp, options: [.sortedKeys, .prettyPrinted])
            try data.write(to: stagedRoot.appendingPathComponent(stampFileName))
        } catch {
            throw AlpineRootError.installFailed("写入安装 stamp 失败：\(error.localizedDescription)")
        }
    }

    // MARK: CRC32

    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            table[i] = c
        }
        return table
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        let table = crcTable
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for byte in buffer {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - 极简 ZIP 读取器（仅 stored / deflate，仅供本安装器使用）

private struct AlpineZipEntry {
    let name: String
    /// 相对于 "alpine-rootfs/" 的路径组件（目录条目可以为空数组）。
    let components: [String]
    let relativePath: String
    let isDirectory: Bool
    let method: UInt16
    let crc32: UInt32
    let compressedSize: Int
    let uncompressedSize: Int
    let localHeaderOffset: Int
}

private struct ZipArchive {
    let data: Data
    let entries: [AlpineZipEntry]

    private static let topLevelDirectory = "alpine-rootfs"
    private static let eocdSignature: UInt32 = 0x0605_4B50
    private static let centralSignature: UInt32 = 0x0201_4B50
    private static let localSignature: UInt32 = 0x0403_4B50

    init(data: Data) throws {
        self.data = data
        self.entries = try ZipArchive.parse(data)
    }

    // MARK: 字节读取

    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        let base = data.startIndex
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        return UInt16(data[base + offset]) | (UInt16(data[base + offset + 1]) << 8)
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        let base = data.startIndex
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return UInt32(data[base + offset])
            | (UInt32(data[base + offset + 1]) << 8)
            | (UInt32(data[base + offset + 2]) << 16)
            | (UInt32(data[base + offset + 3]) << 24)
    }

    private static func slice(_ data: Data, _ offset: Int, _ length: Int) -> Data {
        let base = data.startIndex
        guard offset >= 0, length >= 0, offset + length <= data.count else { return Data() }
        return data.subdata(in: (base + offset)..<(base + offset + length))
    }

    // MARK: 解析

    private static func parse(_ data: Data) throws -> [AlpineZipEntry] {
        let total = data.count
        guard total >= 22 else {
            throw AlpineRootError.archiveUnreadable("zip 文件过小（\(total) 字节）")
        }
        // 1) 从尾部回扫 EOCD
        var eocd = -1
        let lowest = max(0, total - 22 - 65_535)
        var probe = total - 22
        while probe >= lowest {
            if u32(data, probe) == eocdSignature {
                eocd = probe
                break
            }
            probe -= 1
        }
        guard eocd >= 0 else {
            throw AlpineRootError.archiveUnreadable("找不到 EOCD（不是 zip 或文件被截断）")
        }
        let diskNumber = u16(data, eocd + 4)
        let centralDisk = u16(data, eocd + 6)
        let entryCount = Int(u16(data, eocd + 10))
        let centralSize = Int(u32(data, eocd + 12))
        let centralOffset = Int(u32(data, eocd + 16))
        guard diskNumber == 0, centralDisk == 0 else {
            throw AlpineRootError.archiveUnreadable("不支持分卷 zip")
        }
        guard entryCount != 0xFFFF, centralOffset != 0xFFFF_FFFF, centralSize != 0xFFFF_FFFF else {
            throw AlpineRootError.archiveUnreadable("不支持 zip64")
        }
        guard centralOffset >= 0, centralSize >= 0, centralOffset + centralSize <= total else {
            throw AlpineRootError.archiveUnreadable("中央目录越界")
        }
        guard entryCount > 0 else {
            throw AlpineRootError.archiveUnreadable("zip 为空")
        }

        var entries: [AlpineZipEntry] = []
        entries.reserveCapacity(entryCount)
        var seen = Set<String>()
        var p = centralOffset
        for index in 0..<entryCount {
            guard p + 46 <= total, u32(data, p) == centralSignature else {
                throw AlpineRootError.archiveUnreadable("中央目录项 #\(index) 损坏")
            }
            let flags = u16(data, p + 8)
            let method = u16(data, p + 10)
            let crc = u32(data, p + 16)
            let compressed = Int(u32(data, p + 20))
            let uncompressed = Int(u32(data, p + 24))
            let nameLength = Int(u16(data, p + 28))
            let extraLength = Int(u16(data, p + 30))
            let commentLength = Int(u16(data, p + 32))
            let externalAttrs = u32(data, p + 38)
            let localOffset = Int(u32(data, p + 42))
            guard p + 46 + nameLength <= total else {
                throw AlpineRootError.archiveUnreadable("中央目录项 #\(index) 文件名越界")
            }
            let nameData = slice(data, p + 46, nameLength)
            guard let name = String(data: nameData, encoding: .utf8), !name.isEmpty else {
                throw AlpineRootError.archiveUnreadable("中央目录项 #\(index) 文件名不是 UTF-8")
            }
            p += 46 + nameLength + extraLength + commentLength

            if flags & 0x0001 != 0 {
                throw AlpineRootError.archiveRejected("条目已加密：\(name)")
            }
            if method != 0 && method != 8 {
                throw AlpineRootError.archiveRejected("条目 \(name) 使用了不支持的压缩方式 \(method)")
            }
            let unixMode = (externalAttrs >> 16) & 0xF000
            if unixMode != 0 && unixMode != 0x4000 && unixMode != 0x8000 {
                throw AlpineRootError.archiveRejected(
                    "条目 \(name) 不是普通文件/目录（unix mode 0\(String(unixMode, radix: 8))）")
            }
            let isDirectory = name.hasSuffix("/") || unixMode == 0x4000
            if name.hasPrefix("/") || name.contains("\\") || name.contains("\0") {
                throw AlpineRootError.archiveRejected("条目名非法：\(name)")
            }
            var rawComponents = name.split(separator: "/", omittingEmptySubsequences: false).map { String($0) }
            if isDirectory, rawComponents.last == "" {
                rawComponents.removeLast()
            }
            guard let first = rawComponents.first, first == topLevelDirectory else {
                throw AlpineRootError.archiveRejected("条目不在 \(topLevelDirectory)/ 下：\(name)")
            }
            for comp in rawComponents.dropFirst() {
                if comp.isEmpty || comp == "." || comp == ".." {
                    throw AlpineRootError.archiveRejected("条目路径不安全：\(name)")
                }
            }
            let relative = Array(rawComponents.dropFirst())
            if !isDirectory, relative.isEmpty {
                throw AlpineRootError.archiveRejected("非法条目：\(name)")
            }
            if isDirectory, relative.isEmpty {
                // "alpine-rootfs/" 自身
                guard !seen.contains(name) else {
                    throw AlpineRootError.archiveRejected("重复条目：\(name)")
                }
                seen.insert(name)
                entries.append(AlpineZipEntry(
                    name: name, components: [], relativePath: "", isDirectory: true,
                    method: method, crc32: crc, compressedSize: compressed,
                    uncompressedSize: uncompressed, localHeaderOffset: localOffset))
                continue
            }
            guard !seen.contains(name) else {
                throw AlpineRootError.archiveRejected("重复条目：\(name)")
            }
            seen.insert(name)
            entries.append(AlpineZipEntry(
                name: name, components: relative, relativePath: relative.joined(separator: "/"),
                isDirectory: isDirectory, method: method, crc32: crc,
                compressedSize: compressed, uncompressedSize: uncompressed,
                localHeaderOffset: localOffset))
        }
        return entries
    }

    // MARK: 取载荷

    func payload(for entry: AlpineZipEntry) throws -> Data {
        let data = self.data
        let total = data.count
        let lh = entry.localHeaderOffset
        guard lh >= 0, lh + 30 <= total, ZipArchive.u32(data, lh) == ZipArchive.localSignature else {
            throw AlpineRootError.archiveUnreadable("本地头损坏：\(entry.name)")
        }
        let nameLength = Int(ZipArchive.u16(data, lh + 26))
        let extraLength = Int(ZipArchive.u16(data, lh + 28))
        let localName = ZipArchive.slice(data, lh + 30, nameLength)
        guard localName == Data(entry.name.utf8) else {
            throw AlpineRootError.archiveUnreadable("本地头文件名与中央目录不一致：\(entry.name)")
        }
        let start = lh + 30 + nameLength + extraLength
        guard entry.compressedSize >= 0, start >= 0, start + entry.compressedSize <= total else {
            throw AlpineRootError.archiveUnreadable("条目数据越界：\(entry.name)")
        }
        let compressed = ZipArchive.slice(data, start, entry.compressedSize)
        switch entry.method {
        case 0:
            return compressed
        case 8:
            guard let inflated = ZipArchive.inflate(compressed, expectedSize: entry.uncompressedSize) else {
                throw AlpineRootError.unpackFailed("inflate 失败：\(entry.name)")
            }
            return inflated
        default:
            throw AlpineRootError.archiveRejected("不支持的压缩方式 \(entry.method)：\(entry.name)")
        }
    }

    private static func inflate(_ input: Data, expectedSize: Int) -> Data? {
        if expectedSize == 0 { return Data() }
        guard expectedSize > 0, !input.isEmpty else { return nil }
        var output = Data(count: expectedSize)
        let written = output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return input.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let srcBase = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase, expectedSize, srcBase, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { return nil }
        return output
    }
}
