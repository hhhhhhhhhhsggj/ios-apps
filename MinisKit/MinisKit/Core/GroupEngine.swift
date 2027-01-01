import Foundation
import Combine

/// 群聊主循环：一次只有一个人说话，只做纯文本请求（不带任何工具）。
/// 开始 / 续话 / 停止都从群聊会话自己的配置与记录恢复，不碰普通对话。
@MainActor
final class GroupEngine: ObservableObject {
    static let shared = GroupEngine()
    @Published private(set) var running = false
    private var task: Task<Void, Never>?
    private var runID = UUID()
    private var cancelled = false

    /// 开始群聊：topic 为空表示沿用配置里的目标（等同续话）。
    /// 换了新目标视为新一轮讨论，会清掉旧的发言记录。
    func start(_ state: AppState, topic: String) {
        if LumoAgentPolicy.localOnly { state.append(.local("本机 Agent 模式暂停群聊，请先关闭本机模式。", origin: "notice")); return }
        guard !state.isRunningContext else { return }
        guard state.isGroupConversation else {
            state.append(.local("当前不是群聊会话，先新建 AI 群聊。", origin: "notice")); return
        }
        let id = state.currentID
        var config = GroupSessionStore.shared.config(for: id)
        let members = GroupConfig.cleanMembers(config.members)
        guard !members.isEmpty else {
            state.append(.local("先添加至少一个群聊模型成员。", origin: "notice")); return
        }
        let typed = GroupKit.singleLine(topic, limit: GroupKit.topicLimit)
        let goal = typed.isEmpty ? config.brief : typed
        guard !goal.isEmpty else {
            state.append(.local("先填写群聊目标再开始。", origin: "notice")); return
        }
        if config.brief != goal {
            // 新目标：重新开一轮，避免和旧话题的记录混在一起
            config.brief = goal
            GroupSessionStore.shared.save(config, for: id)
            GroupSessionStore.shared.reset(id)
        }
        launch(state, id: id, config: config, members: members, topic: goal)
    }

    /// 续话：从已保存的发言接着聊。没有目标或没有成员时给出提示，不静默失败。
    func resume(_ state: AppState) {
        if LumoAgentPolicy.localOnly { state.append(.local("本机 Agent 模式暂停群聊，请先关闭本机模式。", origin: "notice")); return }
        guard !state.isRunningContext else { return }
        guard state.isGroupConversation else {
            state.append(.local("当前不是群聊会话，先新建 AI 群聊。", origin: "notice")); return
        }
        let id = state.currentID
        let config = GroupSessionStore.shared.config(for: id)
        let members = GroupConfig.cleanMembers(config.members)
        guard !members.isEmpty else {
            state.append(.local("先添加至少一个群聊模型成员。", origin: "notice")); return
        }
        let goal = config.brief
        guard !goal.isEmpty else {
            state.append(.local("先填写群聊目标再开始。", origin: "notice")); return
        }
        launch(state, id: id, config: config, members: members, topic: goal)
    }

    /// 用户插话：先记进群聊记录；正在跑就等下一轮回应，没在跑就用现有目标接着聊。
    func interject(_ state: AppState, text: String) {
        if LumoAgentPolicy.localOnly { state.append(.local("本机 Agent 模式暂停群聊，请先关闭本机模式。", origin: "notice")); return }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, state.isGroupConversation else { return }
        let id = state.currentID
        let turns = GroupSessionStore.shared.turns[id.uuidString] ?? []
        GroupSessionStore.shared.append(GroupTurn(round: turns.count, memberName: "用户", text: clean), to: id)
        state.append(.user("【群聊用户插话】\(GroupKit.truncate(clean, limit: GroupKit.topicLimit))"))
        if running {
            let config = GroupSessionStore.shared.config(for: id)
            let seen = GroupSessionStore.shared.turns[id.uuidString] ?? []
            if let member = GroupKit.nextSpeaker(turns: seen, members: config.members, config: config) {
                state.statusText = "用户已插话，接下来由 \(member.name) 回应…"
            } else {
                state.statusText = "用户已插话…"
            }
            return
        }
        if GroupSessionStore.shared.config(for: id).brief.isEmpty {
            var config = GroupSessionStore.shared.config(for: id)
            config.brief = clean
            GroupSessionStore.shared.save(config, for: id)
        }
        resume(state)
    }

