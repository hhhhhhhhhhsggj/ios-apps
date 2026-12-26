import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// One foreground selection, no stored bookmark, no automatic background scans.
@MainActor struct MinisExchangeView: View {
    @State private var folder: URL?
    @State private var running = false
    @State private var exporting = false
    @State private var confirm = false
    @State private var authorized = false
    @State private var result = "尚未同步"
    @State private var date: Date?
    @State private var bookmark: Data?
    @State private var showFolderPicker = false
    var body: some View {
        Form {
            Section("共享位置") {
                Toggle("使用授权的文件夹",isOn:Binding(get:{folder != nil},set:{ on in
                    if on { chooseFolder() } else { folder?.stopAccessingSecurityScopedResource(); folder=nil; authorized=false; bookmark=nil; UserDefaults.standard.removeObject(forKey: "minis.exchange.folder.bookmark"); result="已断开，不保留文件夹授权"; date=nil }
                })).disabled(running)
                if let folder {
                    LabeledContent("文件夹",value:folder.lastPathComponent)
                    Button("更换文件夹…",systemImage:"folder.badge.gearshape") { chooseFolder() }.disabled(running)
                    Text("若目录为空，先在系统“文件”中把文件复制到这里；选择文件夹不会自动把云端/其它 App 的私有内容导入。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("打开文件夹…",systemImage:"folder") { chooseFolder() }
                        .buttonStyle(.borderedProminent).disabled(running)
                    Text("点此打开 iOS 文件选择器，选择共享位置后，再手动授权并同步。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("手动同步") {
                Toggle("授权本次同步",isOn:$authorized)
                    .disabled(running || folder == nil)
                Button("从共享文件夹取回") { exporting=false; confirm=true }
                    .disabled(!authorized)
                Button("发送到共享文件夹") { exporting=true; confirm=true }
                    .disabled(!authorized)
                Text("每次同步都要先在这里手动授权并再次确认；授权只对本次有效，完成后自动收回。仅交换 work/Exchange/ 与所选文件夹顶层的常见文档、图像及源文件。只新增，跳过重名、隐藏文件和链接；最多检查 100 个文件，单文件 32 MiB，总计 128 MiB。不自动运行、不覆盖、不删除任何文件。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.disabled(running || folder == nil)
            Section("同步状态") {
                if running { ProgressView() }
                Text(result).font(.callout).textSelection(.enabled)
                if let date { Text(date,style:.time).font(.caption) }
            }
            Section("通过本机端口读取") {
                NavigationLink("本机开发服务") { DevServerView() }
                Text("开启后，可在 Minis 的终端访问 http://127.0.0.1:端口/api/health 。HTTP 共享目录是 work/Sites，不是 Exchange。回环是否互通取决于两端网络设置和 iOS 运行状态。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("Minis 文件交换")
        .sheet(isPresented: $showFolderPicker) {
            FolderDocumentPicker { url in
                if let url { acceptFolder(url) }
            }
            .ignoresSafeArea()
        }
        .onAppear { restoreBookmark() }
        .onDisappear {
            // 页面离开时结束当前访问，但保留书签；下次进入由系统重新解析授权。
            if let folder { folder.stopAccessingSecurityScopedResource() }
            folder=nil; authorized=false
        }
        .confirmationDialog(exporting ? "将 Exchange 中的文件发送到所选目录？" : "将所选目录的文件复制到 Exchange？",isPresented:$confirm,titleVisibility:.visible) {
            Button("确认复制") { sync() }
            Button("取消",role:.cancel) {}
        } message: { Text("请只选择准备共享的目录。其它可访问该目录的应用将能读取导出的内容。") }
    }
    /// 所选目录不能落在 Minis 自己的 work/Exchange 里（避免自我复制）。
    private nonisolated static func isInsideExchange(_ url: URL) -> Bool {
        guard let local=ToolPath("work/Exchange").url else { return false }
        let chosen=url.standardizedFileURL.resolvingSymlinksInPath().path
        let root=local.standardizedFileURL.resolvingSymlinksInPath().path
        return chosen == root || chosen.hasPrefix(root + "/")
    }

    private func chooseFolder() {
        showFolderPicker = true
    }

    private func acceptFolder(_ url: URL) {
        guard !Self.isInsideExchange(url) else {
            result = "不能选择 Minis 自己的工作目录 work/Exchange，请改用「文件」里的专用文件夹"
            return
        }
        // App 沙盒内 URL 可能无需 security scope；外部 File Provider 则需持有授权。
        _ = url.startAccessingSecurityScopedResource()
        do {
            bookmark = try url.bookmarkData(options: .minimalBookmark,
                                            includingResourceValuesForKeys: nil,
                                            relativeTo: nil)
            UserDefaults.standard.set(bookmark, forKey: "minis.exchange.folder.bookmark")
            folder?.stopAccessingSecurityScopedResource()
            folder = url; authorized = false; result = "已选文件夹，等待手动授权并确认同步"; date = nil
        } catch {
            url.stopAccessingSecurityScopedResource()
            result = "无法保存文件夹授权：\(error.localizedDescription)"
        }
    }

    private func restoreBookmark() {
        guard let data = UserDefaults.standard.data(forKey: "minis.exchange.folder.bookmark") else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil,
                                 bookmarkDataIsStale: &stale), !Self.isInsideExchange(url),
              url.startAccessingSecurityScopedResource() else {
            result = "文件夹授权已失效，请重新点击「打开文件夹」。"
            return
        }
        folder = url; bookmark = data
        if stale, let refreshed = try? url.bookmarkData(options: .minimalBookmark,
                                                         includingResourceValuesForKeys: nil,
                                                         relativeTo: nil) {
            UserDefaults.standard.set(refreshed, forKey: "minis.exchange.folder.bookmark")
        }
    }

    private func sync() {
        guard let folder,!running,authorized else { return }
        running=true; result="正在复制…"
        let out=exporting
        Task { @MainActor in
            result = await Task.detached(priority:.utility) { Self.copy(folder,out) }.value
            date=Date(); running=false
            authorized=false   // 手动授权只用一次
        }
    }
    private nonisolated static func copy(_ folder:URL,_ out:Bool)->String {
        if (try? folder.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == true { return "不接受符号链接目录，请重新选择。" }
        guard folder.startAccessingSecurityScopedResource() else { return "系统未授予文件夹访问权，请重新选择并手动授权。" }
        defer { folder.stopAccessingSecurityScopedResource() }
        guard let local=ToolPath("work/Exchange").url else { return "工作目录不可用" }
        let fm=FileManager.default
        do {
            try fm.createDirectory(at:local,withIntermediateDirectories:true)
            let src=out ? local : folder, dst=out ? folder : local
            let keys:Set<URLResourceKey>=[.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey]
            let exts=Set("txt md csv pdf png jpg jpeg webp json yaml yml swift c h cpp js py sh html css log".split(separator:" ").map(String.init))
            guard let list=fm.enumerator(at:src,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles,.skipsSubdirectoryDescendants,.skipsPackageDescendants]) else { return "无法读取目录" }
            var count=0, rejected=0, size=0, errors=0, seen=0
            for case let file as URL in list {
                if seen >= 100 { break }; seen += 1
                let name=file.lastPathComponent, target=dst.appendingPathComponent(name)
                guard let values=try? file.resourceValues(forKeys:keys), values.isRegularFile==true, values.isSymbolicLink != true, exts.contains(file.pathExtension.lowercased()), let n=values.fileSize, n>=0, n<=33554432, size+n<=134217728, !fm.fileExists(atPath:target.path) else { rejected+=1; continue }
                do { try fm.copyItem(at:file,to:target); count+=1; size+=n } catch { errors+=1 }
            }
            return "检查 \(seen) 项 · 新增 \(count) · 跳过 \(rejected) · 失败 \(errors)"
        } catch { return error.localizedDescription }
    }
}
