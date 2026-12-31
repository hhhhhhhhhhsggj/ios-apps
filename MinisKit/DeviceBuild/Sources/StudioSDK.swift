// SPDX-License-Identifier: AGPL-3.0-or-later
// Offline-only Lumo coordinator for Appwright's indexed, verified streaming decoders.
import Foundation
import CryptoKit
import Compression

struct StudioFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum StudioSDK {
    static let version = "27.2"
    static let pin = AWSDKCatalog.pin(sdkName:"iphoneos", version:version)!
    static let fm = FileManager.default
    static var root: URL { fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("LumoStudio/SDK",isDirectory:true) }
    static var cache: URL { fm.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("LumoStudio/6.4.2-27B52",isDirectory:true) }
    static var area: AWStagingArea { AWStagingArea(sdkRoot:root,sdkName:pin.sdkName,sdkVersion:version,fileSystem:AWLocalFileSystem()) }
    static var resources: URL { Bundle.main.bundleURL.appendingPathComponent("StudioResourceDir",isDirectory:true) }
    static var installed: Bool {
        guard let m = try? area.installedManifest(), m.indexSHA256 == pin.indexSHA256, m.sdkVersion == version, m.files == 6614 else { return false }
        return ["SDKSettings.json","usr/lib/libSystem.tbd","System/Library/Frameworks/SwiftUI.framework/SwiftUI.tbd"].allSatisfy { fm.fileExists(atPath:area.installURL.appendingPathComponent($0).path) }
    }
    static var hasRuntime: Bool {
        ["clang/include/stddef.h","runtime.deflate","runtime.sha256"].allSatisfy { fm.fileExists(atPath:resources.appendingPathComponent($0).path) }
    }
    static func sha(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x", $0) }.joined() }
    static func runtime() throws -> URL {
        guard hasRuntime else { throw StudioFailure("缺少 Clang 运行库或内置头文件，请核对 Studio 构建配置。") }
        try fm.createDirectory(at:cache,withIntermediateDirectories:true)
        let file = cache.appendingPathComponent("libclang_rt.ios.a")
        let expected = try String(contentsOf:resources.appendingPathComponent("runtime.sha256"),encoding:.utf8)
        if let saved = try? Data(contentsOf:file), sha(saved) == expected { return file }
        let compressed = try Data(contentsOf:resources.appendingPathComponent("runtime.deflate"))
        let decoder = try AWXZDecoder(algorithm:COMPRESSION_ZLIB)
        var archive = Data()
        func append(_ bytes: UnsafeRawBufferPointer) throws {
            guard archive.count + bytes.count <= 16 * 1024 * 1024 else { throw StudioFailure("运行库大小异常") }
            archive.append(contentsOf:bytes)
        }
        try compressed.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in try decoder.feed(bytes,emit:append) }
        try decoder.finish(emit:append)
        guard archive.starts(with:Data("!<arch>\n".utf8)), sha(archive) == expected else { throw StudioFailure("内置运行库校验失败") }
        try archive.write(to:file,options:.atomic)
        return file
    }

    /// No login, cookies, or remote sources. Only an explicitly picked archive.
    static func install(from archive: URL, progress: @Sendable (Double) -> Void) async throws {
        let access = archive.startAccessingSecurityScopedResource()
        defer { if access { archive.stopAccessingSecurityScopedResource() } }
        guard let url = Bundle.main.url(forResource:pin.resourceName,withExtension:"json") else { throw StudioFailure("Studio 版本未带 SDK 索引。") }
        let index = try await AWSDKIndexLoader(bundled:AWFileIndexSource(url:url),remote:nil,pin:pin).load()
        var folder = root
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        var metadata = URLResourceValues(); metadata.isExcludedFromBackup = true
        try folder.setResourceValues(metadata)
        let free = try folder.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let free, free < Int64(index.totals.installedBytes + 128 * 1024 * 1024) { throw StudioFailure("安装 SDK 需要至少 300 MB 可用空间。") }
        let stage = area
        try stage.discard()
        defer { try? stage.discard() }
        let writer = try AWStagingEntryWriter(root:stage.prepare())
        try writer.createDirectoriesAndSymlinks(index.entries)
        switch archive.pathExtension.lowercased() {
        case "zip":
            let zip = try AWZipReader(url:archive, limits:.init(index:index))
            var bytes = 0
            _ = try AWSliceZipImporter(index:index).run(zip,into:writer) { count in
                bytes += count; progress(min(0.99,Double(bytes)/Double(index.totals.installedBytes)))
            }
        case "xip":
            try importXIP(archive,index:index,writer:writer,progress:progress)
        default: throw StudioFailure("请选择 Xcode 27.2 的原始 .xip 或对应索引制作的 SDK 切片 ZIP。")
        }
        try Task.checkCancellation()
        guard index.files.count == index.totals.files else { throw StudioFailure("SDK 索引文件数量异常") }
        try stage.commit(AWSDKManifest(sdkName:index.sdkName,sdkVersion:version,indexSHA256:pin.indexSHA256,files:index.totals.files,installedBytes:index.totals.installedBytes))
        try? stage.emptyTrash()
        guard installed else { throw StudioFailure("SDK 安装后验证失败。") }
        progress(1)
    }

    private static func importXIP(_ file:URL,index:AWSDKIndex,writer:AWStagingEntryWriter,progress:@Sendable (Double) -> Void) throws {
        let fh = try FileHandle(forReadingFrom:file)
        defer { try? fh.close() }
        guard try fh.seekToEnd() == UInt64(index.xip.size) else { throw StudioFailure("文件与 Xcode 27.2 (27B52) 的 XIP 大小不匹配，请从 Apple 下载匹配版本。") }
        var completed = 0, files = 0
        let runs = index.runs
        let transfer = runs.reduce(0) { $0 + $1.byteRange.count }
        for run in runs {
            let decoder = AWPBZXRunDecoder(chunks:run.chunks)
            let extractor = AWCPIOExtractor(index:index,files:run.files,sink:writer)
            do {
                try fh.seek(toOffset:UInt64(run.byteRange.lowerBound))
                var remaining = run.byteRange.count
                while remaining > 0 {
                    try Task.checkCancellation()
                    guard let part = try fh.read(upToCount:min(remaining,256 * 1024)), !part.isEmpty else { throw StudioFailure("XIP 未完整下载。") }
                    try part.withUnsafeBytes { (buffer:UnsafeRawBufferPointer) in
                        try decoder.feed(buffer) { event in
                            if case let .data(offset,bytes) = event { try extractor.consume(offset:offset,bytes:bytes) }
                        }
                    }
                    completed += part.count; remaining -= part.count
                    progress(min(0.99,Double(completed)/Double(max(1,transfer))))
                }
                try decoder.finish(); try extractor.finish(); files += run.files.count
            } catch { extractor.abort(); throw error }
        }
        guard files == index.totals.files else { throw StudioFailure("SDK 文件不齐，未替换已安装的版本。") }
    }
}
