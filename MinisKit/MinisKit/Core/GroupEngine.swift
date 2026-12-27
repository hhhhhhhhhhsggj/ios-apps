import Foundation
import Combine

@MainActor
final class GroupEngine: ObservableObject {
    static let shared = GroupEngine()
    @Published private(set) var running = false
    private var task: Task<Void, Never>?
    private var runID = UUID()
    private var cancelled = false

    func start(_ state: AppState, topic: String) {
        guard !running, !state.isRunningContext else { return }
        let config = GroupSessionStore.shared.config(for: state.currentID)
        let members = config.normalizedMembers(config.members)
        guard !members.isEmpty else { state.append(.local("先添加至少一个群聊模型成员。", origin: "notice")); return }
        cancelled = false; running = true; state.busy = true; state.savePoint(RunCheckpoint())
        let token = UUID(); runID = token
        task = Task { [weak self] in
            guard let self else { return }
            await self.run(state, topic: String(topic.prefix(GroupKit.topicLimit)), config: config, members: members, token: token)
            guard self.runID == token else { return }
            self.running = false; self.task = nil; state.statusText = ""; state.busy = false; state.savePoint(nil)
        }
    }

    func interject(_ state: AppState, text: String) {
        guard running, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let config = GroupSessionStore.shared.config(for: state.currentID)
        let members = config.normalizedMembers(config.members)
        let id = state.currentID
        GroupSessionStore.shared.append(GroupTurn(round: GroupSessionStore.shared.turns[id.uuidString]?.count ?? 0,
                                                  memberName: "用户", text: text), to: id)
        state.append(.user("【群聊用户插话】\(String(text.prefix(GroupKit.topicLimit)))"))
        if let member = GroupKit.nextSpeaker(turns: GroupSessionStore.shared.turns[id.uuidString] ?? [], members: members, config: config) {
            state.statusText = "用户已插话，接下来由 \(member.name) 回应…"
        }
    }

    func stop(_ state: AppState) {
        guard running else { return }
        cancelled = true; runID = UUID(); task?.cancel(); task = nil; running = false
        state.busy = false; state.statusText = ""; state.append(.local("群聊已停止；已完成的发言已保留。", origin: "notice"))
    }

    private func run(_ state: AppState, topic: String, config: GroupConfig,
                     members: [GroupMember], token: UUID) async {
        let id = state.currentID
        for turnIndex in 0..<config.turns {
            guard runID == token, !cancelled, !Task.isCancelled, state.currentID == id else { return }
            if RunLedger.shared.over(id) { state.append(.local("群聊达到本会话 token 预算，已停止。", origin: "notice")); return }
            let existing = GroupSessionStore.shared.turns[id.uuidString] ?? []
            guard let member = GroupKit.nextSpeaker(turns: existing, members: members, config: config) else { return }
            guard let base = state.providers.first(where: { $0.id == member.providerID }) ?? state.current else {
                GroupSessionStore.shared.append(GroupTurn(round: turnIndex, memberID: member.id, memberName: member.name, text: "", failure: "模型不可用"), to: id)
                state.append(.local("\(member.name) 暂不可用，群聊停止。", origin: "notice")); return
            }
            var provider = base
            if let model = member.model, !model.isEmpty { provider.model = model }
            if provider.kind != .localGGUF && state.apiKey(for: provider).isEmpty {
                GroupSessionStore.shared.append(GroupTurn(round: turnIndex, memberID: member.id, memberName: member.name, text: "", failure: "缺少 API Key"), to: id)
                state.append(.local("\(member.name) 缺少 API Key，群聊停止。", origin: "notice")); return
            }
            state.statusText = "群聊 · \(member.name) 发言（\(turnIndex + 1)/\(config.turns)）"
            let history = GroupKit.userPrompt(topic: topic, turns: existing, speaker: member, config: config)
            let started = Date()
            do {
                let reply = try await LLMService.shared.chat(provider: provider, key: state.apiKey(for: provider),
                                                             system: GroupKit.rolePrompt(for: member, members: members, config: config, topic: topic),
                                                             messages: [.user(history)], tools: [])
                guard runID == token, !cancelled, !Task.isCancelled, state.currentID == id else { return }
                let text = String(GroupKit.plainText(reply.text).prefix(GroupKit.maxTextLimit))
                let item = GroupTurn(round: turnIndex, memberID: member.id, memberName: member.name, text: text)
                GroupSessionStore.shared.append(item, to: id)
                var bubble = ChatMessage.assistant(text); bubble.speaker = member.name; state.append(bubble)
                RunLedger.shared.record(id, provider, reply.usage, from: started, task: "AI 群聊 · \(member.name) · 第 \(turnIndex + 1) 轮")
                if item.saysDone { return }
            } catch {
                guard runID == token, !cancelled, !Task.isCancelled else { return }
                GroupSessionStore.shared.append(GroupTurn(round: turnIndex, memberID: member.id,
                                                          memberName: member.name, text: "", failure: error.localizedDescription), to: id)
                state.append(.local("群聊成员 \(member.name) 请求失败：\(error.localizedDescription)", origin: "error")); return
            }
        }
        if runID == token && !cancelled { state.append(.local("群聊达到 \(config.turns) 轮上限。", origin: "notice")) }
    }
}
