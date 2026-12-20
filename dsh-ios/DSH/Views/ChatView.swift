import SwiftUI

@MainActor
struct ChatView: View {
    @ObservedObject private var st = AppState.shared
    @State private var draft = ""
    @State private var running = false
    @FocusState private var focused: Bool

    private let systemPrompt = "你是 DSH，运行在 iPhone 上的助手。回答简洁，中文优先。"

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if st.messages.isEmpty {
                            emptyState
                        }
                        ForEach(st.messages) { m in
                            bubble(m).id(m.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .onChange(of: st.messages.count) { _, _ in
                    withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }

            inputBar
        }
        .background(Color(.systemBackground))
        .navigationTitle("DSH")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        st.clearMessages()
                    } label: {
                        Label("清空对话", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    // MARK: 空状态

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 34))
                .foregroundStyle(.tint)
            VStack(spacing: 4) {
                Text("DSH")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text("对话 · 插件 · 本地运行时")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if st.apiKey(for: st.current ?? Provider()).isEmpty {
                Text("先去「设置」填一个 API Key")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    // MARK: 气泡

    @ViewBuilder
    private func bubble(_ m: ChatMessage) -> some View {
        if m.role == .user {
            HStack {
                Spacer(minLength: 40)
                Text(m.text)
                    .font(.system(size: 15))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(Color.accentColor,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if let r = m.reasoning, !r.isEmpty {
                    ReasoningBox(text: r)
                }
                if !m.text.isEmpty {
                    Text(m.text)
                        .font(.system(size: 15))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(Color(.secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else if running && m.id == st.messages.last?.id {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.6)
                        Text("思考中…").font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 输入

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("说点什么…", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($focused)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            Button {
                if running { return }
                send()
            } label: {
                Image(systemName: running ? "hourglass.circle.fill" : "arrow.up.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(running ? Color.gray
                                     : (canSend ? Color.accentColor : Color(.tertiaryLabel)))
            }
            .disabled(!canSend || running)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: 发送

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let p = st.current else { return }

        let key = st.apiKey(for: p)
        guard !key.isEmpty else {
            st.append(.assistant("还没填 API Key。打开「设置」→ 点当前模型 → 填 Key。"))
            return
        }

        draft = ""
        focused = false
        st.append(.user(text))
        st.append(.assistant(""))
        let idx = st.messages.count - 1
        running = true
        st.busy = true

        Task {
            let history = Array(st.messages.dropLast())
            do {
                let reply = try await LLMService.shared.streamChat(
                    provider: p, key: key,
                    system: systemPrompt,
                    messages: history,
                    tools: []
                ) { t, r in
                    guard !t.isEmpty || !r.isEmpty else { return }
                    Task { @MainActor in
                        guard idx < st.messages.count else { return }
                        if !t.isEmpty { st.messages[idx].text += t }
                        if !r.isEmpty {
                            st.messages[idx].reasoning =
                                (st.messages[idx].reasoning ?? "") + r
                        }
                    }
                }
                if idx < st.messages.count {
                    st.messages[idx].text = reply.text
                    st.messages[idx].reasoning =
                        reply.reasoning.isEmpty ? nil : reply.reasoning
                    if reply.text.isEmpty {
                        st.messages[idx].text = "（没有返回内容）"
                    }
                }
            } catch {
                if idx < st.messages.count {
                    st.messages[idx].text = "⚠️ \(error.localizedDescription)"
                }
            }
            st.saveMessages()
            running = false
            st.busy = false
        }
    }
}

// MARK: - 思考折叠

struct ReasoningBox: View {
    let text: String
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { open.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "brain").font(.system(size: 9))
                    Text(open ? "收起思考" : "思考过程 · \(text.count) 字")
                        .font(.system(size: 11))
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if open {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.tertiarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}
