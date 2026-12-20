import SwiftUI
import UniformTypeIdentifiers

@MainActor struct WorkOperations: View {
    @State private var receipts = ActionJournal.shared.all()
    @State private var target: [FileReceipt] = []
    @State private var info = ""
    @State private var importing = false
    @State private var working = false
    @Environment(\.dismiss) private var dismiss
    var groups: [UUID] { receipts.reduce(into: [UUID]()) { if !$0.contains($1.run) { $0.append($1.run) } } }
    var body: some View {
        NavigationStack {
            List {
                Section("与 iSH 或其他应用交换文件") {
                    Button("从“文件”导入副本", systemImage: "square.and.arrow.down") { importing = true }
                    Text("启用 iSH 的文件提供器后，在系统文件选择器中选择脚本。导入只复制，不自动运行；导出请用下方文件的分享按钮，选择存储到文件。")
                        .font(.footnote).foregroundStyle(.secondary)
                    NavigationLink("选择工作区文件导出") { ExportWorkspaceFile() }
                }
                if receipts.isEmpty { Text("还没有可撤销的任务文件改动").foregroundStyle(.secondary) }
                ForEach(groups,id:\.self) { key in
                    let rows = receipts.filter { $0.run == key }
                    Section {
                        ForEach(rows) { row in
                            HStack {
                                VStack(alignment:.leading) { Text(row.path); Text(row.at,style:.time).font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                Button("撤销") { target = [row] }.buttonStyle(.bordered)
                            }
                        }
                        Button("倒序撤销这组文件改动", role:.destructive) { target = rows }
                    } header: { Text("任务 " + key.uuidString.prefix(8)) }
                }
            }
            .disabled(working)
            .navigationTitle("任务改动与导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.topBarTrailing) { Button("完成") { dismiss() } } }
            .fileImporter(isPresented:$importing, allowedContentTypes:[.data]) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    guard let dest = ToolPath("work/"+url.lastPathComponent).url, !FileManager.default.fileExists(atPath:dest.path),
                          (try url.resourceValues(forKeys:[.isRegularFileKey])).isRegularFile == true else { info = "文件已存在或不可导入，请改名后重试。"; return }
                    try FileManager.default.copyItem(at:url,to:dest)
                    info = "已导入：" + dest.lastPathComponent
                } catch { info = error.localizedDescription }
            }
            .confirmationDialog("按时间倒序撤销 \(target.count) 项？检测到后续修改或缺少快照时会停止，已还原的文件不自动重做。",isPresented:Binding(get:{ !target.isEmpty },set:{ if !$0 { target = [] } }),titleVisibility:.visible) {
                Button("确认撤销",role:.destructive) {
                    let list = target; working = true
                    Task {
                        info = await Task.detached { () -> String in
                            var n = 0
                            for row in list {
                                do { try ActionJournal.shared.undo(row); n += 1 }
                                catch { return "已撤销 \(n) 项。\(row.path)：\(error.localizedDescription)" }
                            }
                            return "已撤销 \(n) 项文件改动"
                        }.value
                        receipts = ActionJournal.shared.all(); working = false
                    }
                }
            }
            .alert("工作区",isPresented:Binding(get:{ !info.isEmpty },set:{ if !$0 { info = "" } })) { Button("好") {} } message: { Text(info) }
        }
    }
}

private struct ExportWorkspaceFile: View {
    @State private var files: [URL] = []
    var body: some View {
        List(files,id:\.self) { file in ShareLink(item:file) { Text(file.lastPathComponent) } }
            .navigationTitle("导出副本")
            .task {
                files = await Task.detached {
                    guard let root = ToolPath("work/").url, let iter = FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.isRegularFileKey],options:.skipsHiddenFiles) else { return [URL]() }
                    var list: [URL] = []
                    for case let f as URL in iter {
                        if (try? FileManager.default.destinationOfSymbolicLink(atPath:f.path)) != nil { iter.skipDescendants(); continue }
                        if (try? f.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true { list.append(f) }
                    }
                    return list.sorted { $0.path < $1.path }
                }.value
            }
    }
}
