import SwiftUI

/// 手动入口不启动模型，不伪装成模型生成的回复，也不打断正在执行的工具组。
@MainActor
struct LocalSayView: View {
    @ObservedObject private var st = AppState.shared
    @State private var draft = ""
    @State private var lastID: UUID?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    private var clean: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canUndo: Bool { lastID != nil && lastID == st.messages.last?.id && !st.isRunningContext }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    LumoIconTile(symbol: "text.bubble.fill", gradient: [LumoTheme.indigo, LumoTheme.violet], size: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(st.currentConversation?.title ?? "当前对话").font(.headline).lineLimit(1)
                        Text("手动插入 · 不调用模型 · 不消耗额度").font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    TextField("要显示在助手一侧的文字…", text: $draft, axis: .vertical)
                        .lineLimit(4...12).focused($focused)
                    Divider()
                    HStack {
                        Button("填入示例") { draft = "你好！这里是我的自定义开场白。" }
                        Spacer()
                        Text("\(clean.count) 字").monospacedDigit().foregroundStyle(.secondary)
                    }.font(.footnote)
                }.padding().lumoCard(radius: 20, tint: LumoTheme.indigo)
                if !clean.isEmpty {
                    Label("气泡预览", systemImage: "eye").font(.caption).foregroundStyle(.secondary)
                    Text(clean).frame(maxWidth: .infinity, alignment: .leading)
                        .padding().lumoCard(radius: 17, tint: LumoTheme.violet)
                }
                Button {
                    guard !st.isRunningContext, !clean.isEmpty else { return }
                    let note = ChatMessage.local(clean, origin: "manual")
                    st.append(note)
                    lastID = note.id
                    draft = ""; focused = false
                } label: {
                    Label("插入当前对话", systemImage: "plus.bubble.fill").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(clean.isEmpty || st.isRunningContext)
                if st.isRunningContext {
                    Text("请等本轮任务结束再插入。").font(.footnote).foregroundStyle(.orange)
                } else if canUndo {
                    HStack {
                        Label("已插入", systemImage: "checkmark.circle.fill").foregroundStyle(.teal)
                        Spacer()
                        Button("撤销") {
                            guard canUndo, let last = st.messages.last else { return }
                            if draft.isEmpty { draft = last.text }
                            st.messages.removeLast(); st.scheduleSave(); lastID = nil
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Label("手动与自动的区别", systemImage: "info.circle").font(.subheadline.bold())
                    Text("这里插入的是带“手动插入”标记的本地气泡，不会发给模型。要让 AI 看见你的要求，请从普通输入框发送。")
                    Text("让 AI 自己汇报进度时，可以说：“先用 ai_say 发一句开始检查，再列出工作区文件。”这需要标准或完全权限，工具轮数不能为 0。语音朗读请用 speak。")
                }.font(.footnote).foregroundStyle(.secondary)
            }.padding(18)
        }.scrollDismissesKeyboard(.interactively)
        .background { LumoAuraBackground().ignoresSafeArea() }
        .navigationTitle("插入消息 · ai_say").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
    }
}