    /// 停止：取消当前任务，保留已完成的发言，并清掉运行标记。
    func stop(_ state: AppState) {
        guard running || task != nil else { return }
        cancelled = true
        runID = UUID()
        task?.cancel()
        task = nil
        running = false
        state.statusText = ""
        if state.busy { state.busy = false }
        if state.checkpoint != nil { state.savePoint(nil) }
        state.append(.local("群聊已停止；已完成的发言已保留，可以继续让成员接着说。", origin: "notice"))
    }

    // MARK: - 运行

    private func launch(_ state: AppState, id: UUID, config: GroupConfig,
                        members: [GroupMember], topic: String) {
        cancelled = false
        running = true
        state.busy = true
        state.savePoint(RunCheckpoint())
        let token = UUID()
        runID = token
        task = Task { [weak self] in
            guard let self else { return }
            await self.run(state, id: id, topic: topic, config: config, members: members, token: token)
            guard self.runID == token else { return }
            self.running = false
            self.task = nil
            state.statusText = ""
            state.busy = false
            if state.checkpoint != nil { state.savePoint(nil) }
        }
    }

    private func run(_ state: AppState, id: UUID, topic: String, config: GroupConfig,
                     members: [GroupMember], token: UUID) async {
        func alive() -> Bool {
            runID == token && !cancelled && !Task.isCancelled && state.currentID == id
        }
        for step in 0..<config.turns {
            guard alive() else { return }
            if RunLedger.shared.over(id) {
                state.append(.local("群聊达到本会话 token 预算，已停止。", origin: "notice")); return
            }
            let existing = GroupSessionStore.shared.turns[id.uuidString] ?? []
            guard let member = GroupKit.nextSpeaker(turns: existing, members: members, config: config) else { return }
            guard let base = member.providerID.flatMap({ id in state.providers.first(where:{ $0.id == id }) }) ?? (member.providerID == nil ? state.current : nil) else {
                GroupSessionStore.shared.append(GroupTurn(round: existing.count, memberID: member.id,
                                                          memberName: member.name, text: "", failure: "模型不可用"), to: id)
                state.append(.local("\(member.name) 暂不可用，群聊停止。", origin: "notice")); return
            }
            let provider = base
            if provider.kind != .localGGUF && state.apiKey(for: provider).isEmpty {
                GroupSessionStore.shared.append(GroupTurn(round: existing.count, memberID: member.id,
                                                          memberName: member.name, text: "", failure: "缺少 API Key"), to: id)
                state.append(.local("\(member.name) 缺少 API Key，群聊停止。", origin: "notice")); return
            }
            state.statusText = "群聊 · \(member.name) 发言（\(step + 1)/\(config.turns)）"
            let history = GroupKit.userPrompt(topic: topic, turns: existing, speaker: member, config: config)
            let system = GroupKit.rolePrompt(for: member, members: members, config: config, topic: topic)
            let started = Date()
            do {
                // 群聊只发纯文本：不带任何工具定义，也不回传推理过程
                let reply: LLMReply = try await LLMService.shared.chat(provider: provider,
                                                                       key: state.apiKey(for: provider),
                                                                       system: system,
                                                                       messages: [.user(history)],
                                                                       tools: [])
                guard alive() else { return }
                let text = GroupKit.truncate(GroupKit.plainText(reply.text), limit: GroupKit.maxTextLimit)
                let item = GroupTurn(round: existing.count, memberID: member.id, memberName: member.name, text: text)
                GroupSessionStore.shared.append(item, to: id)
                if text.isEmpty && item.failure == nil {
                    state.append(.local("\(member.name) 这一轮没有给出正文。", origin: "notice"))
                } else {
                    var bubble = ChatMessage.assistant(text)
                    bubble.speaker = member.name
                    bubble.at = Date()
                    state.append(bubble)
                }
                RunLedger.shared.record(id, provider, reply.usage, from: started,
                                        task: "AI 群聊 · \(member.name) · 第 \(step + 1) 轮")
                if item.saysDone {
                    state.append(.local("\(member.name) 表示没有更多补充，群聊结束；可继续插话让成员接着说。",
                                        origin: "notice"))
                    return
                }
                await Task.yield()
            } catch {
                guard alive() else { return }
                let reason = GroupMember.cleanLine(error.localizedDescription, limit: 160)
                GroupSessionStore.shared.append(GroupTurn(round: existing.count, memberID: member.id,
                                                          memberName: member.name, text: "", failure: reason), to: id)
                state.append(.local("群聊成员 \(member.name) 请求失败：\(reason)", origin: "error")); return
            }
        }
        guard alive() else { return }
        state.append(.local("群聊达到 \(config.turns) 轮上限；可以继续插话让成员接着说。", origin: "notice"))
    }
}
