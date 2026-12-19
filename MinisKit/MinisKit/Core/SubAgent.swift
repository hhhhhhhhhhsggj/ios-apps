import Foundation
import Combine

/// 子 agent：独立上下文、独立工具集、可并发、可取消
struct SubTask: Identifiable {
    enum State: String {
        case queued = "排队中"
        case running = "运行中"
        case done = "完成"
        case failed = "失败"
        case cancelled = "已取消"
    }

    var id = UUID()
    var title: String
    var prompt: String
    /// 允许该子 agent 使用的工具名；空表示全部可用
    var allowedTools: [String] = []
    /// 独立 provider，nil 表示继承主会话
    var providerID: UUID?
    var maxRounds: Int = ToolRounds.configured
    /// 子 agent 自己的思考强度（nil = 沿用 provider 设置）
    var reasoningEffort: String? = nil
    /// 子 agent 自己的思考预算 tokens（Anthropic / Gemini）
    var thinkingBudget: Int? = nil
    var state: State = .queued
    var transcript: [ChatMessage] = []
    var result: String = ""
    var startedAt = Date()
    var finishedAt: Date?

    var elapsed: TimeInterval {
        (finishedAt ?? Date()).timeIntervalSince(startedAt)
    }
}

@MainActor
final class SubAgentPool: ObservableObject {
    static let shared = SubAgentPool()

    @Published var tasks: [SubTask] = []
    /// 同时运行的子 agent 上限
    var concurrency = 3

    private var running: Set<UUID> = []

    // MARK: 提交

    @discardableResult
    func submit(_ t: SubTask) -> UUID {
        var task = t
        task.state = .queued
        tasks.append(task)
        pump()
        return task.id
    }

    func submitMany(_ list: [SubTask]) {
        for var t in list {
            t.state = .queued
            tasks.append(t)
        }
        pump()
    }

    func cancel(_ id: UUID) {
        if let i = tasks.firstIndex(where: { $0.id == id }) {
            if tasks[i].state == .queued {
                tasks[i].state = .cancelled
                tasks[i].finishedAt = Date()
            } else if tasks[i].state == .running {
                // 标记，让 loop 在下一轮检查退出
                tasks[i].state = .cancelled
                tasks[i].finishedAt = Date()
            }
        }
    }

    func clearFinished() {
        tasks.removeAll { $0.state == .done || $0.state == .failed || $0.state == .cancelled }
    }

    // MARK: 调度

    private func pump() {
        // 注意：这里必须同步把任务从 queued 移走，
        // 否则 while 会反复选中同一个 id，导致死循环 → 被系统杀进程
        while running.count < concurrency {
            guard let next = tasks.first(where: {
                $0.state == .queued && !running.contains($0.id)
            }) else { break }

            running.insert(next.id)
            if let i = tasks.firstIndex(where: { $0.id == next.id }) {
                tasks[i].state = .running
                tasks[i].startedAt = Date()
            }
            Task { await execute(next.id) }
        }
    }

    private func execute(_ id: UUID) async {
        defer {
            running.remove(id)
            pump()
        }
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].state = .running
        tasks[idx].startedAt = Date()

        let task = tasks[idx]

        // 解析 provider
        let st = AppState.shared
        let provider: Provider? = {
            if let pid = task.providerID {
                return st.providers.first { $0.id == pid }
            }
            return st.current
        }()
        guard let p = provider else {
            finish(id, .failed, "没有可用的 Provider")
            return
        }
        let key = st.apiKey(for: p)

        // 子 agent 的思考方式独立于主对话
        var sp = p
        if let re = task.reasoningEffort { sp.reasoningEffort = re }
        if let tb = task.thinkingBudget { sp.thinkingBudget = tb }

        // 筛工具：子 agent 不能递归派发，也不能弹窗阻塞主界面
        let forbidden: Set<String> = ["spawn_subagent", "ask_user",
                                      "subagent_wait", "subagent_list", "install_app", "share_file", "ai_say"]
        let base = ToolRunner.modelSpecs.filter { !forbidden.contains($0.name) && !$0.name.hasPrefix("dsh_web_") }
        let specs: [ToolSpec] = task.allowedTools.isEmpty
            ? base
            : base.filter { task.allowedTools.contains($0.name) }

