import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// A selection is not a copy. A bookmark is a convenience, never proof of access.
@MainActor struct MinisExchangeView: View {
    @State private var folder:URL?
    @State private var running=false
    @State private var exporting=false
    @State private var confirm=false
    @State private var authorized=false
    @State private var result="请选择两个应用都能通过「文件」访问的同一目录。"
    @State private var date: Date?
    @State private var showFolderPicker=false
    @State private var picking=false
    @State private var picked=false
    @State private var checked=false
    @State private var names:[String]=[]
    @State private var request=UUID()
    @State private var showError=false
    @State private var transient=false
    private let bookmarkKey="minis.exchange.folder.bookmark"
    var body: some View {
        Form {
            Section {
                if let folder {
                    Label(folder.lastPathComponent,systemImage:"folder.fill").font(.headline)
                }
                HStack(alignment:.top,spacing:10){
                    if running || picking { ProgressView().controlSize(.small) }
                    Text(result).font(.callout).textSelection(.enabled)
                }
                if transient { Text("这个文件提供者没有返回可保存的书签。当前页面仍可使用，离开后可能需重新选择。").font(.caption).foregroundStyle(.orange) }
                Button(folder == nil ? "打开文件夹…":"更换文件夹…",systemImage:"folder.badge.plus"){chooseFolder()}
                    .disabled(running || picking)
                if picking && !showFolderPicker { Button("取消选择",role:.cancel){picking=false;result="已取消选择"} }
                if let folder {
                    Button("重新读取目录",systemImage:"arrow.clockwise"){ inspect(folder,restoring:false) }.disabled(running || picking)
                    Button("断开文件夹授权",role:.destructive){disconnect()}.disabled(running || picking)
                }
            } header:{Text("共享位置")} footer:{
                Text("Minis 的共享区和 Lumo 工作区不是同一沙盒。请到「文件」创建共享目录，在 Minis 的挂载外部文件夹和此处各选择一次。选中后只列文件名，不自动同步。")
            }
            if folder != nil {
                Section("所选目录 · 顶层预览") {
                    if names.isEmpty && !running {Label("目录已打开，暂时没有可见文件",systemImage:"tray").foregroundStyle(.secondary)}
                    ForEach(names,id:\.self){name in Text(verbatim:name).lineLimit(2)}
                }
            }
            Section("手动同步") {
                Toggle("授权本次同步",isOn:$authorized)
                Button("从共享文件夹取回"){exporting=false;confirm=true}.disabled(!authorized)
                Button("发送到共享文件夹"){exporting=true;confirm=true}.disabled(!authorized)
                Text("只在确认后复制到 work/Exchange 或所选目录。顶层最多检查 100 项，单文件 32 MiB、合计 128 MiB；跳过链接、隐藏、特殊文件和同名文件。不执行、不覆盖、不删除。预览最多 100 项。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let date {Text(date,style:.time).font(.caption).foregroundStyle(.secondary)}
            }.disabled(running || picking || folder==nil)
            Section("其他方式") {
                NavigationLink("共享文件夹 · 手动导入与导出"){LumoFoldersView(mode:.shared)}
                NavigationLink("挂载外部文件夹"){LumoFoldersView(mode:.mounts)}
                NavigationLink("本机开发服务"){DevServerView()}
            }
        }.navigationTitle("Minis 文件交换").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showFolderPicker) {
            let ticket = request
            FolderDocumentPicker { url in
                // UIKit can deliver didPick before OR after SwiftUI dismisses the sheet.
                // Only the delegate consumes the URL. A late result from an older picker is ignored.
                guard ticket == request, !picked else {return}
                picked=true; picking=false;showFolderPicker=false
                guard let url else {result="已取消，未更换共享目录。";return}
                inspect(url,restoring:false)
            }.ignoresSafeArea()
        }
        .onChange(of:showFolderPicker){ _,presented in
            if !presented && picking {
                picking=false; result="选择器已关闭。未返回目录时可重新选择。"
            }
        }
        .onAppear {
            guard !checked,!picking else {return};checked=true
            if let data=UserDefaults.standard.data(forKey:bookmarkKey){restore(data)}
        }
        .onDisappear {authorized=false}
        .alert("文件夹未打开",isPresented:$showError) {Button("重新选择"){chooseFolder()};Button("取消",role:.cancel){}} message:{Text(result)}
        .confirmationDialog(exporting ? "将 Exchange 中的文件发送到所选目录？" : "将所选目录的文件复制到 Exchange？",isPresented:$confirm,titleVisibility:.visible) {
            Button("确认复制"){sync()}
            Button("取消",role:.cancel){authorized=false;result="已取消同步"}
        }
    }
    private func disconnect(){
        request=UUID();folder=nil;names=[];authorized=false;transient=false;date=nil
        UserDefaults.standard.removeObject(forKey:bookmarkKey);result="已断开，不会删除任何文件。"
    }
    private func chooseFolder() {
        guard !running,!picking else {return}
        LumoMetrics.shared.tap();request=UUID();authorized=false;picked=false;picking=true;result="正在打开系统文件选择器…"
        Task { @MainActor in await Task.yield();if picking {showFolderPicker=true} }
    }
    private func restore(_ data:Data) {
        let id=UUID();request=id;running=true;result="正在核验上次授权…"
        Task {
            let restored=await Task.detached(priority:.utility) { () -> URL? in
                var stale=false
                return try? URL(resolvingBookmarkData:data,options:[.withoutUI],relativeTo:nil,bookmarkDataIsStale:&stale)
            }.value
            guard request==id else {return}
            running=false
            if let restored { inspect(restored,restoring:true) }
            else { UserDefaults.standard.removeObject(forKey:bookmarkKey);result="上次的书签已失效，请重新选择。" }
        }
    }
    private func inspect(_ url:URL,restoring:Bool,completion:String?=nil){
        let id=UUID();request=id;running=true;authorized=false;result="正在读取所选目录…"
        Task {
            do {
                let preview=try await Task.detached(priority:.userInitiated) {try Self.preview(url)}.value
                guard request==id else {return}
                names=preview.0;folder=url;transient=preview.1==nil
                if let data=preview.1 {UserDefaults.standard.set(data,forKey:bookmarkKey)}
                else {UserDefaults.standard.removeObject(forKey:bookmarkKey)}
                result=completion ?? (names.isEmpty ? "已打开「\(url.lastPathComponent)」，目录为空。" : "已打开「\(url.lastPathComponent)」，下方可查看内容。")
            } catch {
                guard request==id else {return}
                if restoring || url==folder {disconnect()}
                result="无法访问「\(url.lastPathComponent)」：\(error.localizedDescription)。请在「文件」确认目录存在并重新授权。"
                showError=true
            }
            running=false
        }
    }
    private nonisolated static func isInsideExchange(_ url:URL)->Bool {
        guard let local=ToolPath("work/Exchange").url else {return true}
        let chosen=url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        let root=local.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        return chosen==root || chosen.hasPrefix(root+"/") || root.hasPrefix(chosen+"/")
    }
    private nonisolated static func scoped<T>(_ url:URL,work:()throws->T)throws->T {
        let scope=url.startAccessingSecurityScopedResource()
        defer {if scope {url.stopAccessingSecurityScopedResource()}}
        guard url.isFileURL,!isInsideExchange(url) else {throw ExchangeProblem("不能选择工作区自身、它的父目录或非本机目录地址")}
        let v=try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard v.isDirectory==true,v.isSymbolicLink != true else {throw ExchangeProblem("请选择普通文件夹，不接受符号链接目录")}
        // In-container file URLs often return false; the actual operation below is authoritative.
        return try work()
    }
    private nonisolated static func preview(_ url:URL)throws->([String],Data?){
        try scoped(url) {
            var failure:NSError?,result:Result<[String],Error>?
            NSFileCoordinator().coordinate(readingItemAt:url,options:.withoutChanges,error:&failure){ root in
                result=Result {
                    let found=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isSymbolicLinkKey],options:.skipsHiddenFiles)
                    return found.prefix(100).filter{(try? $0.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==false}.map(\.lastPathComponent).sorted()
                }
            }
            if let failure {throw failure}
            guard let result else {throw ExchangeProblem("文件提供者没有返回目录")}
            let bookmark=try? url.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
            return (try result.get(),bookmark)
        }
    }
    private func sync(){
        guard let folder,!running,authorized else { return }
        running=true;authorized=false;let out=exporting;result="正在复制…"
        Task {
            let value=await Task.detached(priority:.utility){Self.copy(folder,out)}.value
            running=false;date=Date();inspect(folder,restoring:false,completion:value)
        }
    }
    private nonisolated static func copy(_ folder:URL,_ out:Bool)->String {
        do {
            return try scoped(folder) {
                var error:NSError?,message:String?
                let coord=NSFileCoordinator()
                if out {coord.coordinate(writingItemAt:folder,options:[],error:&error){ message=copyFiles($0,true) }}
                else {coord.coordinate(readingItemAt:folder,options:.withoutChanges,error:&error){ message=copyFiles($0,false) }}
                if let error {throw error}
                return message ?? "文件提供者未能完成复制，请重试。"
            }
        } catch {return "复制失败："+error.localizedDescription}
    }
    private nonisolated static func copyFiles(_ folder:URL,_ out:Bool)->String {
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

private struct ExchangeProblem:LocalizedError {
    let note:String
    init(_ text:String){ note=text }
    var errorDescription:String?{note}
}
