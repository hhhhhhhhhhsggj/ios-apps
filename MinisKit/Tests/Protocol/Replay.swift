import Foundation

@main struct ReplayCheck {
    static func main() async throws {
        let p = Provider(name: "DeepSeek", baseURL: "https://api.deepseek.com", model: "deepseek-flash")
        var first = ChatMessage.assistant("ok")
        first.reasoning = "fixture-a"
        first.reasoningScope = p.wireScope
        var call = ChatMessage.assistant("")
        call.reasoningScope = p.wireScope
        call.reasoning = "  fixture-b\n"
        call.toolCalls = [ToolCall(id: "x", name: "ai_say", arguments: #"{"text":"hello"}"#)]
        let messages: [ChatMessage] = [.user("test"), first, .user("test 2"), call, .local("note", origin: "manual"), .local("progress", origin: "ai_say"), ChatMessage(role: .tool, text: "done", toolCallID: "x")]
        let copy = try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode(messages))
        let history = LLMService.sanitize(copy.filter { $0.modelVisible })
        let llm = LLMService.shared
        let body = await llm.openAIMessages("", history, provider: p, hasTools: true)
        precondition(body.count == 5)
        precondition(body[1]["reasoning_content"] as? String == first.reasoning)
        precondition(body[3]["reasoning_content"] as? String == call.reasoning)
        precondition(body[4]["tool_call_id"] as? String == "x")
        precondition(body[4]["reasoning_content"] == nil)
        precondition(JSONSerialization.isValidJSONObject(body))
        let other = await llm.openAIMessages("", history, provider: Provider(), hasTools: true)
        precondition(other.allSatisfy { $0["reasoning_content"] == nil })
        var interrupted = call
        interrupted.toolCalls.append(ToolCall(id: "y", name: "fs_edit", arguments: "{}"))
        var cp = RunCheckpoint()
        cp.messageID = interrupted.id; cp.pendingIDs = ["y"]
        var paused = [ChatMessage.user("unit"), interrupted, ChatMessage(role: .tool, text: "saved", toolCallID: "x")]
        RunRecovery.reconcile(&paused, checkpoint: &cp)
        precondition(paused.count == 4 && paused[2].text == "saved" && paused[3].toolCallID == "y")
        precondition(cp.uncertain == ["fs_edit"] && !ChatMessage.system("已停止").modelVisible)
        precondition(LLMService.sanitize(paused) == paused)

        // MARK: 图片 / 截图 + 附件（三个协议一起验证）

        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0] + Array(repeating: 0x11, count: 16))
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 0x22, count: 16))
        precondition(LLMService.imageFormat(of: jpeg) == "image/jpeg")
        precondition(LLMService.imageFormat(of: png) == "image/png")
        precondition(LLMService.imageFormat(of: Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14])) == nil)

        // 未知别名和 deepseek-flash 默认允许发送。开关只作用于当前配置和模型。
        let flash = Provider(name: "Test", baseURL: "https://test.invalid", model: "deepseek-flash")
        var alias = flash; alias.model = "custom-alias"
        var another = flash; another.id = UUID()
        let d = UserDefaults.standard
        let k = LLMService.visionKey(flash)
        defer { d.removeObject(forKey:k) }
        precondition(LLMService.visionSupport(for: flash))
        d.set(false, forKey:k)
        precondition(!LLMService.visionSupport(for: flash))
        precondition(LLMService.visionSupport(for: alias) && LLMService.visionSupport(for: another))
        d.set(true, forKey:k)
        precondition(LLMService.visionSupport(for: flash))

        // 截图 + 文本附件同时存在：两部分都必须进请求
        var shot = ChatMessage.user("看这张截图和日志")
        shot.imageData = png
        shot.fileText = "ERROR line 3"
        shot.fileName = "build.log"
        let visionOpenAI = Provider(name: "OpenAI", baseURL: "https://api.openai.com", model: "gpt-4o-mini")
        let blindOpenAI = Provider(name: "DeepSeek", baseURL: "https://api.deepseek.com", model: "deepseek-chat")
        let offKey = LLMService.visionKey(blindOpenAI)
        d.set(false, forKey:offKey)
        defer { d.removeObject(forKey:offKey) }
        try LLMService.ensureImagesDeliverable([shot], provider:flash)
        let flashBody = await llm.openAIMessages("", [shot], provider:flash,hasTools:true)
        let blocks = flashBody.first?["content"] as? [[String:Any]]
        precondition(blocks?.count == 3 && blocks?[1]["type"] as? String == "image_url")
        let shotBody = await llm.openAIMessages("", [shot], provider: visionOpenAI, hasTools: false)
        let shotContent = shotBody.last?["content"]
        guard let parts = shotContent as? [[String: Any]] else {
            preconditionFailure("图文消息必须是 content 数组")
        }
        precondition(parts.count == 3)
        precondition(parts[0]["text"] as? String == "看这张截图和日志")
        let url = (parts[1]["image_url"] as? [String: Any])?["url"] as? String ?? ""
        precondition(url.hasPrefix("data:image/png;base64,"))
        precondition((parts[2]["text"] as? String ?? "").contains("build.log"))
        precondition((parts[2]["text"] as? String ?? "").contains("ERROR line 3"))
        precondition(JSONSerialization.isValidJSONObject(shotBody))

        // 不支持图像的模型：图片不发、附件照发，并明确说明图片未发送（不伪造）
        let blindBody = await llm.openAIMessages("", [shot], provider: blindOpenAI, hasTools: false)
        let blindText = blindBody.last?["content"] as? String ?? ""
        precondition(!blindText.contains("base64"))
        precondition(blindText.contains("看这张截图和日志"))
        precondition(blindText.contains("build.log") && blindText.contains("ERROR line 3"))
        precondition(blindText.contains("未发送"))
        // 直接调用 chat 前必须拦住：只能调用支持图像的模型
        var blocked = false
        do { try LLMService.ensureImagesDeliverable([shot], provider: blindOpenAI) }
        catch LLMError.unsupportedImage(_) { blocked = true }
        precondition(blocked)

        // Anthropic：并行工具结果合并进同一条 user 消息，图片按真实 MIME 发送，附件不丢
        let claude = Provider(kind: .anthropic, name: "Claude", baseURL: "https://api.anthropic.com", model: "claude-sonnet-4-20250514")
        var twoCalls = ChatMessage.assistant("")
        twoCalls.toolCalls = [ToolCall(id: "a1", name: "fs_read", arguments: #"{"path":"work/a.txt"}"#),
                              ToolCall(id: "a2", name: "fs_list", arguments: "{}")]
        let toolFirst = ChatMessage(role: .tool, text: "A", toolCallID: "a1")
        var toolSecond = ChatMessage(role: .tool, text: "B", toolCallID: "a2")
        toolSecond.toolName = "fs_list"
        let aHistory = LLMService.sanitize([shot, twoCalls, toolFirst, toolSecond, .user("继续说明")])
        let aBody = await llm.anthropicMessages(aHistory, provider: claude)
        precondition(aBody.allSatisfy { JSONSerialization.isValidJSONObject($0) })
        let aRoles = aBody.compactMap { $0["role"] as? String }
        precondition(aRoles == ["user", "assistant", "user"])
        let aBlocks = aBody[0]["content"] as? [[String: Any]] ?? []
        precondition(aBlocks.contains { ($0["type"] as? String) == "image" && (($0["source"] as? [String: Any])?["media_type"] as? String) == "image/png" })
        precondition(aBlocks.contains { ($0["text"] as? String ?? "").contains("ERROR line 3") })
        let aToolBlocks = aBody[2]["content"] as? [[String: Any]] ?? []
        precondition(aToolBlocks.count == 3)
        precondition(aToolBlocks[0]["type"] as? String == "tool_result" && aToolBlocks[0]["tool_use_id"] as? String == "a1")
        precondition(aToolBlocks[1]["type"] as? String == "tool_result" && aToolBlocks[1]["tool_use_id"] as? String == "a2")
        precondition(aToolBlocks[2]["type"] as? String == "text" && aToolBlocks[2]["text"] as? String == "继续说明")

        // Gemini：functionResponse 必须带回真实函数名，图片走 inline_data，附件文字保留
        let gem = Provider(kind: .gemini, name: "Gemini", baseURL: "https://generativelanguage.googleapis.com", model: "gemini-2.0-flash")
        let gTool = ChatMessage(role: .tool, text: #"{"ok":true}"#, toolCallID: "a2")
        let gHistory = LLMService.sanitize([shot, twoCalls, toolFirst, gTool])
        let gBody = await llm.geminiContents(gHistory, provider: gem)
        precondition(gBody.allSatisfy { JSONSerialization.isValidJSONObject($0) })
        let gRoles = gBody.compactMap { $0["role"] as? String }
        precondition(gRoles == ["user", "model", "user"])
        let gParts = gBody[0]["parts"] as? [[String: Any]] ?? []
        precondition(gParts.contains { ($0["inline_data"] as? [String: Any])?["mime_type"] as? String == "image/png" })
        precondition(gParts.contains { ($0["text"] as? String ?? "").contains("build.log") })
        let gToolParts = gBody[2]["parts"] as? [[String: Any]] ?? []
        let gNames = gToolParts.compactMap { ($0["functionResponse"] as? [String: Any])?["name"] as? String }
        precondition(gNames == ["fs_read", "fs_list"])

        print("Lumo replay checks passed")
    }
}
