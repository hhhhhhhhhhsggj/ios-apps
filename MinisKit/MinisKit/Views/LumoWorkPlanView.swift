import SwiftUI
import Combine
import QuickLook

// MARK: - 工作台：计划任务 + 工作区产物（Floe 式任务产物中心）
//
// 导航由外层接管（外层已有 NavigationStack），这里只给页面本身：
//     LumoWorkPlanView()
// 只读 work/：点产物用 QuickLook 预览或用系统分享；点计划的「填入」只会写
// ChatEngine.shared.draft，不自动发送、不改 work/Notes.md、不覆盖非空草稿。

@MainActor
struct LumoWorkPlanView: View {
    @State private var artifacts: [LumoWorkArtifact] = []
    @State private var plans: [LumoWorkPlanItem] = []
    @State private var artifactNote = ""
    @State private var planNote = ""
    @State private var filter: LumoWorkKind?
    @State private var notice = ""
    @State private var preview: URL?
    @State private var loading = true
    @State private var incoming: String?
    @Environment(\.scenePhase) private var scenePhase

    private var shown: [LumoWorkArtifact] {
        guard let filter else { return artifacts }
        return artifacts.filter { $0.kind == filter }
    }

    var body: some View {
        List {
            if let incoming { shortcutSection(incoming) }
            LumoAgentWorkbenchLinks()
            planSection
            artifactSection
            LumoAgentCollabSection()
        }
        .navigationTitle("工作台")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .quickLookPreview($preview)
        .onReceive(NotificationCenter.default.publisher(for: LumoWorkHandoff.changed)) { _ in
            incoming = LumoWorkHandoff.peek()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { return }
            incoming = nil
            LumoWorkHandoff.clear()
        }
        .alert("提示", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) {
            Button("好", role: .cancel) {}
        } message: { Text(notice) }
    }

    // MARK: 来自快捷指令的提示词（只有 App 在前台才显示，不自动填入）

    @ViewBuilder
    private func shortcutSection(_ text: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text(text).foregroundStyle(.primary)
                Text("快捷指令带来，没有自动填入").font(.caption).foregroundStyle(.secondary)
            }
            Button("填入输入框") { fill(text) }
        } header: { Text("快捷指令") }
    }

    // MARK: 计划

    private var planSection: some View {
        Section {
            if plans.isEmpty {
                Text(planNote.isEmpty ? "work/Notes.md 里还没有「- [ ] 」计划。" : planNote)
                    .foregroundStyle(.secondary)
            }
            ForEach(plans) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.text).foregroundStyle(.primary)
                        Text("work/Notes.md 第 \(item.line) 行").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("填入") { fill(LumoWorkPlan.prompt(for: item)) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        } header: { Text("计划") } footer: {
            Text("「填入」只把提示词放进输入框，不会自动发送；work/Notes.md 和其中的勾选项不会被改动。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: 产物

    private var artifactSection: some View {
        Section {
            Picker("类型", selection: $filter) {
                Text("全部").tag(Optional<LumoWorkKind>.none)
                ForEach(LumoWorkKind.allCases) { kind in
                    Text(kind.title).tag(Optional(kind))
                }
            }
            if loading {
                Text("正在读取 work/ …").foregroundStyle(.secondary)
            } else if shown.isEmpty {
                Text(artifacts.isEmpty ? "work/ 里还没有产物。" : "这一类没有产物。").foregroundStyle(.secondary)
            }
            ForEach(shown) { item in artifactRow(item) }
        } header: { Text("产物") } footer: {
            if !artifactNote.isEmpty {
                Text(artifactNote).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func artifactRow(_ item: LumoWorkArtifact) -> some View {
        HStack(spacing: 10) {
            Button {
                if let url = item.url { preview = url } else { notice = "这个文件现在打不开：work/\(item.rel)" }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                    Text("\(item.rel) · \(WorkspaceFiles.sizeText(item.size)) · \(WorkspaceFiles.timeText(item.modified))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let url = item.url {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up").accessibilityLabel(Text("分享"))
                }
                .buttonStyle(.borderless)
            }
        }
    }

    // MARK: 动作

    /// 只写 ChatEngine.shared.draft，且草稿非空时绝不覆盖。
    private func fill(_ prompt: String) {
        let engine = ChatEngine.shared
        guard engine.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            notice = "输入框里已经有内容，没有覆盖。请先自己清空，再点一次「填入」。"
            return
        }
        engine.draft = prompt
        notice = "已填入输入框，还没有发送。请确认内容后自己点发送。"
    }

    /// 枚举与读 Notes.md 全部在后台线程，主线程只接结果。
    private func reload() async {
        let snapshot = await Task.detached(priority: .userInitiated) { LumoWorkReader.load() }.value
        artifacts = snapshot.artifacts
        plans = snapshot.plans
        artifactNote = snapshot.note
        planNote = snapshot.planNote
        loading = false
        incoming = LumoWorkHandoff.peek()
    }
}
