import Foundation
import Combine

/// 子 agent：独立上下文、独立工具集、可并发、可取消
///
/// 权限模型（最小授权）：
/// - 未显式申请工具 → 只能用「最小只读白名单」（AgentAuditKit.defaultReadOnly ∩ 用户权限）；
/// - 显式申请工具 → 与用户当前权限取交集，并剔除递归（spawn/wait/list）与绕权工具；
/// - 没有交集就是「没有工具」，绝不自动补工具或扩大权限；
/// - 唯一允许的写入是 fs_write / fs_edit，且只能写 work/ 内的文件；
/// - 每次工具调用、每轮模型 token、已核验的 work/ 交付文件都记在 SubTask 上，
///   主任务通过 `auditSummary` 读取，界面在任务页「审计清单」里展示。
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
    /// 显式申请的工具名；空表示走默认最小只读白名单
    var allowedTools: [String] = []
    /// 独立 provider，nil 表示继承主会话
    var parentRun: UUID?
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

    // MARK: 最小授权审计

    /// 实际授权给该子任务的工具（请求 ∩ 用户权限 ∩ 非禁用；未申请时 = 最小只读白名单）
    var effectiveTools: [String] = []
    /// 授权策略说明（为什么是这些工具 / 剔除了什么）
    var policy: String = ""
    /// 每个工具调用的名称、起止时间、耗时、状态、已核验的 work/ 交付文件
    var toolAudit: [AgentToolAudit] = []
    /// 每轮模型调用的 token
    var roundUsage: [AgentRoundUsage] = []
    /// 已核验的交付文件（work/ 相对路径，已去敏，按出现顺序去重）
    var deliverables: [String] { AgentAuditKit.uniqueDeliverables(toolAudit) }

    var elapsed: TimeInterval {
        (finishedAt ?? Date()).timeIntervalSince(startedAt)
    }

    /// 派发者（主任务）查询用的审计摘要：无绝对路径、无提示词、无工具原始输出
    var auditSummary: String {
        AgentAuditKit.summary(
            title: title,
            state: state.rawValue,
            elapsed: elapsed,
            policy: policy.isEmpty ? "最小只读白名单（未申请写权限，不能写文件）" : policy,
            allowed: effectiveTools,
            tools: toolAudit,
            rounds: roundUsage)
    }

    /// 界面列表用的紧凑审计行
    var auditLine: String {
        AgentAuditKit.compactLine(tools: toolAudit, rounds: roundUsage)
    }

    /// 是否被允许写 work/ 文件
    var canWrite: Bool { effectiveTools.contains { AgentAuditKit.writableTools.contains($0) } }
}

// MARK: - 派发便利构造与委派模板

extension SubTask {
    /// 派发便利构造：`tools` 为逗号分隔的工具申请（空 = 最小只读白名单）。
    /// `useTemplate = true` 时用 AgentAuditKit 的委派模板包装任务说明，子 agent 收到的提示词自带边界与完成标准。
    static func delegated(title: String,
                          prompt: String,
                          tools: String = "",
                          maxRounds: Int = ToolRounds.configured,
                          reasoning: String? = nil,
                          thinkingBudget: Int? = nil,
                          useTemplate: Bool = true) -> SubTask {
        let requested = AgentAuditKit.requestedTools(tools)
        var t = SubTask(title: title, prompt: prompt)
        t.allowedTools = requested
        t.maxRounds = maxRounds
        if let r = ReasoningEffortCatalog.sanitizeWord(reasoning) { t.reasoningEffort = r }
        if let b = thinkingBudget, b > 0 { t.thinkingBudget = b }
        if useTemplate {
            let preview = requested.isEmpty
                ? AgentAuditKit.defaultReadOnly
                : requested.filter { !AgentAuditKit.isBlocked($0) }
            t.prompt = AgentAuditKit.fillDelegation(title: title, prompt: prompt, tools: preview)
        }
        return t
    }
}

// MARK: - 可及时取消的异步竞速

/// 取消信号：取消后立刻返回，不等底层网络/工具收尾
enum AgentRaceResult<T: Sendable>: Sendable {
    case value(T)
    case cancelled
    case failure(String)
}

private actor AgentRaceBox<T: Sendable> {
    private var result: AgentRaceResult<T>?
    func set(_ r: AgentRaceResult<T>) { if result == nil { result = r } }
    func get() -> AgentRaceResult<T>? { result }
}

/// 用 @unchecked Sendable 包住工具清单等非 Sendable 入参，避免把警告带上主构建日志
private struct AgentChatInput: @unchecked Sendable {
    let provider: Provider
    let key: String
    let system: String
    let messages: [ChatMessage]
    let tools: [ToolSpec]
}

