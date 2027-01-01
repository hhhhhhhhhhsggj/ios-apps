import Foundation
import Combine
import Network
import UIKit
import WebKit

/// Lumo 只在本机提供 MCP，且从不自动启动；每次启动只绑定一个本地 IPv4 地址。
/// 线程模型：监听、收包、HTTP 分帧、JSON 解析与回包序列化都在 `MCPTransport` 的
/// 私有串行队列上；主线程只处理「已经解析好的动作」，并在派发前复核 epoch 与连接身份。
/// 运行槽位只有一个：连接关闭、看门狗超时、显式取消都会立刻回收；迟到的回调按 token
/// 丢弃，所以同一次调用既不会被执行两次，也不会污染后来的调用。
@MainActor final class MCPServer: ObservableObject {
    static let shared = MCPServer()
    private init() {
        transport.deliver = { [weak self] events in
            Task { @MainActor in self?.handle(events) }
        }
    }
    struct Event: Identifiable {
        let id = UUID()
        let time = Date()
        let tool: String
        let result: String
    }
    struct Approval: Identifiable {
        let id = UUID()
        let tool: String
        let peer: String
        let arguments: String
        let expires = Date().addingTimeInterval(45)
    }
    @Published private(set) var starting = false
    @Published private(set) var endpoint: String?
    @Published private(set) var message = ""
    /// 最近一次忙碌/失败提示，纯内存，只给界面看。
    @Published private(set) var failure = ""
    @Published private(set) var events = [Event]()
    @Published private(set) var pending: Approval?
    @Published private(set) var activeTool: String?
    @Published private(set) var grants = Set<MCPGrant>()
    @Published private(set) var modelID = ""
    @Published private(set) var lan = false
    private let transport = MCPTransport()
    private var secret = ""
    private var authority = ""
    private var bindIP = ""
    private var listener: NWListener?
    private var epoch = UUID()
    private var browser: BrowserBus?
    /// 已接纳的连接：key → 对端地址。只在主线程读写。
    private var sockets = [UUID:String]()
    /// 已经发出（或正在发出）响应的连接：切后台时不要打断它们，避免客户端重放。
    private var answered = Set<UUID>()
    private var jobs = [UUID:Task<Void,Never>]()
    private var approval: CheckedContinuation<Bool,Never>?
    private var approvalTimer: Task<Void,Never>?
    private var running: UUID?
    private var callID = ""
    private var callReply: Any?
    private var origin = ""
    /// 运行槽位的身份：每次占用/回收都换新值，迟到回调对不上就什么都不做。
    private var runToken = UUID()
    private var runTimer: Task<Void,Never>?
    private var foreground = true
    /// 模型是否可用的内存缓存；渲染路径只读它，不再查磁盘。
    private var modelReady = false
    private var modelProbe: Task<Void,Never>?
    var tools: [MCPTool] {
        MCPTool.catalog(grants:grants, model: !modelID.isEmpty && modelReady)
    }
    var tokenForCopy: String? { endpoint == nil ? nil : secret }
    var active: Bool { listener != nil }
    func clearLog() { events.removeAll() }
    private func note(_ name: String, _ result: String) {
        // 合并：短时间内同样的记录只留一条，避免刷屏和反复刷新界面。
        if let first = events.first, first.tool == name, first.result == result, Date().timeIntervalSince(first.time) < 1 { return }
        events.insert(Event(tool:name, result:result), at:0)
        if events.count > 100 { events.removeLast() }
    }
    func allow(_ grant: MCPGrant, _ on: Bool) {
        guard on else {
            grants.remove(grant)
            if let pending, grant.names.contains(pending.tool) { resolve(pending.id, allow:false) }
            if grant == .web { releaseBrowser() }
            return
        }
        guard ToolAccess.level >= grant.minimum else { return }
        grants.insert(grant)
        if grant == .model { refreshModel() }
    }
    func selectModel(_ id: String) { if !active { modelID = id; refreshModel() } }

