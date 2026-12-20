import SwiftUI

@MainActor struct DeskLauncher: View {
    let open: (String) -> Void
    let preview: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var files: [WorkspaceItem] = []
    @State private var loaded = false
    @FocusState private var focus: Bool
    private let commands: [(name:String, icon:String)] = [
        ("对话","bubble.left.and.bubble.right"), ("文件","folder"), ("终端","terminal"), ("预览","doc.richtext"), ("任务","checklist"), ("工具","wrench.and.screwdriver"), ("浏览器","safari"), ("编程","chevron.left.forwardslash.chevron.right"), ("设置","gearshape"), ("手机界面","iphone")
    ]
    private var matches:[WorkspaceItem] { query.isEmpty ? files : files.filter { $0.rel.localizedCaseInsensitiveContains(query) } }
    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索文件名或功能", text:$query).focused($focus).autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName:"xmark.circle.fill") }.accessibilityLabel("清空搜索") }
                }.padding(12).background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:12)).padding(.horizontal)
                List {
                    if !loaded { ProgressView() }
                    let results = matches
                    if !results.isEmpty {
                        Section(query.isEmpty ? "最近修改" : "文件 · \(results.count)") {
                            ForEach(results.prefix(query.isEmpty ? 5 : 80)) { file in
                                Button { dismiss(); preview(file.rel) } label: {
                                    HStack {
                                        Image(systemName: WorkspaceFiles.symbol(for:file.ext)).frame(width:26)
                                        VStack(alignment:.leading) {
                                            Text(file.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                            Text(file.displayDirectory).font(.caption).foregroundStyle(.secondary)
                                        }.lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(WorkspaceFiles.sizeText(file.size)).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    Section("切换到") {
                        ForEach(commands.indices,id:\.self) { i in
                            let entry = commands[i]
                            if query.isEmpty || entry.name.localizedCaseInsensitiveContains(query) {
                                Button { dismiss(); open(entry.name) } label: { Label(entry.name,systemImage:entry.icon) }
                            }
                        }
                    }
                    if loaded && results.isEmpty && !query.isEmpty && !commands.contains(where:{ $0.name.localizedCaseInsensitiveContains(query) }) { Text("没有匹配的文件或操作").foregroundStyle(.secondary) }
                }.listStyle(.plain).scrollDismissesKeyboard(.interactively)
            }.navigationTitle("快速打开").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.topBarTrailing) { Button("取消") { dismiss() } } }
            .task {
                focus = true
                let snapshot = await Task.detached(priority:.userInitiated) {
                    WorkspaceFiles.scan().filter { ToolPath("work/" + $0.rel).url != nil }.sorted { $0.modified > $1.modified }
                }.value
                if !Task.isCancelled { files = snapshot; loaded = true }
            }
        }
    }
}
