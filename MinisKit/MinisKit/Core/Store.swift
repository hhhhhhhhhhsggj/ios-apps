import Foundation
import Combine

/// 全局状态：provider 列表、当前选择、聊天记录、沙盒工作区
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var providers: [Provider] = []
    @Published var currentProviderID: UUID?
    @Published var messages: [ChatMessage] = []
    private(set) var listRevision:UInt64 = 0
    @Published var conversations: [Conversation] = [] { didSet { listRevision &+= 1 } }
    @Published var currentID = UUID()
    /// 最近一次使用的编程会话（持久化，重进编程页时恢复）
    @Published var codeCurrentID: UUID? {
        didSet {
            UserDefaults.standard.set(codeCurrentID?.uuidString, forKey: codeCurrentKey)
        }
    }
    /// 正在运行的会话 id：非 nil 时禁止切换会话 / 新建 / 删除 / 改模型，
    /// 新消息也只写进这个会话，避免「已发消息」串台。
    @Published private(set) var runTargetID: UUID?
    /// 是否处于「编程」上下文（enterCode / leaveCode / switchTo 自动维护）
    @Published var inCode = false
    @Published var busy = false {
        didSet {
            // 调用方没显式 beginRun() 时用 busy 兜底绑定，保证运行期间不串台
            if busy, runTargetID == nil { runTargetID = currentID }
            if busy {
                startRunAutosave()
            } else {
                runSaveTask?.cancel()
                runSaveTask = nil
                autoSaveTail = -1
                // 收尾存一次：ChatEngine 是直接改 messages[i].text 流式写入的，
                // 光靠 append 的防抖保存会丢掉最后一段正文
                saveMessages()
                saveCurrentMessages()
                saveConversations()
                runTargetID = nil
            }
        }
    }
    @Published var consoleLines: [ConsoleLine] = []
    @Published var commandID: UUID?
    @Published var statusText = ""
    /// 分享进来的文件/图片（由 ChatView 消费后清空）
    @Published var incomingFileText: String?
    @Published var incomingFileName: String?
    @Published var incomingImage: Data?

    private let providersKey = "providers.v1"
    private let currentKey   = "currentProvider.v1"
    private let codeCurrentKey = "code.current.v1"

    /// 会话列表文件
    private var conversationsURL: URL {
        let d = FileManager.default.urls(for: .documentDirectory,
                                        in: .userDomainMask)[0]
        return d.appendingPathComponent("conversations.json")
    }

    /// 旧版单会话文件（迁移用）
    private var messagesURL: URL {
        let d = FileManager.default.urls(for: .documentDirectory,
                                         in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(
            at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("messages.json")
    }
    private let archiveQueue = DispatchQueue(label: "lumo.conversation.archive", qos: .utility)
    private var saveTask: Task<Void, Never>?
    private var runSaveTask: Task<Void, Never>?
    private var archiveWritePending = false
    private var archivedConversationRevision: UInt64 = 0
    private var autoSaveTail = -1

    var current: Provider? {
        if isCodeConversation, let sel = CodeSessionStore.shared.selection(for: currentID),
           var selected = providers.first(where: { $0.id == sel.providerID }) {
            if let name = sel.model, !name.isEmpty { selected.model = name }
            return selected
        }
        return providers.first { $0.id == currentProviderID } ?? providers.first
    }

    // MARK: 上下文 / 运行锁（给 ChatEngine 与编程页共用）

    var currentConversation: Conversation? {
        conversations.first { $0.id == currentID }
    }

    /// 当前会话实际种类：chat / code / group。
    var currentKind: String {
        switch currentConversation?.kind {
        case "code": return "code"
        case "group": return "group"
        default: return "chat"
        }
    }

    var isCodeConversation: Bool { currentConversation?.kind == "code" }
    var isGroupConversation: Bool { currentConversation?.kind == "group" }

    /// 有任务在跑：会话、模型、权限都锁定
    var isRunningContext: Bool { busy || runTargetID != nil || commandID != nil }

    /// 运行锁定的目标会话（没在跑时为 nil）
    var runningID: UUID? { runTargetID }

    /// ChatEngine 开始一轮前调用（可选：busy 已自动兜底）
    func beginRun() {
        if runTargetID == nil { runTargetID = currentID }
    }

    /// ChatEngine 一轮结束后调用（可选：busy = false 已自动解绑）
    func endRun() { runTargetID = nil }

    /// 请求切换会话；运行中拒绝并返回 false
    @discardableResult
    func requestSwitch(_ id: UUID) -> Bool {
        guard !isRunningContext else { return false }
        switchTo(id)
        return true
    }

    /// 让 inCode 始终跟当前会话的真实 kind 一致
    func syncCodeFlag() {
        let code = isCodeConversation
        if inCode != code { inCode = code }
    }

    init() {
        load()
    }

    // MARK: 持久化

    func load() {
        if let d = UserDefaults.standard.data(forKey: providersKey),
           let list = try? JSONDecoder().decode([Provider].self, from: d) {
            providers = list
        } else {
            providers = [Provider()]
        }
        if let s = UserDefaults.standard.string(forKey: currentKey),
           let u = UUID(uuidString: s) {
            currentProviderID = u
        }
        if currentProviderID == nil { currentProviderID = providers.first?.id }
        loadConversations()
    }

    func save() {
        if let d = try? JSONEncoder().encode(providers) {
            UserDefaults.standard.set(d, forKey: providersKey)
        }
        UserDefaults.standard.set(currentProviderID?.uuidString, forKey: currentKey)
    }

    func addProvider(_ p: Provider) {
        providers.append(p)
        save()
    }

    func removeProvider(_ p: Provider) {
        Keychain.delete(p.keyRef)
        providers.removeAll { $0.id == p.id }
        if currentProviderID == p.id { currentProviderID = providers.first?.id }
        save()
    }

    func update(_ p: Provider) {
        if let i = providers.firstIndex(where: { $0.id == p.id }) {
            providers[i] = p
            save()
        }
    }

    @discardableResult
    func setReasoningEffort(_ raw: String?, source: String) -> String? {
        guard var p = current else { return nil }
        let old = p.reasoningEffort
        p.reasoningEffort = ReasoningEffortCatalog.wireValue(raw)
        update(p)
        let next = p.reasoningEffort ?? ReasoningEffortCatalog.defaultWord
        Console.shared.append(.output, "[思考强度] \(source)：\(old ?? ReasoningEffortCatalog.defaultWord) → \(next)")
        return p.reasoningEffort
    }

    func apiKey(for p: Provider) -> String {
        if let name=UserDefaults.standard.string(forKey:"lumo.binding."+p.id.uuidString),!name.isEmpty {
            return LumoVariable.read(name) ?? ""
        }
        return Keychain.get(p.keyRef) ?? ""
    }

    func setAPIKey(_ key: String, for p: Provider) {
        Keychain.set(key, for: p.keyRef)
    }

    // MARK: 聊天

    /// 追加一条消息。运行中只写进正在运行的会话，即使 currentID 被改也不会串台。
    func append(_ m: ChatMessage) {
        let target = runTargetID ?? currentID
        if target == currentID {
            messages.append(m)
        } else if let i = conversations.firstIndex(where: { $0.id == target }) {
            // 当前显示的不是运行会话：直接写进目标会话，不动 messages
            conversations[i].messages.append(m)
            conversations[i].updatedAt = Date()
        }
        scheduleSave()
    }

    func clearChat() {
        guard !isRunningContext else { return }
        messages.removeAll()
        savePoint(nil)
        saveMessages()
        saveCurrentMessages()
        saveConversations()
    }

    // MARK: 会话管理

    func loadConversations() {
        if let d = try? Data(contentsOf: conversationsURL),
           let v = try? JSONDecoder().decode([Conversation].self, from: d),
           !v.isEmpty {
            conversations = v.sorted { $0.updatedAt > $1.updatedAt }
            for i in conversations.indices {
                guard var point = conversations[i].checkpoint, !point.isPaused else { continue }
                var c = conversations[i]
                RunRecovery.reconcile(&c.messages, checkpoint: &point)
                point.elapsed += max(0, c.updatedAt.timeIntervalSince(point.started))
                point.phase = "paused"; c.checkpoint = point; conversations[i] = c
            }
            // 恢复上次用的编程会话（找不到就留给 enterCode 重新挑）
            if let s = UserDefaults.standard.string(forKey: codeCurrentKey),
               let u = UUID(uuidString: s),
               conversations.contains(where: { $0.id == u }) {
                codeCurrentID = u
            }
            let initial = conversations.first(where: { $0.kind != "code" }) ?? conversations[0]
            currentID = initial.id
            messages = initial.messages
            syncCodeFlag()
            return
        }
        // 迁移旧版单会话
        var migrated: [ChatMessage] = []
        if let d = try? Data(contentsOf: messagesURL),
           let v = try? JSONDecoder().decode([ChatMessage].self, from: d) {
            migrated = v
        }
        var c = Conversation(title: migrated.isEmpty ? "新对话" : "历史对话")
        c.messages = migrated
        conversations = [c]
        currentID = c.id
        messages = migrated
        syncCodeFlag()
        saveConversations()
    }

    /// 把当前对话里的工具调用痕迹全部清掉，只保留纯对话。
    /// 用于修复被孤儿 tool 消息污染、导致服务端 400 的历史。
    func repairCurrentMessages() -> (tools: Int, calls: Int) {
        guard !isRunningContext else { return (0, 0) }
        let before = messages.count
        var removedTools = 0
        var clearedCalls = 0
        var out: [ChatMessage] = []
        for var m in messages {
            if m.role == .tool {
                removedTools += 1
                continue
            }
            if m.role == .assistant && !m.toolCalls.isEmpty {
                clearedCalls += m.toolCalls.count
                m.toolCalls = []
                if m.text.isEmpty { m.text = "（这次的工具调用已清理）" }
            }
            out.append(m)
        }
        messages = out
        saveMessages()
        if let i = conversations.firstIndex(where: { $0.id == currentID }) {
            conversations[i].messages = out
            saveConversations()
        }
        return (removedTools, clearedCalls)
    }

    /// 从磁盘重新读对话列表（导入备份后用）
    func reloadConversations() {
        guard let d = try? Data(contentsOf: conversationsURL),
              let v = try? JSONDecoder().decode([Conversation].self, from: d),
              !v.isEmpty else { return }
        conversations = v.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 清空全部对话，只留一个新的空对话
    func wipeAllConversations() {
        var c = Conversation()
        c.title = "新对话"
        conversations = [c]
        currentID = c.id
        messages = []
        saveConversations()
    }

    // MARK: 编程会话（与普通对话分开）

    var chatConversations: [Conversation] { conversations.filter { $0.kind != "code" && $0.kind != "group" } }
    var groupConversations: [Conversation] { conversations.filter { $0.kind == "group" } }
    var codeConversations: [Conversation] { conversations.filter { $0.kind == "code" } }

    @discardableResult
    func newGroupConversation(title: String = "AI 群聊") -> UUID? {
        guard !isRunningContext else { return nil }
        saveCurrentMessages()
        var conversation = Conversation()
        conversation.title = title
        conversation.kind = "group"
        conversations.insert(conversation, at: 0)
        currentID = conversation.id
        messages = []
        syncCodeFlag()
        saveConversations()
        return conversation.id
    }

    @discardableResult
    func newCodeConversation() -> UUID? {
        guard !isRunningContext else { return nil }
        saveCurrentMessages()
        var c = Conversation()
        c.title = "新任务"
        c.kind = "code"
        conversations.insert(c, at: 0)
        codeCurrentID = c.id
        currentID = c.id
        messages = []
        syncCodeFlag()
        saveConversations()
        return c.id
    }

    /// 进入编程页时调用：切到最后一个编程会话（没有就新建）
    func enterCode() {
        guard !isRunningContext else { return }   // 运行中不切上下文
        if let id = codeCurrentID, conversations.contains(where: { $0.id == id }) {
            if currentID != id { switchTo(id) }
        } else if let c = conversations.first(where: { $0.kind == "code" }) {
            codeCurrentID = c.id
            if currentID != c.id { switchTo(c.id) }
        } else {
            newCodeConversation()
        }
        syncCodeFlag()
    }

    /// 回对话页时调用：如果当前是编程会话，切回最近的普通对话
    func leaveCode() {
        guard !isRunningContext else { return }   // 运行中不切上下文
        guard conversations.first(where: { $0.id == currentID })?.kind == "code" else {
            syncCodeFlag()
            return
        }
        if let c = conversations.first(where: { $0.kind != "code" }) {
            switchTo(c.id)
        } else {
            newConversation()
        }
        syncCodeFlag()
    }

    func newConversation() {
        guard !isRunningContext else { return }
        saveCurrentMessages()
        var c = Conversation()
        c.title = "新对话"
        conversations.insert(c, at: 0)
        currentID = c.id
        messages = []
        syncCodeFlag()
        saveConversations()
    }

    /// 复制指定对话为新对话，内容完全一致（保留 kind，编程会话仍然是编程会话）
    @discardableResult
    func duplicateConversation(_ id: UUID, activate: Bool = false) -> UUID? {
        guard !isRunningContext else { return nil }
        saveCurrentMessages()
        guard let src = conversations.first(where: { $0.id == id }) else { return nil }
        var c = Conversation()
        let base = src.title.trimmingCharacters(in: .whitespaces).isEmpty
            ? "对话" : src.title
        c.title = base + " · 分支"
        c.kind = src.kind
        c.messages = src.messages
        conversations.insert(c, at: 0)
        if activate {
            currentID = c.id
            messages = c.messages
        }
        // 模型选择也跟着分支走
        CodeSessionStore.shared.copy(from: id, to: c.id)
        syncCodeFlag()
        saveConversations()
        return c.id
    }

    /// 复制当前对话并切过去
    @discardableResult
    func branchConversation() -> UUID? {
        duplicateConversation(currentID, activate: true)
    }

    func switchTo(_ id: UUID) {
        guard id != currentID, conversations.contains(where: { $0.id == id }) else { return }
        guard !isRunningContext else { return }   // 运行中不切会话
        saveCurrentMessages()
        currentID = id
        messages = conversations.first { $0.id == id }?.messages ?? []
        if conversations.first(where: { $0.id == id })?.kind == "code" {
            codeCurrentID = id
        }
        syncCodeFlag()
        saveConversations()
    }

    func togglePin(_ id: UUID) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[i].pinned = !(conversations[i].pinned ?? false)
        saveConversations()
    }

    /// 批量删除
    func deleteConversations(_ ids: [UUID]) {
        guard !ids.isEmpty, !isRunningContext else { return }
        let set = Set(ids)
        conversations.removeAll { set.contains($0.id) }
        ids.forEach { CodeSessionStore.shared.drop(id: $0) }
        ids.forEach { GroupSessionStore.shared.drop($0) }
        ids.forEach { ReviewStore.shared.drop($0) }
        if conversations.isEmpty {
            var c = Conversation()
            c.title = "新对话"
            conversations = [c]
            currentID = c.id
            messages = []
        } else if set.contains(currentID) {
            currentID = conversations[0].id
            messages = conversations[0].messages
        }
        if let cid = codeCurrentID, set.contains(cid) {
            codeCurrentID = conversations.first { $0.kind == "code" }?.id
        }
        syncCodeFlag()
        saveConversations()
    }

    func deleteConversation(_ id: UUID) {
        guard !isRunningContext else { return }
        conversations.removeAll { $0.id == id }
        CodeSessionStore.shared.drop(id: id)
        GroupSessionStore.shared.drop(id)
        ReviewStore.shared.drop(id)
        if conversations.isEmpty {
            var c = Conversation()
            c.title = "新对话"
            conversations = [c]
            currentID = c.id
            messages = []
        } else if currentID == id {
            currentID = conversations[0].id
            messages = conversations[0].messages
        }
        if codeCurrentID == id {
            codeCurrentID = conversations.first { $0.kind == "code" }?.id
        }
        syncCodeFlag()
        saveConversations()
    }

    func renameConversation(_ id: UUID, to name: String) {
        if let i = conversations.firstIndex(where: { $0.id == id }) {
            conversations[i].title = name
            saveConversations()
        }
    }

    /// 把当前 messages 写回会话对象
    func saveCurrentMessages() {
        // 正在运行的会话不是当前会话时，不要把 messages 覆盖过去
        if let run = runTargetID, run != currentID { return }
        guard let i = conversations.firstIndex(where: { $0.id == currentID })
        else { return }
        conversations[i].messages = messages
        conversations[i].updatedAt = Date()
        let auto = conversations[i].title == "新对话" || conversations[i].title == "新任务"
        if auto, let first = messages.first(where: { $0.role == .user }),
           !first.text.isEmpty {
            conversations[i].title = conversations[i].autoTitle
        }
    }

    func saveConversations() {
        let snapshot = conversations, url = conversationsURL
        archiveQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: 旧接口（保留兼容）

    func loadMessages() {
        guard let d = try? Data(contentsOf: messagesURL),
              let v = try? JSONDecoder().decode([ChatMessage].self, from: d)
        else { return }
        messages = v
    }

    /// 运行期间每 2 秒补存一次流式正文（ChatEngine 直接改 messages[i].text，不走 append）
    private func startRunAutosave() {
        guard runSaveTask == nil else { return }
        autoSaveTail = -1
        runSaveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, let self, self.busy else { break }
                let tail = (self.messages.last?.text.count ?? 0)
                    + (self.messages.last?.reasoning?.count ?? 0)
                guard tail != self.autoSaveTail else { continue }
                self.autoSaveTail = tail
                self.saveMessages()
                self.saveCurrentMessages()
                self.saveConversations()
            }
        }
    }

    /// 防抖保存，避免每来一条工具结果就写盘
    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.saveMessages()
                self?.saveCurrentMessages()
                self?.saveConversations()
            }
        }
    }

    func saveMessages() {
        let snapshot = messages, url = messagesURL
        archiveQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - 控制台行

struct ConsoleLine: Identifiable, Equatable {
    enum Kind { case input, output, error }
    var id = UUID()
    var kind: Kind
    var text: String
}
