// SPDX-License-Identifier: AGPL-3.0-or-later
// Adapted from Appwright BuildArgs / Runner, Blackpaw Studio 2026.
// Lumo: one non-executed iPhone app target, no package plugins or injected linker flags.
import Foundation
import ToolchainKit

struct StudioProduct: Sendable {
    let message: String
    let ipa: URL?
}

enum StudioCompiler {
    typealias Report = @Sendable (String) -> Void
    static let executable = "LumoApp"
    static let prefix = "Payload/LumoApp.app/"
    static let fm = FileManager.default
    static var exports: URL { fm.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("StudioExports",isDirectory:true) }
    static func run(_ project:StudioProject, name:String, id:String, checkOnly:Bool, report:Report) throws -> StudioProduct {
        try StudioProject.checkIdentifier(id,name:name)
        guard StudioSDK.installed else { throw StudioFailure("请先导入匹配的 iOS SDK。") }
        guard otc_link_can_run_again() != 0 else { throw StudioFailure("链接器上次异常结束，请重新启动 Lumo 后再试。") }
        let scratch = StudioSDK.cache.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let moduleCache = StudioSDK.cache.appendingPathComponent("Modules",isDirectory:true)
        try fm.createDirectory(at:scratch,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:scratch) }
        try fm.createDirectory(at:moduleCache,withIntermediateDirectories:true)
        let sdk = StudioSDK.area.installURL.path
        let object = scratch.appendingPathComponent("LumoApp.o")
        let binary = scratch.appendingPathComponent(executable)
        let log = scratch.appendingPathComponent("compile.log")
        let target = ProcessInfo.processInfo.operatingSystemVersion
        let minOS = target.majorVersion >= 28 ? StudioSDK.version : "\(target.majorVersion).\(target.majorVersion == 27 ? min(2,target.minorVersion) : target.minorVersion)"
        var paths = [String]()
        for item in project.sources {
            try Task.checkCancellation()
            let url = scratch.appendingPathComponent("Sources").appendingPathComponent(item.relative)
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try item.bytes.write(to:url,options:.withoutOverwriting)
            paths.append(url.path)
        }
        let parse = paths.contains { $0.hasSuffix("/main.swift") } ? [] : ["-parse-as-library"]
        var frontend = [checkOnly ? "-typecheck" : "-c"] + paths
        frontend += ["-target","arm64-apple-ios" + minOS,"-sdk",sdk,"-resource-dir",StudioSDK.resources.path,
                     "-module-name",executable,"-Onone","-swift-version","5","-module-cache-path",moduleCache.path,
                     "-diagnostic-style","llvm","-no-color-diagnostics","-enable-cross-import-overlays"]
        frontend += parse
        if !checkOnly { frontend += ["-o",object.path] }
        report(checkOnly ? "Swift 类型检查" : "Swift → ARM64 目标文件")
        try Task.checkCancellation()
        try invoke(frontend,link:false,log:log)
        try Task.checkCancellation()
        if checkOnly { return StudioProduct(message:"Swift 类型检查通过，未生成 IPA。",ipa:nil) }
        guard fm.fileExists(atPath:object.path) else { throw StudioFailure("编译器没有生成目标文件。") }
        report("ld64.lld → iPhone 可执行文件")
        let runtime = try StudioSDK.runtime()
        let link = ["-arch","arm64","-platform_version","ios",minOS,StudioSDK.version,
                    "-syslibroot",sdk,"-L" + sdk + "/usr/lib/swift","-rpath","/usr/lib/swift",object.path,
                    "-lSystem",runtime.path,"-fixup_chains","-headerpad_max_install_names","-adhoc_codesign","-o",binary.path]
        try invoke(link,link:true,log:log)
        try Task.checkCancellation()
        try checkMachO(binary)
        report("写入 Info.plist 并校验 IPA")
        let product = try export(binary:binary,project:project,name:name,id:id,minimum:minOS,scratch:scratch)
        return StudioProduct(message:"已导出 \(product.lastPathComponent) · ad hoc，安装前需要签名。",ipa:product)
    }

    // ToolchainKit redirects stdout/err for the duration of a stage. Keep logs
    // private to the invocation; never return raw process output to a model.
    private static func invoke(_ args:[String],link:Bool,log:URL) throws {
        let copies = args.map { strdup($0) }
        defer { for value in copies { free(value) } }
        guard !copies.contains(where:{ $0 == nil }) else { throw StudioFailure("编译参数内存不足") }
        let argv = copies.map { UnsafePointer<CChar>($0) }
        let result = argv.withUnsafeBufferPointer { buffer in
            log.path.withCString { path in
                link ? otc_link(Int32(args.count),buffer.baseAddress!,path) : otc_frontend(Int32(args.count),buffer.baseAddress!,path)
            }
        }
        if result == 126 && link { throw StudioFailure("链接器不可复用，请重启 Lumo。") }
        guard result == 0 else {
            let hint = diagnostic(log)
            throw StudioFailure("\(link ? "链接" : "编译")失败（\(result)）\n" + hint)
        }
    }
    private static func diagnostic(_ url:URL) -> String {
        guard let f = try? FileHandle(forReadingFrom:url) else { return "无可用诊断。" }
        defer { try? f.close() }
        guard let data = try? f.read(upToCount:128*1024) else { return "未获取到诊断。" }
        let lines = String(decoding:data,as:UTF8.self).components(separatedBy:"\n").filter { s in
            s.contains(".swift:") && (s.contains(": error:") || s.contains(": warning:")) || s.hasPrefix("ld64.lld: error:") || s.hasPrefix("<unknown>:0: error:")
        }
        let safe = lines.prefix(14).map { String($0.replacingOccurrences(of:url.deletingLastPathComponent().path + "/Sources/",with:"").replacingOccurrences(of:NSHomeDirectory(),with:"~").prefix(540)) }
        return safe.isEmpty ? "未产生可显示的编译诊断；请检查内存、SDK 和依赖。" : safe.joined(separator:"\n")
    }

    static func checkMachO(_ file:URL) throws {
        let reader = try FileHandle(forReadingFrom:file)
        defer { try? reader.close() }
        let length = try reader.seekToEnd()
        try reader.seek(toOffset:0)
        let data = try reader.read(upToCount:1024 * 1024) ?? Data()
        func u32(_ i:Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:i,as:UInt32.self)) }
        }
        let invalid = StudioFailure("链接产物不是有效的 ARM64 iPhone 应用；已停止导出。")
        guard data.count >= 32, u32(0) == 0xfeedfacf, u32(4) == 0x0100000c, u32(12) == 2 else { throw invalid }
        let count = Int(u32(16)), end = 32 + Int(u32(20))
        guard count > 0, count <= 8192, end <= data.count else { throw invalid }
        var offset = 32, main = false, ios = false, signature = false
        for _ in 0..<count {
            guard offset + 8 <= end else { throw invalid }
            let tag = u32(offset), size = Int(u32(offset+4))
            guard size >= 8, offset + size <= end else { throw invalid }
            if tag == 0x80000028 && size >= 24 { main = true }
            if tag == 0x32 && size >= 24 && u32(offset+8) == 2 { ios = true }
            if tag == 0x1d && size >= 16 {
                let at = UInt64(u32(offset+8)), bytes = UInt64(u32(offset+12))
                signature = at > 0 && bytes > 0 && at + bytes <= length
            }
            offset += size
        }
        guard main, ios, signature, offset == end else { throw invalid }
    }
    private static func export(binary:URL,project:StudioProject,name:String,id:String,minimum:String,scratch:URL) throws -> URL {
        let plist: [String:Any] = ["CFBundleExecutable":executable, "CFBundleIdentifier":id,
            "CFBundleDisplayName":name, "CFBundleName":executable, "CFBundlePackageType":"APPL",
            "CFBundleVersion":"1", "CFBundleInfoDictionaryVersion":"6.0", "CFBundleShortVersionString":"1.0",
            "CFBundleSupportedPlatforms":["iPhoneOS"],"UIDeviceFamily":[1],"MinimumOSVersion":minimum,
            "LSRequiresIPhoneOS":true,"UILaunchScreen":[String:Any]()]
        let xml = try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0)
        var contents: [AWZipWriter.Entry] = [.directory("Payload"), .directory(prefix),
            .file(prefix + executable,url:binary,executable:true),.file(prefix+"Info.plist",data:xml,executable:false)]
        contents += project.assets.map { .file(prefix + $0.relative,data:$0.bytes,executable:false) }
        let temp = scratch.appendingPathComponent("validated.ipa")
        try AWZipWriter.write(contents,to:temp)
        let zip = try AWZipReader(url:temp,limits:.init(maxEntries:1024,maxDirectoryBytes:2*1024*1024))
        guard zip.entries.count == contents.count, let exe = zip.entries.first(where:{ $0.name == prefix + executable }),
              exe.mode & 0o111 != 0, exe.size > 32 else { throw StudioFailure("IPA 结构校验失败。") }
        for entry in zip.entries where !entry.isDirectory {
            try Task.checkCancellation()
            try zip.read(entry) { _ in } // length + CRC before publication
        }
        try Task.checkCancellation()
        try fm.createDirectory(at:exports,withIntermediateDirectories:true)
        let out = exports.appendingPathComponent(id + "-" + String(UUID().uuidString.prefix(8)) + ".ipa")
        try fm.moveItem(at:temp,to:out)
        return out
    }
}
