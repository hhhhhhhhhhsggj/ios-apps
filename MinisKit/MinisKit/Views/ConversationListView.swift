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

    private var filtered: [Conversation] {
        let k = query.trimmingCharacters(in: .whitespaces).lowercased()
        var list = listed
        if !k.isEmpty {
            list = list.filter { c in
                c.title.lowercased().contains(k)
                || c.messages.contains { $0.text.lowercased().contains(k) }
            }
        }
        // 置顶优先，其次按更新时间
        return list.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned }
            return a.updatedAt > b.updatedAt
        }
    }

    var body: some View {
        NavigationStack {
            List(selection: selectionBinding) {
                if !selecting {
                    Section {
                        Button {
                            st.newConversation()
                            dismiss()
                        } label: {
                            Label("新建对话", systemImage: "square.and.pencil")
                                .fontWeight(.medium)
                        }
                        Button {
                            selecting = true
                            picked.removeAll()
                        } label: {
                            Label("选择多个", systemImage: "checkmark.circle")
                        }
                    }
                }

                Section {
                    ForEach(filtered) { c in
                        if selecting {
                            content(c).tag(c.id)
                        } else {
                            Button {
                                st.switchTo(c.id)
                                dismiss()
                            } label: {
                                content(c)
                            }
                            .contextMenu { menu(c) }
                            .swipeActions {
                                Button(role: .destructive) {
                                    confirmDelete = c
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("\(listed.count) 个对话")
                        if !toast.isEmpty {
                            Spacer()
                            Text(toast).foregroundStyle(.tint)
                        }
                    }
                }
            }
            .environment(\.editMode,
                         .constant(selecting ? EditMode.active : EditMode.inactive))
            .searchable(text: $query, prompt: "搜对话内容")
            .navigationTitle(selecting ? "已选 \(picked.count)" : "对话")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background { LumoAuraBackground().ignoresSafeArea() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selecting {
                        Button(picked.count == listed.count ? "取消全选" : "全选") {
                            if picked.count == listed.count {
                                picked.removeAll()
                            } else {
                                picked = Set(listed.map(\.id))
                            }
                        }
                        .font(.footnote)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if selecting {
                        Button("完成") {
                            selecting = false
                            picked.removeAll()
                        }
                        .fontWeight(.medium)
                    } else {
                        Button("关闭") { dismiss() }
                    }
                }
                if selecting {
                    ToolbarItem(placement: .bottomBar) {
                        HStack(spacing: 24) {
                            Button {
                                copyPicked()
                            } label: {
                                Label("复制", systemImage: "doc.on.doc")
                            }
                            .disabled(picked.isEmpty)

                            Button(role: .destructive) {
                                confirmBatch = true
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            .disabled(picked.isEmpty)
                        }
                    }
                }
            }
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
        return HStack(spacing: 11) {
            LumoIconTile(symbol: c.isPinned ? "pin.fill" : "bubble.left.fill",
                         gradient: current
                            ? [LumoTheme.blue, LumoTheme.violet]
                            : [Color(white: 0.66), Color(white: 0.50)],
                         size: 30)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if c.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                    }
                    if c.id == st.currentID {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                    }
                    Text(c.title)
                        .font(.system(size: 14,
                                      weight: c.id == st.currentID ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Text(c.preview)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Text(relative(c.updatedAt))
                    .font(.system(size: 10))
                    .foregroundStyle(.quaternary)
            }
            Spacer(minLength: 0)

            Text("\(c.messages.count)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(current ? LumoTheme.violet : Color.secondary.opacity(0.6))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background {
                    Capsule().fill(current
                                   ? AnyShapeStyle(LumoTheme.violet.opacity(0.13))
                                   : AnyShapeStyle(Color.primary.opacity(0.05)))
                }
        }
        .padding(.vertical, 4)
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
            if let u = ChatArchiveStore.exportMarkdown(c) {
                ShareBus.shared.share(u)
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
        let text = listed
            .filter { picked.contains($0.id) }
            .map { c in
                "# \(c.title)\n" + c.messages.map { m in
                    (m.role == .user ? "用户：" : "助手：") + m.text
                }.joined(separator: "\n")
            }
            .joined(separator: "\n\n———\n\n")
        UIPasteboard.general.string = text
        toast = "已复制 \(picked.count) 个"
    }

    private func relative(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }
}