    /// 模型文件的探测放到后台队列；只在选择模型、授予授权或界面出现时调用。
    func refreshModel() {
        modelProbe?.cancel()
        let id = modelID
        let store = LocalModelStore.shared
        let directory = store.modelsDirectory
        var name: String?
        if let entry = store.entries.first(where: { $0.id == id }), case .installed = entry.status { name = entry.fileName }
        guard !id.isEmpty, let file = name else { modelReady = false; return }
        modelProbe = Task { @MainActor [weak self] in
            let ready = await Task.detached(priority:.utility) { () -> Bool in
                guard let url = LocalModelKit.safeChild(named: file, in: directory), LocalModelKit.isContained(url, in: directory) else { return false }
                return FileManager.default.fileExists(atPath: url.path)
            }.value
            guard let self, !Task.isCancelled, self.modelID == id else { return }
            if self.modelReady != ready { self.modelReady = ready }
        }
    }

    func start(port: UInt16, lanConfirmed: Bool = false) {
        guard !active, port == 0 || port >= 1024 else { return }
        let ip = lanConfirmed ? DevServerNetwork.privateIPv4Addresses().first : "127.0.0.1"
        guard let ip, let address = IPv4Address(ip) else { message = "没有可用的私有 Wi-Fi 地址"; return }
        let p = NWParameters.tcp
        p.includePeerToPeer = false
        p.requiredLocalEndpoint = .hostPort(host:.ipv4(address), port:NWEndpoint.Port(rawValue:port) ?? .any)
        let l: NWListener
        do { l = try NWListener(using:p) } catch { message = error.localizedDescription; return }
        let generation = UUID()
        epoch = generation; listener = l; starting = true; lan = lanConfirmed; message = ""; failure = ""
        bindIP = ip
        secret = DevServerCrypto.randomHex(byteCount:32)
        transport.start(listener: l, epoch: generation, allowLAN: lanConfirmed)
        refreshModel()
    }
    private func releaseBrowser() {
        browser?.webView.stopLoading(); browser?.webView.loadHTMLString("", baseURL:nil); browser = nil
    }
    func stop() {
        epoch = UUID(); listener?.cancel(); listener = nil
        endpoint = nil; secret = ""; authority = ""; bindIP = ""
        starting = false; lan = false; failure = ""
        if let pending { resolve(pending.id, allow:false) }
        for key in Array(sockets.keys) { close(key) }
        transport.stop()
        releaseBrowser(); grants.removeAll(); modelID = ""; modelReady = false; modelProbe?.cancel()
        note("MCP", "已停止，旧令牌失效")
    }
    func resolve(_ id: UUID, allow: Bool) {
        guard let item = pending, item.id == id else { return }
        let decision = allow && item.expires > Date() && foreground && UIApplication.shared.applicationState == .active
        let continuation = approval; approval = nil; pending = nil
        approvalTimer?.cancel(); approvalTimer = nil
        continuation?.resume(returning:decision)
    }
    private func ask(_ item: Approval) async -> Bool {
        guard !Task.isCancelled, pending == nil, foreground else { return false }
        return await withCheckedContinuation { continuation in
            approval = continuation; pending = item
            approvalTimer = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds:45_000_000_000) } catch { return }
                self?.resolve(item.id,allow:false)
            }
        }
    }

    /// 由 MinisKitApp 在 scenePhase 变成 .background / .active 时调用（.inactive 不调用，
    /// 所以短暂失活不会取消任何东西）。切后台只清理还没收完的连接和等待中的审批，
    /// 不会自动开启服务，也不会停止监听或轮换令牌；回前台时过期的审批直接作废，不再弹出。
    @MainActor func foregroundChanged(_ active: Bool) {
        foreground = active
        guard active else {
            if let pending { resolve(pending.id, allow:false) }
            // 只关「请求还没收完整」的连接；正在执行或已经答复的连接交给看门狗收尾。
            for key in Array(sockets.keys) where key != running && !answered.contains(key) { close(key) }
            return
        }
        if let pending, pending.expires <= Date() { resolve(pending.id, allow:false) }
    }

    // MARK: 传输队列回调（已经切回 MainActor）

    private func handle(_ batch: [MCPTransport.Event]) {
        for item in batch {
            switch item {
            case .state(let generation, let state):
                guard generation == epoch else { continue }
                switch state {
                case .ready:
                    guard let port = listener?.port?.rawValue else { stop(); message = "监听端口不可用"; continue }
                    authority = "\(bindIP):\(port)"
                    endpoint = "http://\(authority)/mcp"
                    starting = false
                    transport.adopt(epoch: generation, authority: authority, secret: secret)
                    note("MCP", lan ? "局域网已启动" : "本机已启动")
                case .waiting(let e), .failed(let e): stop(); message = e.localizedDescription
                case .cancelled: stop()
                default: break
                }
            case .opened(let generation, let key, let peer):
                guard generation == epoch, endpoint != nil else { transport.close(key); continue }
                guard sockets.count < 8 else { note("HTTP", "连接过多"); transport.close(key); continue }
                sockets[key] = peer
            case .closed(_, let key):
                close(key)
            case .refused(let generation, let status):
                guard generation == epoch else { continue }
                note("HTTP", "拒绝 · \(status)")
            case .action(let generation, let key, let peer, let action):
                guard generation == epoch, sockets[key] == peer else { close(key); continue }
                route(action, key, peer)
            }
        }
    }
    private func close(_ key: UUID) {
        if running == key { releaseSlot(runToken) }
        jobs.removeValue(forKey:key)?.cancel()
        answered.remove(key)
        sockets.removeValue(forKey:key)
        transport.close(key)
    }

    // MARK: 运行槽位

    private func claim(_ key: UUID, _ peer: String, _ request: Any, _ name: String) -> UUID {
        let token = UUID()
        runToken = token; running = key; origin = peer
        callID = requestKey(request); callReply = request; activeTool = name
        return token
    }
    /// 唯一回收入口：token 对不上说明槽位已经换了主人，迟到回调一律无效。
    private func releaseSlot(_ token: UUID) {
        guard runToken == token else { return }
        runToken = UUID(); runTimer?.cancel(); runTimer = nil
        running = nil; origin = ""; callID = ""; callReply = nil; activeTool = nil
        if let pending { resolve(pending.id, allow:false) }
    }
    private func armRunTimer(_ token: UUID, _ key: UUID, seconds: UInt64) {
        runTimer?.cancel()
        runTimer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds:seconds * 1_000_000_000) } catch { return }
            guard let self, self.runToken == token, self.running == key else { return }
            self.reclaim(token, key, reply: "error: 执行超时，Lumo 已停止等待；操作可能仍在收尾，请确认后再重试", failure: "工具执行超时，已回收运行槽位")
        }
    }
    /// 工具超时、客户端取消、界面取消共用：立刻放开槽位并给客户端一个明确答复；
    /// 工具本身即使不响应取消，结果也会因为 token 对不上被丢弃，不会被重放或写第二次。
    private func reclaim(_ token: UUID, _ key: UUID, reply text: String?, failure hint: String?) {
        guard runToken == token, running == key else { return }
        let id = callReply
        if let hint { failure = hint }
        releaseSlot(token)
        jobs.removeValue(forKey:key)?.cancel()
        if let id { send(.output(id, text ?? "error: 操作已取消"), key) } else { close(key) }
    }
    /// 界面「取消当前调用」：与超时、客户端取消走同一条回收路径。
    func cancelActive() {
        guard let key = running else { return }
        let token = runToken
        note("MCP", "已取消当前调用")
        reclaim(token, key, reply: "error: 已在 Lumo 中取消", failure: "已取消当前调用")
    }
    /// 单次执行的看门狗秒数：声明了 timeout 的工具按 timeout + 60（审批 45 加收尾），其余沿用 420 秒上限。
    private func budget(_ args: MCPWire.Object) -> UInt64 {
        if let requested = args["timeout"] as? Int, requested >= 1 { return UInt64(min(300, requested) + 60) }
        return 420
    }

    // MARK: 路由

    private func send(_ reply: MCPWire.Reply, _ key: UUID) {
        guard sockets[key] != nil else { return }
        answered.insert(key)
        transport.send(reply, for: key)
    }
    private func requestKey(_ id: Any) -> String { id is String ? "s:\(id)" : "n:\(id)" }
    private func route(_ action: MCPWire.Action, _ key: UUID, _ peer: String) {
        switch action {
        case .reply(let reply): send(reply,key)
        case .list(let id): send(.result(id,["tools":tools.map(\.definition)]),key)
        case .manual(let kind):
            guard foreground, !LumoShield.shared.locked, !LumoShield.shared.masking else {send(.init(403),key);return}
            let entries = tools
            let info: MCPWire.Object
            switch kind {
            case .schema: info = ["protocols": MCPWire.versions, "tools": entries.map(\.definition)]
            case .skill: info = ["name":"Lumo", "transport":"POST /mcp", "version":MCPWire.versions[0],
                                 "allowedTools": entries.map(\.name),"requiresApproval": entries.filter(\.needsApproval).map(\.name),
                                 "instructions":"Use initialize then tools/list. Only granted Lumo tools are available. Keep the app active. No system UI automation. Confirm before side effects and do not retry uncertain writes."]
            }
            send(.init(200,info),key)
        case .cancel(let id):
            if running != nil, origin == peer, callID == requestKey(id) { cancelRunningFromClient() }
            if sockets[key] != nil { send(.init(202),key) }
        case .call(let id, let name, let raw):
            guard let tool = tools.first(where:{ $0.name == name }) else {
                note("tools/call", "未授权或未知工具")
                send(.failure(id,-32602,"Unknown or disabled tool"),key); return
            }
            guard running == nil else {
                failure = "正在处理 \(activeTool ?? "其他调用")，新的请求已拒绝；可在本页取消当前调用"
                note("tools/call", "忙碌 · 已有调用")
                send(.output(id,"error: Lumo 正在处理其他工具调用"),key); return
            }
            guard let args = tool.validate(raw), let data = try? JSONSerialization.data(withJSONObject:args, options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]),
                  let text = String(data:data,encoding:.utf8) else {
                note(name,"参数被拒")
                send(.failure(id,-32602,"Invalid or out-of-scope arguments"),key)
                return
            }
            let token = claim(key, peer, id, name)
            let generation = epoch
            armRunTimer(token, key, seconds: budget(args))
            jobs[key] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.runToken == token { self.releaseSlot(token) }
                    if self.jobs[key] != nil { self.jobs[key] = nil }
                }
                guard self.sockets[key] != nil, !Task.isCancelled else { return }
                let result = await self.invoke(tool, args, text, peer, key, generation, token)
                guard self.epoch == generation, self.runToken == token, self.sockets[key] != nil, !Task.isCancelled else { return }
                self.note(name, result.hasPrefix("error:") ? "失败或拒绝" : "已返回")
                if result.hasPrefix("error:") { self.failure = "\(name)：\(result.dropFirst(6).prefix(160))" }
                self.send(.output(id,result),key)
            }
        }
    }
    /// 客户端发来 notifications/cancelled：不阻塞、不回复 202 之外的任何东西。
    private func cancelRunningFromClient() {
        guard let key = running else { return }
        let token = runToken
        note("MCP", "客户端已取消")
        reclaim(token, key, reply: nil, failure: nil)
    }

    private func invoke(_ tool: MCPTool, _ args: MCPWire.Object, _ text: String, _ peer: String, _ key: UUID, _ generation: UUID, _ token: UUID) async -> String {
        let name = tool.name
        let path = args["path"] as? String ?? ""
        var before: String?
        if tool.grant == .edit {
            before = await Task.detached(priority:.utility) { ActionJournal.fileState(path) }.value
            guard before != nil, epoch == generation, runToken == token, sockets[key] != nil, !Task.isCancelled else { return "error: 无法确认原文件状态" }
        }
        var nodeFile: Data?
        if tool.needsApproval {
            var preview = text
            if tool.grant == .node {
                guard let data = nodeSource(), let code = String(data:data,encoding:.utf8) else { return "error: main.js 不可读或大于 64KB" }
                nodeFile = data; preview = "Documents/node/main.js\n" + code
            } else if tool.grant == .web, let host = browser?.webView.url?.host {
                preview = "当前网站：\(host)\n" + text
            }
            let item = Approval(tool:name, peer:peer, arguments:preview)
            guard await ask(item) else { return "error: 请求被拒绝或确认已超时" }
            if let nodeFile, nodeFile != nodeSource() { return "error: main.js 已改变" }
            if let before {
                let changed = await Task.detached(priority:.utility) { ActionJournal.fileState(path) != before }.value
                guard !changed else { return "error: 文件已改变" }
            }
        }
        // 审批或取消之后必须重新核对：槽位没换人、连接还在、权限仍有效，才会真正执行，
        // 因此超时/取消之后才回来的确认不会触发第二次副作用。
        guard epoch == generation, runToken == token, sockets[key] != nil, !Task.isCancelled,
              tools.contains(where:{ $0.name == name }), tool.validate(args) != nil else { return "error: 权限已变化或调用已取消" }
        if tool.needsApproval && UIApplication.shared.applicationState != .active { return "error: 请保持 Lumo 前台" }
        note(name,"开始执行")
        return await perform(tool, args, text)
    }

    private func nodeSource() -> Data? {
        let url = NodeHost.shared.mainEntry
        guard let v = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              v.isRegularFile == true, v.isSymbolicLink != true, (v.fileSize ?? Int.max) <= 65_536 else { return nil }
        return try? Data(contentsOf:url)
    }

    private func perform(_ tool: MCPTool, _ args: MCPWire.Object, _ text: String) async -> String {
        switch tool.name {
        case "linux_status": return LinuxToolInfo.report()
        case "fs_list", "fs_read", "fs_search", "fs_write", "fs_edit", "guestkit_exec", "linux_exec", "python_exec":
            return await ToolRunner.shared.run(name:tool.name, arguments:text)
        case "node_run_main":
            let r = await NodeHost.shared.rerunMain()
            guard r["ok"] as? Bool == true else { return "error: Node.js 执行失败" }
            return (r["main"] as? MCPWire.Object)?["output"] as? String ?? "已完成"
        case "local_generate":
            guard let url = LocalModelStore.shared.fileURL(for:modelID), let prompt = args["prompt"] as? String else { return "error: 本地模型不可用" }
            do { return try await GGUFEngine.shared.generate(model:url, prompt:prompt) { _ in } }
            catch { return "error: 本地生成失败，请检查模型状态或稍后重试" }
        default:
            guard tool.grant == .web else { return "error: 工具未开放" }
            let page = browser ?? BrowserBus(isolated:true)
            browser = page
            if tool.name == "browser_navigate", let url = args["url"] as? String {
                _ = await page.navigate(url)
                guard BrowserBus.allowsIsolated(page.webView.url), !page.loading else { return "error: 页面未就绪" }
                return page.pageTitle
            }
            guard BrowserBus.allowsIsolated(page.webView.url) else { return "error: 请先在独立浏览器中打开 HTTPS 页面" }
            switch tool.name {
            case "browser_text": return await page.readText(limit:args["limit"] as? Int ?? 6000)
            case "browser_click": return await page.click(args["selector"] as? String ?? "")
            case "browser_type": return await page.typeText(args["selector"] as? String ?? "", args["text"] as? String ?? "")
            case "browser_scroll": return await page.scroll(args["dy"] as? Int ?? 400)
            case "browser_back": return await page.goBack()
            default: return "error: 工具未开放"
            }
        }
    }
}
