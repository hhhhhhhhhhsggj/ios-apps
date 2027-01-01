import SwiftUI

@MainActor
struct ConversationListView: View {
    @EnvironmentObject var st: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var renaming: Conversation?
    @State private var newName = ""
    @State private var confirmDelete: Conversation?
    @State private var confirmBatch = false

    @State private var selecting = false
    @State private var picked = Set<UUID>()
    @State private var toast = ""
    @State private var query = ""
    @State private var searching = false
    @State private var sections: [RecentSection] = []
    @State private var indexing = true
    @State private var shareFile:URL?
    @State private var sharing = false
    @State private var copying = false
    private struct RecentSection: Identifiable {
        var id: String
        var chats: [Conversation]
    }
    private struct FilterKey:Equatable { var query:String; var revision:UInt64 }
    private func rebuild() async {
        indexing=true
        let snapshot=st.conversations, key=query.trimmingCharacters(in:.whitespacesAndNewlines)
        if !key.isEmpty { do { try await Task.sleep(for:.milliseconds(180)) } catch {return} }
        let work=Task.detached(priority:.userInitiated) { () -> [RecentSection] in
            let calendar=Calendar.current, now=Date()
            let names=["置顶","今天","本周","本月","更早"]
            var groups=Array(repeating:[Conversation](),count:names.count)
            for c in snapshot where c.kind != "code" {
                guard !Task.isCancelled else {return []}
                if !key.isEmpty && !c.title.localizedCaseInsensitiveContains(key) && !c.messages.contains(where: { !Task.isCancelled && $0.text.localizedCaseInsensitiveContains(key) }) { continue }
                let date=c.updatedAt
                let pos=c.isPinned ? 0 : calendar.isDateInToday(date) ? 1 : calendar.isDate(date,equalTo:now,toGranularity:.weekOfYear) ? 2 : calendar.isDate(date,equalTo:now,toGranularity:.month) ? 3 : 4
                groups[pos].append(c)
            }
            return names.indices.compactMap { i in
                if groups[i].isEmpty { return nil }
                return RecentSection(id:names[i],chats:groups[i].sorted{$0.updatedAt > $1.updatedAt})
            }
        }
        let result=await withTaskCancellationHandler(operation:{await work.value},onCancel:{work.cancel()})
        guard !Task.isCancelled else { return }
        sections=result;indexing=false
    }

    /// 选择模式下才启用多选，平时传 nil 让普通点击生效
    private var selectionBinding: Binding<Set<UUID>?> {
        Binding(
            get: { selecting ? picked : nil },
            set: { picked = $0 ?? [] }
        )
    }

    /// 列表里要显示的会话：普通对话 + AI 群聊（编程会话单独在编程页，不混进来）
    private var listed: [Conversation] {
        st.conversations.filter { $0.kind != "code" }
    }

