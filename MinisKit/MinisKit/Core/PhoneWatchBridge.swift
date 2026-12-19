import Foundation
import WatchConnectivity
import Combine

/// iPhone 端：接收手表的提问，转给 ChatEngine；也可把模型密钥一键推到手表
@MainActor
final class PhoneWatchBridge: NSObject, ObservableObject {
    static let shared = PhoneWatchBridge()

    @Published var state: String = "未同步"
    @Published var syncedAt: Date?
    @Published var watchPaired = false
    @Published var watchInstalled = false

    private var session: WCSession?

    func activate() {
        guard WCSession.isSupported() else {
            state = "此设备不支持"
            return
        }
        let s = WCSession.default
        s.delegate = self
        s.activate()
        session = s
    }

    /// 把已配置密钥的 Provider 一键推到手表
    func pushConfig() {
        guard let s = session, s.activationState == .activated else {
            state = "手表连接未激活，先在手表上打开 Lumo"
            return
        }

        let st = AppState.shared
        var list: [[String: Any]] = []
        var keys: [String: String] = [:]

        for p in st.providers {
            let k = st.apiKey(for: p)
            guard !k.isEmpty else { continue }
            var d: [String: Any] = [
                "id": p.id.uuidString,
                "name": p.name,
                "kind": p.kind.rawValue,
                "base": p.baseURL,
                "model": p.model
            ]
            if let t = p.temperature { d["temperature"] = t }
            if let m = p.maxTokens { d["maxTokens"] = m }
            list.append(d)
            keys[p.id.uuidString] = k
        }

        guard !list.isEmpty else {
            state = "没有已填写密钥的 Provider"
            return
        }

        let ctx: [String: Any] = [
            "type": "config",
            "providers": list,
            "keys": keys,
            "at": Date().timeIntervalSince1970
        ]

        do {
            try s.updateApplicationContext(ctx)
            // 保险：未激活/未安装时也排进队列
            if !s.isReachable {
                try? s.transferUserInfo(ctx)
            }
            syncedAt = Date()
            state = "已同步 \(list.count) 个模型"
        } catch {
            state = "同步失败：\(error.localizedDescription)"
        }
    }

    func clearWatchState() {
        state = "未同步"
        syncedAt = nil
    }

    /// 把手表的提问交给 AI
    private func handleAsk(_ text: String,
                           reply: @escaping ([String: Any]) -> Void) {
        let st = AppState.shared

        Task { @MainActor in
            guard !st.busy, !st.isCodeConversation else { reply(["type":"reply", "error":"请在手机端返回空闲对话"]); return }
            let before = st.messages.count
            st.append(.user("（来自手表）" + text))
            st.busy = true

            guard let p = st.current, !st.apiKey(for: p).isEmpty else {
                st.busy = false
                reply(["type": "reply", "error": "手机端还没配置模型"])
                return
            }

            await ChatEngine.shared.runExternal(st, provider: p)

            st.busy = false
            let newMsgs = st.messages.dropFirst(before)
            let answer = newMsgs.last(where: { $0.role == .assistant })?.text
                ?? "（没有回复）"
            reply(["type": "reply", "text": String(answer.prefix(600))])
        }
    }
}

extension PhoneWatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in
            self.watchPaired = session.isPaired
            self.watchInstalled = session.isWatchAppInstalled
            if let e = error { self.state = e.localizedDescription }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.watchPaired = session.isPaired
            self.watchInstalled = session.isWatchAppInstalled
        }
    }

    nonisolated func session(_ session: WCSession,
                             didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        guard message["type"] as? String == "ask",
              let text = message["text"] as? String, !text.isEmpty else {
            replyHandler(["type": "reply", "error": "格式错误"])
            return
        }
        Task { @MainActor in
            self.handleAsk(text, reply: replyHandler)
        }
    }

    nonisolated func session(_ session: WCSession,
                             didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard userInfo["type"] as? String == "ask",
              let text = userInfo["text"] as? String else { return }
        Task { @MainActor in
            self.handleAsk(text) { r in
                try? session.transferUserInfo(r)
            }
        }
    }
}