        var msgs: [ChatMessage] = [.user(task.prompt)]
        update(id) { $0.transcript = msgs }

        let sys = """
        你是子 agent「\(task.title)」。
        你只负责完成被委派的任务，不要闲聊。
        可用工具：\(specs.map(\.name).joined(separator: ", "))。
        完成后用一句话总结你做了什么和结果。
        """

        var completed = 0
        while !Task.isCancelled {
            let active = ToolRounds.canCall(completed, limit: task.maxRounds) ? specs : []
            if tasks.first(where: { $0.id == id })?.state == .cancelled { return }
            do {
                let reply = try await LLMService.shared.chat(
                    provider: sp, key: key, system: sys,
                    messages: msgs, tools: active)

                if !reply.usage.isEmpty {
                    TokenStats.shared.record(UsageEntry(
                        provider: p.name, model: p.model,
                        prompt: reply.usage.prompt,
                        completion: reply.usage.completion,
                        cached: reply.usage.cached))
                }

                var am = ChatMessage(role: .assistant, text: reply.text)
                am.toolCalls = reply.toolCalls
                if !reply.reasoning.isEmpty { am.reasoning = reply.reasoning; am.reasoningScope = sp.wireScope }
                if !reply.text.isEmpty || !reply.toolCalls.isEmpty {
                    msgs.append(am)
                }
                update(id) { $0.transcript = msgs }

                if reply.toolCalls.isEmpty {
                    finish(id, .done, reply.text)
                    return
                }

                if active.isEmpty {
                    finish(id, .failed, "当前未提供工具，模型仍返回了工具调用")
                    return
                }
                completed += 1
                for tc in reply.toolCalls {
                    if tasks.first(where: { $0.id == id })?.state == .cancelled { return }
                    let allowed = active.contains { $0.name == tc.name }
                    let out = allowed
                        ? await ToolRunner.shared.run(name: tc.name, arguments: tc.arguments)
                        : "error: 工具 \(tc.name) 未授权给该子 agent"
                    msgs.append(ChatMessage(role: .tool, text: out,
                                            toolName: tc.name, toolCallID: tc.id))
                    update(id) { $0.transcript = msgs }
                }
            } catch {
                finish(id, .failed, error.localizedDescription)
                return
            }
        }
        finish(id, .cancelled, "已取消")
    }

    // MARK: 状态

    private func update(_ id: UUID, _ block: (inout SubTask) -> Void) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        block(&tasks[i])
    }

    private func finish(_ id: UUID, _ s: SubTask.State, _ result: String) {
        update(id) {
            $0.state = s
            $0.result = result
            $0.finishedAt = Date()
        }
    }
}

// MARK: - 供主 agent 调用的工具

extension ToolRunner {
    static let subAgentSpec = ToolSpec(
        name: "spawn_subagent",
        description: """
        派发一个独立子 agent 去完成子任务。子 agent 有自己的上下文和工具权限，\
        不会污染当前对话。可一次派发多个并行执行。适用于：并行抓多个网页、\
        批量生成多个文件、独立调研。
        """,
        parameters: [
            "title": ["type": "string", "description": "子任务简称"],
            "prompt": ["type": "string", "description": "完整的任务说明，子 agent 看不到当前对话"],
            "tools": ["type": "string", "description": "逗号分隔的允许工具名，留空用全部"],
            "max_rounds": ["type": "integer", "description": "最大循环轮数，默认 6"],
            "reasoning": ["type": "string",
                          "description": "子 agent 的思考强度：none/low/medium/high，留空沿用当前模型设置。简单任务用 low 更快更省"],
            "thinking_budget": ["type": "integer",
                                "description": "子 agent 的思考预算 tokens（Claude/Gemini 用），留空沿用"]
        ],
        required: ["title", "prompt"])
}
