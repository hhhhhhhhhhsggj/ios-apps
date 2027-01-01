import SwiftUI
import Combine

/// AI 向用户提问的通道：模型调用 ask_user 时，界面弹出选择卡，等用户选完再继续
@MainActor
final class AskBus: ObservableObject {
    static let shared = AskBus()

    struct Question: Identifiable {
        let id = UUID()
        var prompt: String
        var options: [String]
        var multiSelect: Bool = false
        var allowOther: Bool = true
    }

    @Published var pending: Question?
    @Published var answered: String?

    private var waiter: CheckedContinuation<String, Never>?

    func ask(_ q: Question) async -> String {
        // 同一时间只处理一个
        if waiter != nil { return "error: 已有一个问题在等待回答" }
        guard !Task.isCancelled else { return "(用户取消了回答)" }
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: "(用户取消了回答)"); return }
                waiter = continuation
                pending = q
            }
        }, onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.pending?.id == q.id else { return }
                self.cancel()
            }
        })
    }

    func submit(_ text: String) {
        answered = text
        waiter?.resume(returning: text)
        waiter = nil
        pending = nil
    }

    func cancel() {
        submit("(用户取消了回答)")
    }
}

// MARK: - 提问卡

@MainActor
struct AskCard: View {
    let q: AskBus.Question
    @State private var picked: Set<String> = []
    @State private var other = ""
    @State private var showOther = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Image(systemName: "questionmark.bubble.fill")
                        .foregroundStyle(.tint)
                    Text("模型想确认一下")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                Text(q.prompt)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)

                if q.options.count > 2 || q.multiSelect {
                    VStack(spacing: 8) {
                        ForEach(q.options, id: \.self) { opt in
                            Button {
                                if q.multiSelect {
                                    if picked.contains(opt) { picked.remove(opt) } else { picked.insert(opt) }
                                } else { AskBus.shared.submit(opt) }
                            } label: {
                                HStack {
                                    Text(opt).font(.subheadline); Spacer()
                                    if q.multiSelect { Image(systemName: picked.contains(opt) ? "checkmark.square.fill" : "square").foregroundStyle(.tint) }
                                }.padding(.horizontal,14).padding(.vertical,12).frame(maxWidth:.infinity)
                                    .background(Color(.secondarySystemBackground),in:RoundedRectangle(cornerRadius:11,style:.continuous))
                            }.buttonStyle(.plain)
                        }
                    }
                } else { Spacer(minLength:0) }
                if q.allowOther {
                    if showOther || q.options.isEmpty {
                        HStack { TextField("其它…",text:$other).textFieldStyle(.roundedBorder)
                            Button("发送") { let t=other.trimmingCharacters(in:.whitespacesAndNewlines);if !t.isEmpty { AskBus.shared.submit(t) } }.buttonStyle(.borderedProminent) }
                    } else { Button { showOther=true } label: { Label("其它（自己填）",systemImage:"pencil").font(.footnote) } }
                }
                if q.multiSelect { Button { let t=picked.joined(separator:"、");AskBus.shared.submit(t.isEmpty ? "(未选)" : t) } label: { Text("确认").frame(maxWidth:.infinity) }.buttonStyle(.borderedProminent).disabled(picked.isEmpty) }
                Spacer(minLength:0)
            }

            .padding(20)
            .navigationTitle("需要你决定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("跳过") { AskBus.shared.cancel() }
                        .foregroundStyle(.secondary)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .safeAreaInset(edge:.bottom,spacing:0) {
            if !q.multiSelect && q.options.count == 2 {
                HStack(spacing:12) {
                    Button(q.options[1]) { AskBus.shared.submit(q.options[1]) }.buttonStyle(.bordered).frame(maxWidth:.infinity)
                    Button(q.options[0]) { AskBus.shared.submit(q.options[0]) }.buttonStyle(.borderedProminent).frame(maxWidth:.infinity)
                }.padding(.horizontal,18).padding(.top,10).padding(.bottom,8).background(.regularMaterial)
            }
        }
    }
}

// MARK: - 工具声明

extension ToolRunner {
    static let askSpec = ToolSpec(
        name: "ask_user",
        description: """
        当需要用户做决定、确认风险操作、或在几个方案中挑选时，用这个工具向用户提问。\
        会弹出选择卡，用户点完你才继续。options 用 | 分隔，2–4 个，按推荐顺序排；没有合适选项就留空，用户会直接打字回答。
        """,
        parameters: [
            "question": ["type": "string", "description": "要问的问题，一句话说清"],
            "options": ["type": "string", "description": "选项，用 | 分隔，2–4 个"],
            "multi": ["type": "boolean", "description": "是否允许选多个，默认 false"]
        ],
        required: ["question"])
}
