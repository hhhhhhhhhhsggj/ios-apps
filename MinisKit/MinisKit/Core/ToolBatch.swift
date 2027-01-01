import Foundation

/// 串行边界：只并发连续、互不写入的查询，不把读取越过写入或交互。
enum ToolBatch {
    static let independent: Set<String> = ["github_search", "github_project", "github_file", "web_read", "web_search", "weather", "fs_list", "fs_tree", "fs_read", "fs_search", "image_info", "csv_preview", "json_tool", "text_transform", "diff_text"]

    static func groups(_ calls: [ToolCall]) -> [[ToolCall]] {
        var result = [[ToolCall]]()
        for c in calls {
            if independent.contains(c.name), let prev = result.last,
               prev.count < 3, let head = prev.first, independent.contains(head.name) {
                let slot = result.count - 1
                result[slot].append(c)
            } else { result.append([c]) }
        }
        return result
    }

    static func normalize(_ calls: [ToolCall]) -> [ToolCall] {
        var ids = Set<String>()
        return calls.map { c in
            var call = c
            if call.id.isEmpty || !ids.insert(call.id).inserted {
                call.id = "call_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
                ids.insert(call.id)
            }
            if call.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { call.arguments = "{}" }
            return call
        }
    }

    static func validate(_ call: ToolCall, against spec: ToolSpec) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8)) as? [String: Any] else {
            return "error: \(call.name) 的参数不是完整 JSON 对象；请缩短内容、分次操作。未执行。"
        }
        for k in spec.required {
            if call.name == "ai_say" && k == "text" && obj["message"] is String { continue }
            guard let value = obj[k], !(value is NSNull) else { return "error: \(call.name) 缺少参数 \(k)，必填：\(spec.required.joined(separator: ", "))。未执行。" }
            if let def = spec.parameters[k] as? [String: Any], def["type"] as? String == "string", !(value is String) {
                return "error: 参数 \(k) 必须为字符串。未执行。"
            }
        }
        return nil
    }

    /// 执行一组工具调用。
    ///
    /// - `owner`：发起这批调用的 assistant 消息 ID。它和每次调用的 `call.id` 一起组成
    ///   `LiveTraceScope.key(owner, call.id)`，通过 TaskLocal `LiveTraceScope.$key` 传下去，
    ///   工具实现（iSH Linux、Python…）读取后把真实输出实时追加到 `TerminalFeed`，
    ///   小窗据此跟随真实命令；调用结束立即释放这条实时尾巴。
    /// - `onResult` 每完成一个子结果就回调一次，携带**原始 group 里的下标**与结果消息（用于边跑边展示）。
    /// - 返回值仍然是原始顺序，与回调顺序无关。
    /// - 失败会先分类：只有「临时网络 / 超时 / 限流」且工具属于幂等公开只读查询时，才退避重试最多
    ///   `ToolFailure.maxRetries` 次；任务被取消（用户停止）立即停止；权限/参数/无匹配不重试，只附建议。
    ///   原始报错文本永远保留在最前面。
    static func run(_ group: [ToolCall], specs: [ToolSpec], owner: UUID = UUID(),
                    onResult: (@MainActor (Int, ChatMessage) -> Void)? = nil) async -> [ChatMessage] {
        await withTaskGroup(of: (Int, ChatMessage).self) { tasks in
            for (i, call) in group.enumerated() {
                let key = LiveTraceScope.key(owner, call.id)
                tasks.addTask {
                    // 每次调用都从干净的一条开始（恢复运行可能复用同一个键）
                    await MainActor.run { TerminalFeed.shared.finish(key) }
                    let message = await LiveTraceScope.$key.withValue(key) {
                        await perform(call, specs: specs)
                    }
                    // 调用结束（无论成功、失败还是被取消）：释放这条实时尾巴，小窗只显示已落库的结果
                    await MainActor.run { TerminalFeed.shared.finish(key) }
                    return (i, message)
                }
            }
            var ordered = [ChatMessage?](repeating: nil, count: group.count)
            for await (i, m) in tasks {
                ordered[i] = m
                await onResult?(i, m)
            }
            return ordered.compactMap { $0 }
        }
    }

    /// 单次工具执行 + 失败分类 + 有限退避重试，返回完整消息。
    static func perform(_ call: ToolCall, specs: [ToolSpec]) async -> ChatMessage {
        let start = ProcessInfo.processInfo.systemUptime
        let out = await outcome(call, specs: specs)
        var message = ChatMessage(role: .tool, text: out.isEmpty ? "（无文本输出）" : out, toolName: call.name, toolCallID: call.id)
        let duration = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        message.elapsedMS = duration
        await LumoAudit.shared.record(tool:call.name,ms:duration,ok:!ToolFailure.looksFailed(out))
        return message
    }

    /// 产生最终的文本结果（已含失败分类标注）。
    static func outcome(_ call: ToolCall, specs: [ToolSpec]) async -> String {
        let safe = ToolFailure.canRetry(tool: call.name)

        if Task.isCancelled {
            return ToolFailure.decorate("error: 已取消", kind: .cancelled, tool: call.name, retries: 0, retrySafe: safe)
        }
        guard let spec = specs.first(where: { $0.name == call.name }) else {
            let raw = "error: 工具未启用或权限不足：\(call.name)"
            return ToolFailure.decorate(raw, kind: .permission, tool: call.name, retries: 0, retrySafe: safe)
        }
        if let err = validate(call, against: spec) {
            return ToolFailure.decorate(err, kind: .arguments, tool: call.name, retries: 0, retrySafe: safe)
        }

        let interactive = ["linux_exec", "guestkit_exec", "ios_project", "remote_mcp_list", "remote_mcp_call", "qr_create", "pdf_merge", "pdf_extract", "pdf_render", "image_resize", "ask_user", "install_app", "subagent_wait", "spawn_subagent", "python_exec", "script_run"]
        var retries = 0
        var out = ""
        while true {
            if Task.isCancelled {
                // 用户停止：不再发起新的尝试
                if retries == 0 { out = "error: 已取消" }
                break
            }
            if interactive.contains(call.name) {
                out = await ToolRunner.shared.run(name: call.name, arguments: call.arguments)
            } else {
                out = await ToolRunner.shared.runWithTimeout(name: call.name, arguments: call.arguments)
            }
            guard let kind = ToolFailure.kind(of: out), kind.isTransient, safe,
                  retries < ToolFailure.retryLimit(for: kind), !Task.isCancelled else { break }
            retries += 1
            let wait = ToolFailure.backoff(attempt: retries, kind: kind)
            do { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            catch { break }   // 取消会把 sleep 打断，就此停止重试
        }

        // 用户停止：保留原始报错，并说明是中途停止而不是重试耗尽
        if Task.isCancelled, ToolFailure.looksFailed(out), !out.contains(ToolFailure.marker) {
            return out + "\n\n" + ToolFailure.marker + "已取消｜重试 \(retries) 次后按用户要求停止\n"
                + ToolFailure.adviceMarker + "已按用户要求停止，不要自动重试；等待用户新的指示。"
        }

        guard let kind = ToolFailure.kind(of: out) else { return out }
        return ToolFailure.decorate(out, kind: kind, tool: call.name, retries: retries, retrySafe: safe)
    }

    /// 保留本地回执。最新一轮超长的 Linux 日志只给模型首尾；保留退出码和尾部诊断。
    static func context(_ messages: [ChatMessage]) -> [ChatMessage] {
        guard let last = messages.lastIndex(where: { !$0.toolCalls.isEmpty }) else { return messages }
        var output = messages
        for i in last..<messages.count where messages[i].role == .tool {
            let m = messages[i]
            guard m.toolName == "linux_exec" || m.toolName == "guestkit_exec", m.text.utf8.count > 24_000 else { continue }
            let start = String(decoding:m.text.utf8.prefix(8192),as:UTF8.self)
            let end = String(decoding:m.text.utf8.suffix(12288),as:UTF8.self)
            output[i].text = start + "\n…[Linux 回执共 \(m.text.utf8.count) 字节，发给模型时略去中段。优先按行读取已有日志；不能重放写操作。]…\n" + end
        }
        for i in 0..<last where messages[i].role == .tool {
            let text = messages[i].text
            guard text.utf8.count > 24000 else { continue }
            output[i].text = String(text.prefix(3600)) + "\n…[较早结果已缩短，完整输出仍在本地消息；如需原文请按范围重新读取，不要重复写入]…\n" + String(text.suffix(800))
        }
        return output
    }
}