    var body: some View {
        NavigationStack {
            List(selection: selectionBinding) {
                if st.isRunningContext { Label("当前任务结束后才能切换或删除对话",systemImage:"clock").font(.footnote).foregroundStyle(.secondary) }
                if !toast.isEmpty { Text(toast).font(.footnote).foregroundStyle(.secondary) }
                ForEach(sections) { section in
                    Section {
                        ForEach(section.chats) { c in
                            Group {
                                if selecting { content(c).tag(c.id) }
                                else {
                                    Button {
                                        LumoMetrics.shared.tap()
                                        if c.id == st.currentID || st.requestSwitch(c.id) { dismiss() }
                                        else { toast="请先结束运行中的任务。" }
                                    } label:{ content(c) }
                                    .buttonStyle(.plain)
                                    .contextMenu { menu(c) }
                                    .swipeActions {
                                        Button(role:.destructive) { confirmDelete=c } label:{Label("删除",systemImage:"trash")}.disabled(st.isRunningContext)
                                    }
                                }
                            }.listRowSeparator(.hidden)
                        }
                    } header:{ Text(section.id).font(.subheadline.weight(.semibold)).textCase(nil) }
                }
            }
            .listStyle(.plain)
            .overlay { if indexing { ProgressView().padding(12).background(.regularMaterial,in:Capsule()) } else if sections.isEmpty { ContentUnavailableView(query.isEmpty ? "暂无会话" : "没有匹配的会话", systemImage:"bubble.left.and.text.bubble.right") } }
            .environment(\.editMode,.constant(selecting ? EditMode.active : EditMode.inactive))
            .task(id:FilterKey(query:query,revision:st.listRevision)) { await rebuild() }
            .onAppear { LumoMetrics.shared.start("会话列表") }
            .navigationTitle(selecting ? "已选 \(picked.count)" : "Lumo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) {
                    if selecting { Button("全选本页") { picked=Set(sections.flatMap{$0.chats.map(\.id)}) } }
                    else { NavigationLink {SettingsHubView()} label:{Image(systemName:"gearshape").foregroundStyle(.primary)}.accessibilityLabel("设置") }
                }
                ToolbarItem(placement:.topBarTrailing) {
                    if selecting { Button("完成"){selecting=false;picked.removeAll()} }
                    else { Menu {
                        NavigationLink {AlpineTerminalView()} label:{Label("终端",systemImage:"terminal")}
                        NavigationLink {GuestKitTerminal()} label:{Label("Rootfs 管理",systemImage:"externaldrive")}
                        Divider()
                        NavigationLink {BrowserView()} label:{Label("打开浏览器",systemImage:"globe")}
                        NavigationLink {LumoBrowserSettings()} label:{Label("浏览器设置",systemImage:"gearshape.2")}
                        Divider()
                        Button("选择多个",systemImage:"checkmark.circle"){selecting=true;picked.removeAll()}.disabled(st.isRunningContext)
                    } label:{ Image(systemName:"terminal").foregroundStyle(.primary) }.accessibilityLabel("终端和浏览器") }
                }
                ToolbarItem(placement:.cancellationAction) { if !selecting { Button("关闭") {dismiss()}.font(.callout) } }
            }
            .safeAreaInset(edge:.bottom) {
                HStack(spacing:14) {
                    if selecting {
                        Button("复制") {copyPicked()}.disabled(picked.isEmpty || copying)
                        Spacer(); Button("删除",role:.destructive){confirmBatch=true}.disabled(st.isRunningContext || picked.isEmpty)
                    } else if searching {
                        Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜对话内容",text:$query).submitLabel(.search)
                        Button("取消"){query="";searching=false}
                    } else {
                        Button {searching=true} label:{Image(systemName:"magnifyingglass").frame(width:48,height:48).background(.regularMaterial,in:Circle())}.accessibilityLabel("搜索")
                        Spacer()
                        Button {st.newConversation();dismiss()} label:{Image(systemName:"square.and.pencil").frame(width:48,height:48).background(.regularMaterial,in:Circle())}.accessibilityLabel("新对话").disabled(st.isRunningContext)
                    }
                }.padding(.horizontal,20).padding(.vertical,10).background { if searching || selecting { Color(uiColor:.systemBackground) } }.font(.body).foregroundStyle(.primary)
            }
            .sheet(isPresented:$sharing) { if let shareFile { ShareSheet(url:shareFile) } }
            .alert("重命名", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField("名称", text: $newName)
                Button("取消", role: .cancel) { renaming = nil }
                Button("保存") {
                    if let r = renaming, !newName.isEmpty {
                        st.renameConversation(r.id, to: newName)
                    }
                    renaming = nil
                }
            }
            .alert("删除这个对话？", isPresented: Binding(
                get: { confirmDelete != nil },
                set: { if !$0 { confirmDelete = nil } }
            )) {
                Button("取消", role: .cancel) { confirmDelete = nil }
                Button("删除", role: .destructive) {
                    if let c = confirmDelete { st.deleteConversation(c.id) }
                    confirmDelete = nil
                }
            } message: {
                Text("消息会永久删除，无法恢复。")
            }
            .alert("删除选中的 \(picked.count) 个对话？", isPresented: $confirmBatch) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    let n = picked.count
                    st.deleteConversations(Array(picked))
                    picked.removeAll()
                    selecting = false
                    toast = "已删除 \(n) 个"
                }
            } message: {
                Text("这个操作不能撤销。")
            }
        }
    }

    // MARK: 行内容

    private func content(_ c: Conversation) -> some View {
        let current = c.id == st.currentID
        let tint:Color = c.isPinned ? .orange : c.kind == "group" ? .indigo : current ? .blue : .secondary
        let glyph=c.isPinned ? "pin.fill" : c.kind=="group" ? "person.2.fill" : "bubble.left.fill"
        return HStack(spacing:10) {
            Image(systemName:glyph).font(.body).foregroundStyle(tint)
                .frame(width:44,height:44).background(tint.opacity(0.13),in:Circle())
                .overlay(alignment:.bottomTrailing) {
                    if c.checkpoint?.isPaused == true { Image(systemName:"pause.circle.fill").foregroundStyle(.orange).background(.background,in:Circle()) }
                }
            VStack(alignment:.leading,spacing:4) {
                Text(c.title).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(verbatim:preview(c)).font(.subheadline).lineLimit(1).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Text(relative(c.updatedAt)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .accessibilityLabel("\(c.messages.count) 条消息，\(relative(c.updatedAt))")
        }.padding(.vertical,7).contentShape(Rectangle())
    }
    private func preview(_ c:Conversation) -> String {
        let line=c.preview.replacingOccurrences(of:"<think>",with:"").replacingOccurrences(of:"</think>",with:"").replacingOccurrences(of:"\n",with:" ").trimmingCharacters(in:.whitespaces)
        return line.isEmpty ? "尚无正文" : line
    }

    @ViewBuilder
    private func menu(_ c: Conversation) -> some View {
        Button {
            st.togglePin(c.id)
        } label: {
            Label(c.isPinned ? "取消置顶" : "置顶",
                  systemImage: c.isPinned ? "pin.slash" : "pin")
        }
        Button {
            st.duplicateConversation(c.id)
        } label: {
            Label("复制为新对话", systemImage: "arrow.triangle.branch")
        }
        Button {
            guard !copying else {return}; copying=true; toast="正在整理可分享的对话正文…"
            Task {
                defer {copying=false}
                do {
                    shareFile=try await Task.detached(priority:.userInitiated){try LumoTranscriptExport.write(c.messages,title:c.title)}.value
                    sharing=true;toast=""
                } catch {toast="导出失败：没有可导出的正文或空间不足。"}
            }
        } label: {
            Label("导出为 Markdown", systemImage: "doc.plaintext")
        }
        Button {
            newName = c.title
            renaming = c
        } label: {
            Label("重命名", systemImage: "pencil")
        }
        Button(role: .destructive) {
            confirmDelete = c
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    // MARK: 批量复制

    private func copyPicked() {
        guard !copying else {return}; copying=true
        let entries=listed.filter {picked.contains($0.id)}
        Task {
            let text=await Task.detached(priority:.userInitiated) {
                entries.map { c in "# " + c.title + "\n" + c.messages.map { ($0.role == .user ? "用户：" : "助手：") + $0.text }.joined(separator:"\n") }.joined(separator:"\n\n———\n\n")
            }.value
            UIPasteboard.general.string=text;copying=false;toast="已复制 \(entries.count) 个对话"
        }
    }
    private static let relativeFormatter:RelativeDateTimeFormatter = {
        let f=RelativeDateTimeFormatter();f.locale=Locale(identifier:"zh_CN");f.unitsStyle = .short;return f
    }()

    private func relative(_ d: Date) -> String {
        let f=Self.relativeFormatter
        return f.localizedString(for: d, relativeTo: Date())
    }
}
