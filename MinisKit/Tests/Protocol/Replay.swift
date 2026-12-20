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
        print("Lumo replay checks passed")
    }
}
