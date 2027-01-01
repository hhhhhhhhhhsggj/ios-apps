import Foundation
import Network

/// 本机 MCP 服务的套接字层：监听、每条连接的收包、HTTP 分帧（`MCPWire.frame`）、
/// JSON-RPC 解析（`MCPWire.parse`）与回包序列化（`MCPWire.Reply.data`）都在这条
/// 私有串行队列上完成。主线程只收到「已经解析好的动作」和少量生命周期事件，并且
/// 必须再用 epoch 与连接身份复核后才派发。这样慢客户端、畸形请求或大段 JSON 都不
/// 会卡住界面，主线程偶尔繁忙也不会让连接悬挂。
final class MCPTransport {
    enum Event {
        case state(epoch: UUID, state: NWListener.State)
        case opened(epoch: UUID, key: UUID, peer: String)
        case closed(epoch: UUID, key: UUID)
        case refused(epoch: UUID, status: Int)
        case action(epoch: UUID, key: UUID, peer: String, action: MCPWire.Action)
    }

    /// 在传输队列上回调（同一批里的事件保持先后顺序）；调用方负责切回自己的执行器。
    var deliver: (([Event]) -> Void)?

    private final class Link {
        let key: UUID
        let epoch: UUID
        let peer: String
        let connection: NWConnection
        var buffer: Data
        /// 截止时间标记：换新标记即作废已经排队的旧超时回调。
        var deadline = UUID()
        var closed = false
        /// 每条连接最多回一个响应（`Connection: close`）。
        var answered = false
        init(key: UUID, epoch: UUID, peer: String, connection: NWConnection) {
            self.key = key
            self.epoch = epoch
            self.peer = peer
            self.connection = connection
            self.buffer = Data(capacity: 8192)
        }
    }

    private let queue = DispatchQueue(label: "lumo.mcp.transport", qos: .userInitiated)
    private let chunk = 65_536
    private let maxLinks = 8
    private let readSeconds: TimeInterval = 12
    private let writeSeconds: TimeInterval = 8
    /// 动作交给主线程之后的兜底期限：必须大于主线程看门狗（最长 420 秒），
    /// 正常情况下由主线程先答复并关闭。
    private let holdSeconds: TimeInterval = 480
    private let bufferLimit = DevRequestParser.maxHeaderBytes + MCPWire.bodyLimit + 4096

    private var epoch: UUID?
    private var listener: NWListener?
    private var allowLAN = false
    private var authority = ""
    private var secret = ""
    private var links = [UUID: Link]()
    private var outbox = [Event]()
    private var flushScheduled = false
    /// 新建连接限速：令牌桶，容量 24、每秒补 6 个。
    private var burst = 24.0
    private var burstAt = Date()
    private var refusalAt = Date.distantPast

    // MARK: 主线程入口（全部异步入队，不做同步等待）

