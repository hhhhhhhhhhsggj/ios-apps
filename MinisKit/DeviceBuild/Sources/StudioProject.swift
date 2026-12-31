// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// No project scripts, arbitrary flags, binary dependencies or cross-target discovery.
/// A complete immutable snapshot is taken before compilation, never a live tree.
struct StudioProject: Sendable {
    struct Item: Sendable {
        let relative: String
        let bytes: Data
    }
    let sources: [Item]
    let assets: [Item]
    let warnings: [String]
    static let maxBytes = 32 * 1024 * 1024
    static let maxFile = 8 * 1024 * 1024
    static let maxFiles = 512
    static let extensions: Set<String> = ["png","jpg","jpeg","webp","gif","svg","txt","json","csv","md","strings","html","css","js","wav","mp3","m4a","mp4","pdf","ttf","otf","plist"]
    static let blocked: Set<String> = ["xcframework","framework","xcodeproj","xcworkspace","xcassets","appex","xib","storyboard","entitlements","c","h","m","mm","cpp","dylib","a","metal","mlmodel","sh","command","xctest"]

    static func checkPath(_ relative: String) throws {
        let parts = relative.split(separator:"/",omittingEmptySubsequences:false)
        guard relative.utf8.count <= 512, parts.count <= 12, !relative.contains("\\"), !relative.contains(":"),
              relative.rangeOfCharacter(from:.controlCharacters) == nil,
              parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 128 }) else {
            throw StudioFailure("不允许隐藏文件、相对跳转或非法路径：\(relative.prefix(90))")
        }
        for part in parts {
            let name = String(part).lowercased()
            let ext = (name as NSString).pathExtension
            if blocked.contains(ext) || ["package.swift","package.resolved","podfile","project.yml","project.yaml","project-guest.yml","project-studio.yml","cartfile"].contains(name) {
                throw StudioFailure("\(part) 需要完整 Xcode 构建。Studio 仅处理单目标 Swift 与 Resources/ 资源，不会忽略依赖继续打包。")
            }
        }
    }
    static func scan(_ input: URL) throws -> Self {
        let fm = FileManager.default
        let info = try input.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey])
        guard info.isSymbolicLink != true else { throw StudioFailure("不能导入链接。") }
        var list: [Item] = [], total = 0
        func add(_ name: String, _ size: Int, load: () throws -> Data) throws {
            try Task.checkCancellation(); try checkPath(name)
            guard list.count < maxFiles, (0...maxFile).contains(size), total + size <= maxBytes else { throw StudioFailure("项目上限：512 个文件、单个 8 MB、共 32 MB。") }
            let data = try load()
            guard data.count == size else { throw StudioFailure("读取过程中项目有变动，请重新导入。") }
            list.append(Item(relative:name,bytes:data)); total += size
        }
        if info.isDirectory == true {
            var visited = 0
            func walk(_ dir:URL, _ prefix:String) throws {
                try Task.checkCancellation()
                visited += 1
                guard visited <= 1024 else { throw StudioFailure("目录过多，请仅选择 App 主体源码目录。") }
                let children = try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey])
                for file in children {
                    let part = file.lastPathComponent
                    if [".git",".DS_Store",".swiftpm",".build"].contains(part) { continue }
                    let name = prefix + part
                    try checkPath(name)
                    let attr = try file.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey,.linkCountKey])
                    guard attr.isSymbolicLink != true else { throw StudioFailure("链接文件：\(name)") }
                    if attr.isDirectory == true { try walk(file, name + "/"); continue }
                    guard attr.isRegularFile == true, attr.linkCount == 1 else { throw StudioFailure("拒绝非常规文件：\(name)") }
                    try add(name,attr.fileSize ?? -1) { try Data(contentsOf:file) }
                }
            }
            try walk(input,"")
        } else if info.isRegularFile == true && input.pathExtension.lowercased() == "swift" {
            try add(input.lastPathComponent,info.fileSize ?? -1) { try Data(contentsOf:input) }
        } else if info.isRegularFile == true && input.pathExtension.lowercased() == "zip" {
            guard (info.fileSize ?? Int.max) <= maxBytes + 2_000_000 else { throw StudioFailure("项目压缩包过大。") }
            let reader = try AWZipReader(url:input,limits:.init(maxEntries:1024,maxDirectoryBytes:2*1024*1024))
            for entry in reader.entries {
                guard !entry.isSymlink else { throw StudioFailure("ZIP 不得含链接。") }
                if entry.isDirectory || entry.name.hasPrefix("__MACOSX/") || entry.name.hasSuffix("/.DS_Store") { continue }
                try add(entry.name,entry.size) {
                    var data = Data()
                    try reader.read(entry) { data.append(contentsOf:$0) }
                    return data
                }
            }
        } else { throw StudioFailure("请选择项目文件夹、Swift 源文件或普通 ZIP。") }
        // GitHub ZIPs usually have one outer folder.
        if input.pathExtension.lowercased() == "zip", let first = list.first?.relative.split(separator:"/").first {
            let prefix = String(first) + "/"
            if list.allSatisfy({ $0.relative.hasPrefix(prefix) }) {
                list = list.map { Item(relative:String($0.relative.dropFirst(prefix.count)),bytes:$0.bytes) }
            }
        }
        return try validate(list)
    }

    static func validate(_ files:[Item]) throws -> Self {
        var sources = [Item](), assets = [Item](), notes = [String]()
        var names = Set<String>(), swiftNames = Set<String>(), codeBytes = 0
        for file in files.sorted(by:{ $0.relative < $1.relative }) {
            try checkPath(file.relative)
            let name = file.relative, lower = name.lowercased(), ext = (lower as NSString).pathExtension
            guard names.insert(lower.precomposedStringWithCanonicalMapping).inserted else { throw StudioFailure("重复路径：\(name)") }
            if ext == "swift" && !name.hasPrefix("Resources/") {
                codeBytes += file.bytes.count
                guard sources.count < 128, codeBytes <= 4 * 1024 * 1024, name.hasSuffix(".swift"),
                      let text = String(data:file.bytes,encoding:.utf8), !text.utf8.contains(0) else { throw StudioFailure("只支持 UTF-8 Swift，最多 128 个源文件、共 4 MB。") }
                let base = (lower as NSString).lastPathComponent
                guard swiftNames.insert(base).inserted else { throw StudioFailure("Swift 文件同名：\(name)") }
                if text.contains("#externalMacro") || text.contains("#sourceLocation") { throw StudioFailure("不支持外部宏或重定向编译诊断：\(name)") }
                if ["@State ","@State(","@Observable", "#Preview", "@Entry"].contains(where:{ text.contains($0) }) {
                    notes.append("\(name)：当前版不携带 Xcode 外部宏，@State 可改成显式 State(initialValue:)。")
                }
                sources.append(file)
            } else if name.hasPrefix("Resources/"), extensions.contains(ext) {
                let resource = String(name.dropFirst("Resources/".count))
                let root = resource.split(separator:"/").first?.lowercased() ?? ""
                guard !["info.plist","pkginfo","_codesignature","frameworks","plugins","watch","embedded.mobileprovision","lumoapp"].contains(root) else { throw StudioFailure("保留的资源路径：\(name)") }
                assets.append(Item(relative:resource,bytes:file.bytes))
            } else if ["readme.md","license","license.txt","notice","notice.md"].contains(lower) {
                notes.append("不打入应用：\(name)")
            } else { throw StudioFailure("未支持的文件：\(name)。仅接受 .swift 和 Resources/ 内的资源，不能导入整个 Xcode 多目标项目。") }
        }
        guard !sources.isEmpty else { throw StudioFailure("没有可用的 Swift 源文件。") }
        return Self(sources:sources,assets:assets,warnings:Array(notes.prefix(8)))
    }
    static func checkIdentifier(_ id:String, name:String) throws {
        let labels = id.split(separator:".",omittingEmptySubsequences:false)
        guard id.utf8.count <= 155, labels.count >= 2,
              labels.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) }),
              !id.lowercased().hasPrefix("com.apple."), id != Bundle.main.bundleIdentifier,
              !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.count <= 48,
              name.rangeOfCharacter(from:.controlCharacters) == nil else { throw StudioFailure("请填写有效应用名称及反域名 Bundle ID。") }
    }
    static let demo = """
    import SwiftUI
    @main struct PocketDemo: App {
        var body: some Scene { WindowGroup { DemoCard() } }
    }
    struct DemoCard: View {
        private let counter = State(initialValue: 0)
        var body: some View {
            VStack(spacing: 24) {
                Image(systemName: "paperplane.fill").font(.system(size: 64)).foregroundStyle(.indigo)
                Text("Hello, iPhone").font(.largeTitle.bold())
                Button("点了 \\(counter.wrappedValue) 次") { counter.wrappedValue += 1 }.buttonStyle(.borderedProminent)
            }.padding()
        }
    }
    """
    static var demoProject: Self {
        Self(sources:[Item(relative:"PocketDemo.swift",bytes:Data(demo.utf8))],assets:[],warnings:[])
    }
}
