import Foundation
import Network

// Lumo 本机开发服务 · 反代（Trae / WorkBuddy）
//
// 独立于 DevHTTPServer 的只读静态站点服务：单独端口（默认 8091）、默认只监听 127.0.0.1。
// 路由：/proxy/<id>/<rest>  →  baseURL + "/" + rest（保留查询串）
// 支持 GET/POST/PUT/PATCH/DELETE/OPTIONS；请求体上限 4 MB；上游响应整体返回（不流式）。
// 目标地址与额外请求头保存在 Documents/DevProxy/config.json（文件保护 complete），不写日志。

struct ReverseTarget: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var enabled: Bool = false
    /// 上游地址，例如 https://api.example.com/v1
    var baseURL: String = ""
    /// 额外请求头，JSON 对象字符串，例如 {"Authorization":"Bearer xxx"}
    var headersJSON: String = ""

    var parsedHeaders: [String: String] {
        guard let d = headersJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in obj {
            if let s = v as? String { out[k] = s }
            else if let n = v as? NSNumber { out[k] = n.stringValue }
        }
        return out
    }
}

@MainActor
final class ReverseProxyStore: ObservableObject {
    static let shared = ReverseProxyStore()

    @Published var targets: [ReverseTarget] = [
        ReverseTarget(id: "trae", name: "Trae"),
        ReverseTarget(id: "workbuddy", name: "WorkBuddy")
    ]
    @Published var port: Int = 8091
    @Published private(set) var running = false
    @Published private(set) var lastError: String?
    @Published private(set) var logs: [String] = []

    private let fm = FileManager.default
    private let root: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DevProxy", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private var server: ReverseProxyServer?

    private init() {
        load()
    }

    private var configFile: URL { root.appendingPathComponent("config.json") }

    func load() {
        guard let d = try? Data(contentsOf: configFile),
              let saved = try? JSONDecoder().decode([ReverseTarget].self, from: d) else { return }
        // 合并内置目标：保留 trae/workbuddy 顺序，未知目标追加在后
        var merged: [ReverseTarget] = []
        for def in targets {
            if let hit = saved.first(where: { $0.id == def.id }) {
                merged.append(hit)
            } else {
                merged.append(def)
            }
        }
        for extra in saved where !merged.contains(where: { $0.id == extra.id }) {
            merged.append(extra)
        }
        targets = merged
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(targets) {
            try? d.write(to: configFile, options: .atomic)
            try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: configFile.path)
        }
    }

    func log(_ text: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        logs.insert("[\(stamp)] \(text)", at: 0)
        if logs.count > 80 { logs.removeLast(40) }
    }

    var proxyBaseURL: String { "http://127.0.0.1:\(port)" }

    func endpointURL(for t: ReverseTarget, path: String = "v1/chat/completions") -> String {
        "\(proxyBaseURL)/proxy/\(t.id)/\(path)"
    }

    func start() {
        guard !running else { return }
        guard (1024...65535).contains(port) else {
            lastError = "端口需为 1024–65535"
            return
        }
        let snapshot = targets
        let s = ReverseProxyServer()
        s.onLog = { [weak self] line in
            Task { @MainActor in self?.log(line) }
        }
        do {
            try s.start(port: UInt16(port), targets: snapshot)
            server = s
            running = true
            lastError = nil
            log("反代已启动 · http://127.0.0.1:\(port) · 目标 \(snapshot.filter { $0.enabled }.map { $0.id }.joined(separator: ", "))")
        } catch {
            lastError = "启动失败：\(error.localizedDescription)"
            log(lastError ?? "启动失败")
        }
    }

    func stop() {
        server?.stop()
        server = nil
        if running { log("反代已停止") }
        running = false
    }

    func restart() {
        let wasRunning = running
        stop()
        save()
        if wasRunning { start() }
    }
}

enum ReverseProxyError: LocalizedError {
    case invalidPort
    case listenerFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidPort: return "端口无效"
        case .listenerFailed(let s): return "监听失败：\(s)"
        }
    }
}

