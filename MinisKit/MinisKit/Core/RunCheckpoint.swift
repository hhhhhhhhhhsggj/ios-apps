import Foundation

struct RunCheckpoint: Codable, Equatable {
    var runKey: UUID? = UUID()
    var started = Date()
    var elapsed: TimeInterval = 0
    var completed = 0
    var round = 0
    var pending: [String] = []
    var pendingIDs: [String] = []
    var uncertain: [String] = []
    var last: String = ""
    var messageID: UUID?
    var phase = "running"
    var isPaused: Bool { phase != "running" }
}

/// Missing results are never replayed automatically. Keep completed siblings in request order.
enum RunRecovery {
    static func reconcile(_ messages: inout [ChatMessage], checkpoint: inout RunCheckpoint) {
        guard let id = checkpoint.messageID, let i = messages.firstIndex(where: { $0.id == id }) else { return }
        let msg = messages[i]
        if msg.toolCalls.isEmpty {
            if msg.text.isEmpty { messages.remove(at: i) }
            else { messages[i].localOrigin = "partial" }
        } else {
            var end = i + 1
            var results: [String:ChatMessage] = [:]
            while end < messages.count && messages[end].role == .tool {
                if let key = messages[end].toolCallID { results[key] = messages[end] }
                end += 1
            }
            let paired = msg.toolCalls.map { call -> ChatMessage in
                if let actual = results[call.id] { return actual }
                let begun = checkpoint.pendingIDs.contains(call.id)
                if begun && !checkpoint.uncertain.contains(call.name) { checkpoint.uncertain.append(call.name) }
                let info = begun ? "未收到完成回执，结果未知。请先验证，禁止直接重复写入或执行。" : "本次尚未执行。"
                return ChatMessage(role: .tool, text: "error: " + info, toolName: call.name, toolCallID: call.id)
            }
            messages.replaceSubrange((i+1)..<end, with: paired)
        }
        checkpoint.messageID = nil
        checkpoint.pending = []; checkpoint.pendingIDs = []
    }
}