    func start(listener: NWListener, epoch: UUID, allowLAN: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.teardown()
            self.epoch = epoch
            self.allowLAN = allowLAN
            self.authority = ""
            self.secret = ""
            self.listener = listener
            listener.stateUpdateHandler = { [weak self] state in
                self?.push(.state(epoch: epoch, state: state))
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: self.queue)
        }
    }

    /// 监听就绪后才知道真正的 authority；分帧校验用这份队列内快照，不再读主线程状态。
    func adopt(epoch: UUID, authority: String, secret: String) {
        queue.async { [weak self] in
            guard let self, self.epoch == epoch else { return }
            self.authority = authority
            self.secret = secret
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.epoch = nil
            self.authority = ""
            self.secret = ""
            self.teardown()
        }
    }

    /// 主线程已经决定关闭某条连接（停止、后台清理、超时回收）。
    func close(_ key: UUID) {
        queue.async { [weak self] in self?.drop(key, notify: false) }
    }

    /// 回包：序列化在这里完成，主线程只交出 `MCPWire.Reply`。
    func send(_ reply: MCPWire.Reply, for key: UUID) {
        queue.async { [weak self] in
            guard let self, let link = self.links[key], !link.closed, !link.answered else { return }
            self.respond(link, reply)
        }
    }

    // MARK: 队列内部

    private func teardown() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for link in links.values {
            link.closed = true
            link.deadline = UUID()
            link.connection.cancel()
        }
        links.removeAll(keepingCapacity: true)
    }

    private func drop(_ key: UUID, notify: Bool) {
        guard let link = links.removeValue(forKey: key) else { return }
        link.closed = true
        link.deadline = UUID()
        link.connection.cancel()
        if notify { push(.closed(epoch: link.epoch, key: key)) }
    }

    private func accept(_ connection: NWConnection) {
        guard let epoch, !authority.isEmpty, !secret.isEmpty, links.count < maxLinks else { connection.cancel(); return }
        guard case .hostPort(let host, _) = connection.endpoint else { connection.cancel(); return }
        let peer = String(describing: host).components(separatedBy: "%")[0]
        guard DevServerNetwork.isLoopback(peer) || (allowLAN && DevServerNetwork.isPrivateIPv4(peer)) else { connection.cancel(); return }
        guard admit() else {
            connection.cancel()
            refusal(epoch, 429)
            return
        }
        let link = Link(key: UUID(), epoch: epoch, peer: peer, connection: connection)
        links[link.key] = link
        connection.stateUpdateHandler = { [weak self, weak link] state in
            guard let self, let link, !link.closed else { return }
            switch state {
            case .failed, .cancelled: self.drop(link.key, notify: true)
            default: break
            }
        }
        connection.start(queue: queue)
        arm(link, readSeconds)
        push(.opened(epoch: epoch, key: link.key, peer: peer))
        read(link)
    }

    private func admit() -> Bool {
        let now = Date()
        let elapsed = now.timeIntervalSince(burstAt)
        if elapsed > 0 {
            burst = min(24, burst + elapsed * 6)
            burstAt = now
        }
        guard burst >= 1 else { return false }
        burst -= 1
        return true
    }

    private func arm(_ link: Link, _ seconds: TimeInterval) {
        let token = UUID()
        link.deadline = token
        queue.asyncAfter(deadline: .now() + seconds) { [weak self, weak link] in
            guard let self, let link, !link.closed, link.deadline == token else { return }
            self.drop(link.key, notify: true)
        }
    }

    private func read(_ link: Link) {
        link.connection.receive(minimumIncompleteLength: 1, maximumLength: chunk) { [weak self, weak link] data, _, isComplete, error in
            guard let self, let link else { return }
            self.received(link, data, isComplete, error)
        }
    }

    private func received(_ link: Link, _ data: Data?, _ isComplete: Bool, _ error: NWError?) {
        guard links[link.key] === link, !link.closed else { return }
        guard error == nil, let part = data, !part.isEmpty else {
            drop(link.key, notify: true)
            return
        }
        link.buffer.append(part)
        guard link.buffer.count <= bufferLimit else {
            respond(link, MCPWire.Reply(413))
            return
        }
        switch MCPWire.frame(link.buffer, authority: authority, secret: secret) {
        case .more:
            if isComplete { respond(link, MCPWire.Reply(400)) } else { read(link) }
        case .reject(let status):
            if status == 401 || status == 403 { refusal(link.epoch, status) }
            respond(link, MCPWire.Reply(status))
        case .manual(let kind):
            link.buffer = Data()
            arm(link, writeSeconds)
            push(.action(epoch: link.epoch, key: link.key, peer: link.peer, action: .manual(kind)))
        case .body(let body):
            // 解析在传输队列上完成；主线程只拿结果并复核 epoch / 连接。
            let action = MCPWire.parse(body)
            link.buffer = Data()
            arm(link, holdSeconds)
            push(.action(epoch: link.epoch, key: link.key, peer: link.peer, action: action))
        }
    }

    private func respond(_ link: Link, _ response: MCPWire.Reply) {
        guard !link.closed, !link.answered else { return }
        link.answered = true
        arm(link, writeSeconds)
        let data = response.data
        link.connection.send(content: data, completion: .contentProcessed { [weak self, weak link] _ in
            guard let self, let link, self.links[link.key] === link else { return }
            self.drop(link.key, notify: true)
        })
    }

    private func refusal(_ epoch: UUID, _ status: Int) {
        let now = Date()
        guard now.timeIntervalSince(refusalAt) >= 1 else { return }
        refusalAt = now
        push(.refused(epoch: epoch, status: status))
    }

    /// 合并：一轮队列工作里的所有事件只排一次回调，尽量一次交给主线程。
    private func push(_ event: Event) {
        outbox.append(event)
        guard !flushScheduled else { return }
        flushScheduled = true
        queue.async { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            guard !self.outbox.isEmpty else { return }
            let batch = self.outbox
            self.outbox.removeAll(keepingCapacity: true)
            self.deliver?(batch)
        }
    }
}