final class ReverseProxyServer {
    private let queue = DispatchQueue(label: "miniskit.reverseproxy")
    private var listener: NWListener?
    private var conns: [ObjectIdentifier: Conn] = [:]
    private var targets: [ReverseTarget] = []
    private(set) var port: UInt16 = 0
    var onLog: ((String) -> Void)?

    private static let maxHeadBytes = 32 * 1024
    private static let maxBodyBytes = 4 * 1024 * 1024
    private static let maxResponseBytes = 16 * 1024 * 1024

    private final class Conn {
        let conn: NWConnection
        var buffer = Data()
        var closed = false
        init(_ conn: NWConnection) { self.conn = conn }
    }

    func start(port: UInt16, targets: [ReverseTarget]) throws {
        guard port >= 1024 else { throw ReverseProxyError.invalidPort }
        self.targets = targets
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: NWEndpoint.Port(rawValue: port)!)
        let l = try NWListener(using: params)
        self.port = port
        l.newConnectionHandler = { [weak self] conn in
            self?.queue.async { self?.accept(conn) }
        }
        l.stateUpdateHandler = { [weak self] state in
            if case .failed(let e) = state {
                self?.onLog?("监听失败：\(e.localizedDescription)")
            }
        }
        l.start(queue: queue)
        listener = l
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            for (_, c) in self.conns { c.conn.cancel() }
            self.conns.removeAll()
        }
    }

    private func accept(_ conn: NWConnection) {
        let c = Conn(conn)
        conns[ObjectIdentifier(conn)] = c
        conn.start(queue: queue)
        conn.stateUpdateHandler = { [weak self, weak c] state in
            if case .failed = state { if let c { self?.queue.async { self?.close(c) } } }
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self, weak c] data, _, isComplete, error in
            guard let self, let c else { return }
            self.queue.async {
                if error != nil { self.close(c); return }
                if let data { c.buffer.append(data) }
                self.process(c, isComplete: isComplete)
            }
        }
    }

    private func process(_ c: Conn, isComplete: Bool) {
        guard !c.closed else { return }
        if let marker = c.buffer.range(of: Data("\r\n\r\n".utf8)) {
            let headData = c.buffer.subdata(in: 0..<marker.lowerBound)
            let body = Data(c.buffer[marker.upperBound...])
            guard let head = String(data: headData, encoding: .utf8) else { respond(c, 400, body: "bad request"); return }
            let lines = head.components(separatedBy: "\r\n")
            guard let first = lines.first else { respond(c, 400, body: "bad request"); return }
            let parts = first.split(separator: " ").map(String.init)
            guard parts.count >= 2 else { respond(c, 400, body: "bad request"); return }
            let method = parts[0].uppercased()
            let rawTarget = parts[1]
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
            let contentLength = Int(headers["content-length"] ?? "0") ?? 0
            guard contentLength >= 0, contentLength <= Self.maxBodyBytes else { respond(c, 413, body: "body too large"); return }
            if body.count < contentLength {
                if isComplete { close(c); return }
                // 继续读
                c.conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak c] data, _, done, error in
                    guard let self, let c else { return }
                    self.queue.async {
                        if error != nil { self.close(c); return }
                        if let data { c.buffer.append(data) }
                        self.process(c, isComplete: done)
                    }
                }
                return
            }
            let payload = body.prefix(contentLength)
            handle(c, method: method, rawTarget: rawTarget, headers: headers, body: Data(payload))
            return
        }
        if c.buffer.count > Self.maxHeadBytes { respond(c, 431, body: "header too large"); return }
        if isComplete { close(c); return }
        c.conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self, weak c] data, _, done, error in
            guard let self, let c else { return }
            self.queue.async {
                if error != nil { self.close(c); return }
                if let data { c.buffer.append(data) }
                self.process(c, isComplete: done)
            }
        }
    }

    private func handle(_ c: Conn, method: String, rawTarget: String, headers: [String: String], body: Data) {
        let comps = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(comps[0])
        let query = comps.count > 1 ? String(comps[1]) : ""
        let segs = path.split(separator: "/").map(String.init)

        if method == "OPTIONS" {
            respondRaw(c, status: 204, contentType: nil, body: Data(), extra: [
                "Access-Control-Allow-Origin": "*",
                "Access-Control-Allow-Methods": "GET, POST, PUT, PATCH, DELETE, OPTIONS",
                "Access-Control-Allow-Headers": "content-type, authorization, x-api-key"
            ])
            return
        }
        guard segs.count >= 2, segs[0] == "proxy" else {
            let list = targets.filter { $0.enabled }.map { ["id": $0.id, "endpoint": "/proxy/\($0.id)/"] }
            let obj: [String: Any] = ["ok": true, "service": "Lumo ReverseProxy", "targets": list]
            let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
            respondRaw(c, status: 200, contentType: "application/json; charset=utf-8", body: d, extra: ["Access-Control-Allow-Origin": "*"])
            return
        }
        let id = segs[1]
        guard let target = targets.first(where: { $0.id == id }), target.enabled else {
            respond(c, 404, body: "target not enabled: \(id)")
            return
        }
        let rest = segs.dropFirst(2).joined(separator: "/")
        let base = target.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !base.isEmpty, let url = URL(string: base + "/" + rest + (query.isEmpty ? "" : "?" + query)) else {
            respond(c, 502, body: "target baseURL invalid")
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 120
        req.httpBody = body.isEmpty ? nil : body
        if let ct = headers["content-type"] { req.setValue(ct, forHTTPHeaderField: "Content-Type") }
        if let ac = headers["accept"] { req.setValue(ac, forHTTPHeaderField: "Accept") }
        req.setValue("Lumo-ReverseProxy", forHTTPHeaderField: "User-Agent")
        for (k, v) in target.parsedHeaders { req.setValue(v, forHTTPHeaderField: k) }

        onLog?("\(method) /proxy/\(id)/\(rest) -> \(url.host ?? "?")")
        let task = URLSession.shared.dataTask(with: req) { [weak self, weak c] data, response, error in
            guard let self, let c else { return }
            self.queue.async {
                if let error {
                    self.respond(c, 502, body: "upstream error: \(error.localizedDescription)")
                    return
                }
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 500
                let bodyData = data ?? Data()
                if bodyData.count > Self.maxResponseBytes {
                    self.respond(c, 502, body: "upstream response too large")
                    return
                }
                let ct = http?.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
                self.respondRaw(c, status: status, contentType: ct, body: bodyData, extra: ["Access-Control-Allow-Origin": "*"])
            }
        }
        task.resume()
    }

    // MARK: 响应

    private func respond(_ c: Conn, _ status: Int, body: String) {
        respondRaw(c, status: status, contentType: "text/plain; charset=utf-8", body: Data(body.utf8), extra: [:])
    }

    private func respondRaw(_ c: Conn, status: Int, contentType: String?, body: Data, extra: [String: String]) {
        guard !c.closed else { return }
        var headers: [String: String] = [
            "Content-Length": "\(body.count)",
            "Connection": "close",
            "Cache-Control": "no-store"
        ]
        if let contentType { headers["Content-Type"] = contentType }
        for (k, v) in extra { headers[k] = v }
        var head = "HTTP/1.1 \(status) \(reason(status))\r\n"
        for k in headers.keys.sorted() { head += "\(k): \(headers[k] ?? "")\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        let conn = c.conn
        conn.send(content: out, completion: .contentProcessed { [weak self, weak c] _ in
            guard let self, let c else { return }
            self.close(c)
        })
    }

    private func reason(_ s: Int) -> String {
        switch s {
        case 200: return "OK"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "Status"
        }
    }

    private func close(_ c: Conn) {
        guard !c.closed else { return }
        c.closed = true
        c.conn.cancel()
        conns = conns.filter { $0.value !== c }
    }
}
