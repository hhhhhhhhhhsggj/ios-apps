import SwiftUI

@MainActor
struct ReviewSettingsSheet: View {
    let conversationID: UUID
    let worker: Provider?
    let providers: [Provider]
    @Environment(\.dismiss) private var dismiss
    @State private var config = ReviewConfig()

    private var candidates: [Provider] {
        providers.filter { candidate in
            guard let worker else { return true }
            return candidate.wireScope != worker.wireScope
        }
    }

    private var selectedReviewerID: UUID? {
        candidates.first { $0.id == config.reviewerProviderID }?.id ?? candidates.first?.id
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("双模型交叉审阅") {
                    Toggle("执行后让另一个模型审阅", isOn: $config.enabled)
                    Text("作者模型先完成任务；只有成功产出的答复才会被审阅（出错、被打断、达到预算上限或群聊都不审阅）。审阅模型只看请求、答复和文件相对路径，不获得工具权限，不能修改会话。发现明确问题时最多回送修改要求 3 轮。作用于下一次任务。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("审阅模型") {
                    if candidates.isEmpty {
                        Text("请在设置 → 管理 AI 服务商另加一个模型配置。当前作者：\(worker?.name ?? "未选择")")
                            .foregroundStyle(.orange)
                    } else {
                        Picker("审阅者", selection: Binding(get: { selectedReviewerID ?? conversationID }, set: { config.reviewerProviderID = $0 })) {
                            ForEach(candidates) { p in Text("\(p.name) · \(p.model)").tag(p.id) }
                        }
                        Stepper("最多审阅轮数：\(config.rounds)", value: $config.maxRounds, in: 1...3)
                    }
                }
                Section {
                    Text("审阅失败、输出格式错误或审阅轮数用尽时会停止复核；不会把审阅意见当成已执行，也不会授予审阅模型工具权限。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("双模型审阅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        config.reviewerProviderID = selectedReviewerID
                        ReviewStore.shared.set(config, for: conversationID)
                        dismiss()
                    }.disabled(config.enabled && candidates.isEmpty)
                }
            }
            .onAppear { config = ReviewStore.shared.config(for: conversationID) }
        }
    }
}

@MainActor
struct GroupChatSetupSheet: View {
    let conversationID: UUID
    let providers: [Provider]
    let start: (GroupConfig) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var config = GroupConfig(enabled: true)
    @State private var topic = ""
    @State private var selected: [UUID] = []

    /// 按当前选择组装配置：同名 provider 自动区分开，保证每个选中的模型都能进群（上限 4 个）
    private func composed() -> GroupConfig {
        var out = config
        out.enabled = true
        out.brief = topic
        var used = Set<String>()
        var list: [GroupMember] = []
        for id in selected.prefix(GroupConfig.maxMembers) {
            guard let provider = providers.first(where: { $0.id == id }) else { continue }
            var name = GroupMember.cleanLine(provider.name, limit: GroupMember.nameLimit)
            if name.isEmpty { name = String(provider.model.prefix(GroupMember.nameLimit)) }
            if name.isEmpty {name="成员"}
            // At most used.count collisions; always reserve space for the suffix before clipping.
            let choices = (1...(used.count+1)).map { index -> String in
                let suffix = index == 1 ? "" : " \(index)"
                return String(name.prefix(GroupMember.nameLimit - suffix.count)) + suffix
            }
            guard let candidate=choices.first(where:{!used.contains($0.lowercased())}) else {continue}
            used.insert(candidate.lowercased())
            var member = config.members.first(where:{$0.providerID == id}) ?? GroupMember(name:candidate,role:"成员",providerID:id)
            member.name = candidate
            list.append(member)
            if list.count >= GroupConfig.maxMembers { break }
        }
        out.members = list
        return out
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("群聊任务") {
                    TextField("目标（例如：审查方案并指出风险）", text: $topic, axis: .vertical).lineLimit(2...5)
                    Stepper("轮流发言上限：\(config.turns)", value: $config.maxTurns, in: 2...10)
                }
                Section("群聊成员（最多 4 个，按顺序轮流）") {
                    ForEach(providers) { provider in
                        Toggle(isOn: Binding(get: { selected.contains(provider.id) }, set: { enabled in
                            if enabled {
                                if !selected.contains(provider.id), selected.count < GroupConfig.maxMembers { selected.append(provider.id) }
                            } else { selected.removeAll { $0 == provider.id } }
                        })) {
                            VStack(alignment: .leading) {
                                Text(provider.name)
                                Text(provider.model).font(.caption).foregroundStyle(.secondary)
                            }
                        }.disabled(!selected.contains(provider.id) && selected.count >= GroupConfig.maxMembers)
                    }
                    Text("已选 \(selected.count)/4 · 按勾选顺序发言。只发送纯文本，不执行工具。云端成员会收到话题与讨论记录，可能产生费用。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("保存群聊配置") {
                    GroupSessionStore.shared.save(composed(), for: conversationID)
                    dismiss()
                }.disabled(selected.isEmpty)
                if providers.isEmpty { Text("请先在设置中添加模型配置。").foregroundStyle(.secondary) }
                else if selected.count < 2 { Text("至少选择两个模型。需要时先在「管理 AI 服务商」添加第二个配置。").foregroundStyle(.secondary) }
                Button("新建群聊并开始") {
                    let ready = composed()
                    start(ready)
                    dismiss()
                }.buttonStyle(.borderedProminent).disabled(selected.count < 2 || topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .navigationTitle("多模型群聊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onAppear {
                config = GroupSessionStore.shared.config(for: conversationID)
                topic = config.brief
                let available = Set(providers.map(\.id))
                selected = Array(config.members.compactMap(\.providerID).filter{available.contains($0)}.prefix(GroupConfig.maxMembers))
                if selected.isEmpty, let first = providers.first(where: { $0.id == AppState.shared.currentProviderID }) ?? providers.first {
                    selected = [first.id]
                }
            }
        }
    }
}
