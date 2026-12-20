import Foundation

@MainActor extension AppState {
    var checkpoint: RunCheckpoint? { currentConversation?.checkpoint }

    func savePoint(_ point: RunCheckpoint?) {
        guard let i = conversations.firstIndex(where: { $0.id == currentID }) else { return }
        conversations[i].checkpoint = point
        saveCurrentMessages()
        saveConversations()
    }

    func pausePoint(failed: Bool = false) {
        guard var point = checkpoint else { return }
        RunRecovery.reconcile(&messages, checkpoint: &point)
        point.elapsed += max(0, Date().timeIntervalSince(point.started))
        point.phase = failed ? "failed" : "paused"
        savePoint(point)
    }
}