@MainActor
final class SubAgentPool: ObservableObject {
    static let shared = SubAgentPool()

    @Published var tasks: [SubTask] = []
    /// 同时运行的子 agent 上限
    var concurrency = 3

    private var running: Set<UUID> = []
    private var handles: [UUID: Task<Void, Never>] = [:]
    private var cancelledIDs: Set<UUID> = []

    // MARK: 权限计划

    /// 请求工具 ∩ 用户当前权限 ∩ 可用工具，剔除非禁用项；未申请 = 最小只读白名单
    func planTools(requested: [String]) -> (tools: [String], policy: String) {
        let level = ToolAccess.level
        let candidates = ToolRunner.modelSpecs.map(\.name)
        let permitted = Set(candidates.filter { ToolAccess.minimum($0) <= level })
        return AgentAuditKit.plan(requested: requested, candidates: candidates, permitted: permitted)
    }

    // MARK: 提交

    @discardableResult
    func submit(_ t: SubTask) -> UUID {
        var task = t
        task.state = .queued
        if task.providerID == nil, let pref = UserDefaults.standard.string(forKey: "lumo.routeChild"), let pid = UUID(uuidString: pref), AppState.shared.providers.contains(where: { $0.id == pid }) { task.providerID = pid }
        task.finishedAt = nil
        task.result = ""
        task.transcript = []
        task.toolAudit = []
        task.roundUsage = []
        let plan = planTools(requested: t.allowedTools)
        task.effectiveTools = plan.tools
        task.policy = plan.policy
        tasks.append(task)
        cancelledIDs.remove(task.id)
        pump()
        return task.id
    }

    func submitMany(_ list: [SubTask]) {
        for t in list { submit(t) }
    }

    /// 取消：状态立刻变成「已取消」，并打断执行任务的等待循环，让后续排队的任务马上开工
    func cancel(_ id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        switch tasks[i].state {
        case .queued:
            tasks[i].state = .cancelled
            tasks[i].finishedAt = Date()
        case .running:
            tasks[i].state = .cancelled
            tasks[i].finishedAt = Date()
        case .done, .failed, .cancelled:
            break
        }
        cancelledIDs.insert(id)
        handles[id]?.cancel()
        handles[id] = nil
        running.remove(id)
        if let t = tasks.first(where: { $0.id == id }) { AgentAuditStore.shared.save(t) }
        pump()
    }

    func cancelAll() {
        for t in tasks where t.state == .running || t.state == .queued {
            cancel(t.id)
        }
    }

