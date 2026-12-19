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

    static func run(_ group: [ToolCall], specs: [ToolSpec]) async -> [ChatMessage] {
        await withTaskGroup(of: (Int, ChatMessage).self) { tasks in
            for (i, call) in group.enumerated() {
                tasks.addTask {
                    let start = ProcessInfo.processInfo.systemUptime
                    let out: String
                    if Task.isCancelled { out = "error: 已取消" }
                    else if let spec = specs.first(where: { $0.name == call.name }) {
                        if let err = validate(call, against: spec) { out = err }
                        else if ["ask_user", "install_app", "subagent_wait", "spawn_subagent", "python_exec", "script_run"].contains(call.name) {
                            out = await ToolRunner.shared.run(name: call.name, arguments: call.arguments)
                        } else {
                            out = await ToolRunner.shared.runWithTimeout(name: call.name, arguments: call.arguments)
                        }
                    } else { out = "error: 工具未启用或权限不足：\(call.name)" }
                    var message = ChatMessage(role: .tool, text: out.isEmpty ? "（无文本输出）" : out, toolName: call.name, toolCallID: call.id)
                    message.elapsedMS = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                    return (i, message)
                }
            }
            var ordered = [ChatMessage?](repeating: nil, count: group.count)
            for await (i, m) in tasks { ordered[i] = m }
            return ordered.compactMap { $0 }
        }
    }

    /// 不删本地消息。只压缩发给模型的旧长结果，最新一批保留原文。
    static func context(_ messages: [ChatMessage]) -> [ChatMessage] {
        guard let last = messages.lastIndex(where: { !$0.toolCalls.isEmpty }), last > 0 else { return messages }
        var output = messages
        for i in 0..<last where messages[i].role == .tool {
            let text = messages[i].text
            guard text.utf8.count > 24000 else { continue }
            output[i].text = String(text.prefix(3600)) + "\n…[较早结果已缩短，完整输出仍在本地消息；如需原文请按范围重新读取，不要重复写入]…\n" + String(text.suffix(800))
        }
        return output
    }
}
