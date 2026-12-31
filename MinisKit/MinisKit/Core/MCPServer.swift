import Foundation
import Combine
import Network
import UIKit
import WebKit

/// The app never starts this server automatically. Each start binds exactly one
/// local IPv4 address. Listener callbacks and authorization are serialized.
@MainActor final class MCPServer: ObservableObject {
    static let shared = MCPServer()
    private init() {}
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
    @Published private(set) var events = [Event]()
    @Published private(set) var pending: Approval?
    @Published private(set) var activeTool: String?
    @Published private(set) var grants = Set<MCPGrant>()
    @Published private(set) var modelID = ""
    @Published private(set) var lan = false
    private var secret = ""
    private var authority = ""
    private var listener: NWListener?
    private var epoch = UUID()
    private var browser: BrowserBus?
    private var sockets = [UUID:NWConnection]()
    private var jobs = [UUID:Task<Void,Never>]()
    private var timers = [UUID:Task<Void,Never>]()
    private var approval: CheckedContinuation<Bool,Never>?
    private var approvalTimer: Task<Void,Never>?
    private var running: UUID?
    private var callID = ""
    private var origin = ""
    var tools: [MCPTool] {
        MCPTool.catalog(grants:grants, model: !modelID.isEmpty && LocalModelStore.shared.fileURL(for:modelID) != nil)
    }
    var tokenForCopy: String? { endpoint == nil ? nil : secret }
    var active: Bool { listener != nil }
    func clearLog() { events.removeAll() }
    private func note(_ name: String, _ result: String) {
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
    }
    func selectModel(_ id: String) { if !active { modelID = id } }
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
        epoch = generation; listener = l; starting = true; lan = lanConfirmed; message = ""
        secret = DevServerCrypto.randomHex(byteCount:32)
        l.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.epoch == generation else { return }
                switch state {
                case .ready:
                    guard let port = self.listener?.port?.rawValue else { self.stop(); self.message = "监听端口不可用"; return }
                    self.authority = "\(ip):\(port)"
                    self.endpoint = "http://\(self.authority)/mcp"
                    self.starting = false
                    self.note("MCP", self.lan ? "局域网已启动" : "本机已启动")
                case .waiting(let e), .failed(let e): self.stop(); self.message = e.localizedDescription
                case .cancelled: self.stop()
                default: break
                }
            }
        }
        l.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.epoch == generation, self.endpoint != nil else { connection.cancel(); return }
                self.accept(connection)
            }
        }
        l.start(queue:.main)
    }
    private func releaseBrowser() {
        browser?.webView.stopLoading(); browser?.webView.loadHTMLString("", baseURL:nil); browser = nil
    }
    func stop() {
        epoch = UUID(); listener?.cancel(); listener = nil
        endpoint = nil; secret = ""; authority = ""; starting = false; lan = false
        if let pending { resolve(pending.id, allow:false) }
        for key in Array(sockets.keys) { close(key) }
        releaseBrowser(); grants.removeAll(); modelID = ""
        note("MCP", "已停止，旧令牌失效")
    }
    func resolve(_ id: UUID, allow: Bool) {
        guard let item = pending, item.id == id else { return }
        let decision = allow && item.expires > Date() && UIApplication.shared.applicationState == .active
        let continuation = approval; approval = nil; pending = nil
        approvalTimer?.cancel(); approvalTimer = nil
        continuation?.resume(returning:decision)
    }
    private func ask(_ item: Approval) async -> Bool {
        guard !Task.isCancelled, pending == nil else { return false }
        return await withCheckedContinuation { continuation in
            approval = continuation; pending = item
            approvalTimer = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds:45_000_000_000) } catch { return }
                self?.resolve(item.id,allow:false)
            }
        }
    }

    private func accept(_ socket: NWConnection) {
        guard sockets.count < 8, case .hostPort(let host,_) = socket.endpoint else { socket.cancel(); return }
        let peer = String(describing:host).components(separatedBy:"%")[0]
        guard DevServerNetwork.isLoopback(peer) || (lan && DevServerNetwork.isPrivateIPv4(peer)) else { socket.cancel(); return }
        let key = UUID()
        sockets[key] = socket
        socket.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: Task { @MainActor in self?.close(key) }
            default: break
            }
        }
        socket.start(queue:.main)
        timeout(key, seconds:12)
        receive(key, peer, Data())
    }
    private func timeout(_ key: UUID, seconds: UInt64) {
        timers[key]?.cancel()
        timers[key] = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds:seconds * 1_000_000_000) } catch { return }
            self?.close(key)
        }
    }
    private func close(_ key: UUID) {
        if running == key, let pending { resolve(pending.id, allow:false) }
        timers.removeValue(forKey:key)?.cancel()
        jobs.removeValue(forKey:key)?.cancel()
        sockets.removeValue(forKey:key)?.cancel()
    }
    private func receive(_ key: UUID, _ peer: String, _ prefix: Data) {
        sockets[key]?.receive(minimumIncompleteLength:1, maximumLength:32_768) { [weak self] part, _, end, error in
            Task { @MainActor in
                guard let self, self.sockets[key] != nil else { return }
                guard error == nil, let part, !part.isEmpty else { self.close(key); return }
                let input = prefix + part
                switch MCPWire.frame(input, authority:self.authority, secret:self.secret) {
                case .more:
                    if end { self.send(.init(400), key) } else { self.receive(key, peer, input) }
                case .reject(let status):
                    if status == 401 || status == 403 { self.note("HTTP", "拒绝 · \(status)") }
                    self.send(.init(status), key)
                case .body(let body):
                    self.timeout(key, seconds:420)
                    self.route(MCPWire.parse(body), key, peer)
                }
            }
        }
    }
    private func send(_ reply: MCPWire.Reply, _ key: UUID) {
        guard let socket = sockets[key] else { return }
        timeout(key, seconds:8)
        socket.send(content:reply.data, completion:.contentProcessed { [weak self] _ in
            Task { @MainActor in self?.close(key) }
        })
    }
    private func requestKey(_ id: Any) -> String { id is String ? "s:\(id)" : "n:\(id)" }
    private func route(_ action: MCPWire.Action, _ key: UUID, _ peer: String) {
        switch action {
        case .reply(let reply): send(reply,key)
        case .list(let id): send(.result(id,["tools":tools.map(\.definition)]),key)
        case .cancel(let id):
            if let running, origin == peer, callID == requestKey(id) { close(running) }
            send(.init(202),key)
        case .call(let id, let name, let raw):
            guard let tool = tools.first(where:{ $0.name == name }) else {
                note("tools/call", "未授权或未知工具")
                send(.failure(id,-32602,"Unknown or disabled tool"),key); return
            }
            guard running == nil else { send(.output(id,"error: Lumo 正在处理其他工具调用"),key); return }
            guard let args = tool.validate(raw), let data = try? JSONSerialization.data(withJSONObject:args, options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]),
                  let text = String(data:data,encoding:.utf8) else {
                note(name,"参数被拒")
                send(.failure(id,-32602,"Invalid or out-of-scope arguments"),key)
                return
            }
            running = key; origin = peer; callID = requestKey(id); activeTool = name
            let generation = epoch
            jobs[key] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.running == key { self.running = nil; self.origin = ""; self.callID = ""; self.activeTool = nil }
                    self.jobs[key] = nil
                }
                guard self.sockets[key] != nil, !Task.isCancelled else { return }
                let result = await self.invoke(tool, args, text, peer, key, generation)
                guard self.epoch == generation, self.sockets[key] != nil, !Task.isCancelled else { return }
                self.note(name, result.hasPrefix("error:") ? "失败或拒绝" : "已返回")
                self.send(.output(id,result),key)
            }
        }
    }

    private func invoke(_ tool: MCPTool, _ args: MCPWire.Object, _ text: String, _ peer: String, _ key: UUID, _ generation: UUID) async -> String {
        let name = tool.name
        let path = args["path"] as? String ?? ""
        var before: String?
        if tool.grant == .edit {
            before = await Task.detached(priority:.utility) { ActionJournal.fileState(path) }.value
            guard before != nil, epoch == generation, sockets[key] != nil, !Task.isCancelled else { return "error: 无法确认原文件状态" }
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
        guard epoch == generation, sockets[key] != nil, !Task.isCancelled,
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