    func clearFinished() {
        let doneIDs = Set(tasks.filter { $0.state == .done || $0.state == .failed || $0.state == .cancelled }.map(\.id))
        tasks.removeAll { doneIDs.contains($0.id) }
        for id in doneIDs {
            cancelledIDs.remove(id)
            handles[id] = nil
        }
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
            handles[next.id] = Task { await execute(next.id) }
        }
    }

    // MARK: 取消判定

    private func isCancelled(_ id: UUID) -> Bool {
        cancelledIDs.contains(id) || tasks.first(where: { $0.id == id })?.state == .cancelled
    }

    /// 把任意异步操作包成可及时取消：取消后立刻返回 .cancelled，不等底层收尾
    private func race<T: Sendable>(_ id: UUID,
                                   _ op: @escaping @Sendable () async throws -> T) async -> AgentRaceResult<T> {
        let box = AgentRaceBox<T>()
        let worker = Task.detached {
            do { await box.set(.value(try await op())) }
            catch { await box.set(.failure(error.localizedDescription)) }
        }
        defer { worker.cancel() }
        while true {
            if let r = await box.get() { return r }
            if Task.isCancelled || isCancelled(id) {
                worker.cancel()
                return .cancelled
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
    }

    // MARK: 执行

    private func execute(_ id: UUID) async {
        defer {
            running.remove(id)
            handles[id] = nil
            cancelledIDs.remove(id)
            pump()
        }
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        if isCancelled(id) { return }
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
        let key = p.kind == .localGGUF ? "" : st.apiKey(for: p)

        // 子 agent 的思考方式独立于主对话
        var sp = p
        if let re = task.reasoningEffort, sp.kind == .openAI { sp.reasoningEffort = ReasoningEffortCatalog.wireValue(re) }
        if let tb = task.thinkingBudget { sp.thinkingBudget = tb }

        // 最小授权：请求 ∩ 用户当前权限 ∩ 非禁用。执行前重算一次，权限变化立刻生效
        let plan = planTools(requested: task.allowedTools)
        let allowedNames = Set(plan.tools)
        let specs: [ToolSpec] = ToolRunner.modelSpecs.filter { allowedNames.contains($0.name) }
        update(id) {
            $0.effectiveTools = plan.tools
            $0.policy = plan.policy
        }

        var msgs: [ChatMessage] = [.user(task.prompt)]
        update(id) { $0.transcript = msgs }

        let sys = AgentAuditKit.systemPrompt(title: task.title, tools: plan.tools, policy: plan.policy)

        var completed = 0
        var round = 0
        while true {
            if isCancelled(id) { finish(id, .cancelled, "已取消"); return }
            let active = ToolRounds.canCall(completed, limit: task.maxRounds) ? specs : []
            round += 1

            let ledgerID = task.parentRun ?? task.id
            if RunLedger.shared.over(ledgerID) { finish(id, .failed, "达到任务用量上限"); return }
            let requestStart = Date()
            let input = AgentChatInput(provider: sp, key: key, system: sys, messages: msgs, tools: active)
            let raced = await race(id) {
                try await LLMService.shared.chat(provider: input.provider,
                                                 key: input.key,
                                                 system: input.system,
                                                 messages: input.messages,
                                                 tools: input.tools)
            }

            let reply: LLMReply
            switch raced {
            case .cancelled:
                finish(id, .cancelled, "已取消")
                return
            case .failure(let msg):
                finish(id, .failed, msg)
                return
            case .value(let r):
                reply = r
            }

            RunLedger.shared.record(ledgerID, sp, reply.usage, from: requestStart, task: "子任务 · " + String(id.uuidString.prefix(8)))
            // token：主任务统计 + 本子任务每轮记录
            if !reply.usage.isEmpty {
                TokenStats.shared.record(UsageEntry(
                    provider: p.name, model: p.model,
                    prompt: reply.usage.prompt,
                    completion: reply.usage.completion,
                    cached: reply.usage.cached))
            }
            update(id) {
                $0.roundUsage.append(AgentRoundUsage(round: round,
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
                if isCancelled(id) { finish(id, .cancelled, "已取消"); return }
                let out = await runTool(id: id, round: round, call: tc,
                                        allowed: allowedNames)
                if isCancelled(id) { finish(id, .cancelled, "已取消"); return }
                msgs.append(ChatMessage(role: .tool, text: out,
                                        toolName: tc.name, toolCallID: tc.id))
                update(id) { $0.transcript = msgs }
            }
        }
    }

    // MARK: 单次工具调用（最小授权 + 审计 + 落盘核验）

    private func runTool(id: UUID, round: Int, call tc: ToolCall,
                         allowed: Set<String>) async -> String {
        let started = Date()
        var rec = AgentToolAudit(round: round, name: tc.name, startedAt: started, finishedAt: started)
        let parsed = (try? JSONSerialization.jsonObject(with: Data(tc.arguments.utf8))) as? [String: Any] ?? [:]

        func deny(_ note: String) -> String {
            rec.status = .denied
            rec.note = AgentAuditKit.desensitize(note, limit: 120)
            rec.finishedAt = Date()
            appendAudit(id, rec)
            return "error: \(note)"
        }

        // 1) 白名单：不在本次授权清单里的工具直接拒绝，绝不临时放行
        guard allowed.contains(tc.name) else {
            return deny("工具 \(tc.name) 未授权给该子 agent；可用：\(allowedForMessage(id))")
        }

        // 2) 递归 / 交互 / 绕权：双重保险（计划阶段已剔除，这里再拦一次）
        if AgentAuditKit.isBlocked(tc.name) {
            return deny("工具 \(tc.name) 被策略禁用（\(AgentAuditKit.blockedReason(tc.name))）")
        }

        // 3) 写工具：只允许 work/ 内，且必须在授权清单里
        var pending: [(rel: String, expect: AgentPathExpect, before: AgentFileStamp, url: URL?)] = []
        if AgentAuditKit.writableTools.contains(tc.name) {
            let check = AgentAuditKit.writeTarget(for: tc.name, arguments: parsed)
            guard check.ok else { return deny(check.reason) }
            let url = ToolPath(parsed["path"] as? String ?? "").url
            let before = url.map { AgentFileStamp.read($0) } ?? AgentFileStamp()
            pending.append((rel: check.path, expect: .present, before: before, url: url))
        } else if tc.name == "fs_delete" || tc.name == "fs_move" || tc.name == "fs_copy"
                    || tc.name == "fs_mkdir" || tc.name == "download_file" {
            // 不在 authorized 里就不可能走到这里（已被禁用），保留显式拒绝以免将来放宽时漏掉
            return deny("子任务不允许使用 \(tc.name)")
        }

        // 4) 执行（默认接口 ToolRunner.shared.run）
        let parent = tasks.first(where: { $0.id == id })?.parentRun ?? id
        let raced = await race(id) {
            await RunScope.$id.withValue(parent) {
                await RunScope.$child.withValue(id) { await ToolRunner.shared.run(name: tc.name, arguments: tc.arguments) }
            }
        }
        rec.finishedAt = Date()

        let out: String
        switch raced {
        case .cancelled:
            rec.status = .cancelled
            rec.note = "取消时中断"
            appendAudit(id, rec)
            return "error: 已取消"
        case .failure(let msg):
            rec.status = .failed
            rec.note = AgentAuditKit.desensitize(msg, limit: 120)
            appendAudit(id, rec)
            return "error: \(msg)"
        case .value(let s):
            out = s
            if s.hasPrefix("error:") {
                rec.status = .failed
                rec.note = AgentAuditKit.desensitize(String(s.dropFirst("error:".count)), limit: 120)
            } else {
                rec.status = .ok
            }
        }

        // 5) 交付核验：工具说成功不算数，重新 stat 确认真的落盘（且只在 work/）
        if rec.status == .ok && !pending.isEmpty {
            let candidates: [(path: String, expect: AgentPathExpect,
                              before: AgentFileStamp, after: AgentFileStamp)] = pending.map { item in
                let after = item.url.map { AgentFileStamp.read($0) } ?? AgentFileStamp()
                return (path: item.rel, expect: item.expect, before: item.before, after: after)
            }
            let verified = AgentAuditKit.verify(candidates)
            rec.files = verified.files
            if !verified.notes.isEmpty {
                let note = verified.notes.joined(separator: "；")
                if verified.files.isEmpty {
                    rec.status = .failed
                    rec.note = AgentAuditKit.desensitize("工具声称成功但交付核验失败：" + note, limit: 120)
                } else {
                    rec.note = AgentAuditKit.desensitize(note, limit: 120)
                }
            }
        }

        appendAudit(id, rec)
        return out
    }

    private func allowedForMessage(_ id: UUID) -> String {
        let tools = tasks.first(where: { $0.id == id })?.effectiveTools ?? []
        return tools.isEmpty ? "无" : tools.joined(separator: ", ")
    }

    private func appendAudit(_ id: UUID, _ rec: AgentToolAudit) {
        update(id) { $0.toolAudit.append(rec) }
    }

    // MARK: 状态

    private func update(_ id: UUID, _ block: (inout SubTask) -> Void) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        block(&tasks[i])
    }

    private func finish(_ id: UUID, _ s: SubTask.State, _ result: String) {
        update(id) {
            if $0.state == .cancelled && s == .done {
                // 已取消就不再翻成「完成」或写入迟到的结果
                if $0.result.isEmpty { $0.result = "已取消" }
                if $0.finishedAt == nil { $0.finishedAt = Date() }
                return
            }
            $0.state = s
            $0.result = result
            $0.finishedAt = Date()
        }
        if let t = tasks.first(where: { $0.id == id }) {
            AgentAuditStore.shared.save(t)
        }
    }
}

// MARK: - 供主 agent 调用的工具

extension ToolRunner {
    static let subAgentSpec = ToolSpec(
        name: "spawn_subagent",
        description: """
        派发一个独立子 agent 去完成子任务。子 agent 有自己的上下文和最小工具权限：\
        不传 tools 时只能用最小只读白名单；传 tools 时与你当前的用户权限取交集，\
        递归派发与绕权工具一律禁用，写入只允许 work/ 内的 fs_write / fs_edit。\
        不会污染当前对话。可一次派发多个并行执行。
        """,
        parameters: [
            "title": ["type": "string", "description": "子任务简称"],
            "prompt": ["type": "string", "description": "完整的任务说明，子 agent 看不到当前对话"],
            "tools": ["type": "string", "description": "逗号分隔申请的工具名，留空 = 最小只读白名单"],
            "max_rounds": ["type": "integer", "description": "最大循环轮数，默认 6"],
            "reasoning": ["type": "string",
                          "description": "子 agent 的思考强度：default/none/minimal/low/medium/high/xhigh/ultra。留空沿用，扩展档位只在当前模型已探测接受时选用"],
            "thinking_budget": ["type": "integer",
                                "description": "子 agent 的思考预算 tokens（Claude/Gemini 用），留空沿用"]
        ],
        required: ["title", "prompt"])
}
