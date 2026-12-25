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
    /// 账号登录页（在 App 内 WKWebView 打开，登录后绑定该站点 Cookie）
    var loginURL: String? = nil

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

struct BoundAccount: Codable, Equatable, Identifiable {
    var id: String
    var domain: String
    var cookieCount: Int
    var boundAt: Date
    /// cookie（网页登录抓 Cookie）或 oauth（OAuth 设备授权拿 Token）
    var mode: String? = nil
    var uid: String? = nil
    var nickname: String? = nil
    var tokenExpiresAt: Date? = nil
}

struct ProxyError: Error {
    let message: String
}

struct ProxyToken: Codable, Equatable {
    var accessToken: String
    var refreshToken: String? = nil
    var uid: String? = nil
    var realmDomain: String? = nil
    var expiresAt: Date? = nil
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
    @Published private(set) var accounts: [String: BoundAccount] = [:]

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
    private var accountsFile: URL { root.appendingPathComponent("accounts.json") }
    private func cookieFile(_ id: String) -> URL { root.appendingPathComponent("cookies-\(id).txt") }
    private func tokenFile(_ id: String) -> URL { root.appendingPathComponent("token-\(id).json") }

    func saveToken(_ id: String, _ token: ProxyToken) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(token) {
            let f = tokenFile(id)
            try? d.write(to: f, options: .atomic)
            try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: f.path)
        }
    }

    func loadToken(_ id: String) -> ProxyToken? {
        guard let d = try? Data(contentsOf: tokenFile(id)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ProxyToken.self, from: d)
    }

    private func bearerToken(for id: String) -> String? { loadToken(id)?.accessToken }

    // MARK: WorkBuddy OAuth 设备授权（参考开源 workbuddy2api 的公开流程）

    private static let wbBaseCN = "https://copilot.tencent.com"
    private static let wbOriginCN = "https://www.codebuddy.cn"

    /// 第一步：POST /v2/plugin/auth/state?platform=CLI 拿 state 与授权登录页 URL
    func beginWorkBuddyLogin() async -> Result<(state: String, authURL: URL), ProxyError> {
        guard let url = URL(string: Self.wbBaseCN + "/v2/plugin/auth/state?platform=CLI") else {
            return .failure(ProxyError(message: "URL 无效"))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.wbOriginCN, forHTTPHeaderField: "Origin")
        req.setValue(Self.wbOriginCN + "/", forHTTPHeaderField: "Referer")
        req.setValue("CLI", forHTTPHeaderField: "X-Platform")
        req.httpBody = Data("{}".utf8)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let root = (obj["data"] as? [String: Any]) ?? obj
            guard let state = root["state"] as? String, !state.isEmpty,
                  let auth = root["authUrl"] as? String, let u = URL(string: auth) else {
                return .failure(ProxyError(message: "登录状态返回异常：\(String(decoding: data.prefix(180), as: UTF8.self))"))
            }
            log("WorkBuddy OAuth：已获取登录页")
            return .success((state, u))
        } catch {
            return .failure(ProxyError(message: "无法连接 WorkBuddy：\(error.localizedDescription)"))
        }
    }

    /// 第二步：用户在登录页完成后，GET /v2/plugin/auth/token?state= 取 accessToken，再取账号信息
    func completeWorkBuddyLogin(state: String) async -> Result<BoundAccount, ProxyError> {
        func get(_ path: String, extra: [String: String] = [:]) async throws -> Data {
            guard let url = URL(string: Self.wbBaseCN + path) else { throw URLError(.badURL) }
            var req = URLRequest(url: url)
            req.timeoutInterval = 25
            req.setValue(Self.wbOriginCN, forHTTPHeaderField: "Origin")
            req.setValue(Self.wbOriginCN + "/", forHTTPHeaderField: "Referer")
            for (k, v) in extra { req.setValue(v, forHTTPHeaderField: k) }
            let (d, _) = try await URLSession.shared.data(for: req)
            return d
        }
        do {
            let encoded = state.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? state
            let data = try await get("/v2/plugin/auth/token?state=" + encoded)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let root = (obj["data"] as? [String: Any]) ?? obj
            guard let token = root["accessToken"] as? String, !token.isEmpty else {
                return .failure(ProxyError(message: "还没有拿到 Token：请确认已在登录页完成登录。\(String(decoding: data.prefix(120), as: UTF8.self))"))
            }
            var uid = (root["uid"] as? String) ?? ""
            var nickname = (root["nickname"] as? String) ?? ""
            let domain = (root["domain"] as? String) ?? ""
            let refresh = root["refreshToken"] as? String
            let expiresIn = (root["expiresIn"] as? Double) ?? Double(root["expiresIn"] as? Int ?? 3600)
            // 账号信息补充（尽力而为，失败不影响绑定）
            if let acc = try? await get("/v2/plugin/login/account?state=" + encoded,
                                       extra: ["Authorization": "Bearer " + token]),
               let aobj = (try? JSONSerialization.jsonObject(with: acc)) as? [String: Any] {
                let aroot = (aobj["data"] as? [String: Any]) ?? aobj
                if uid.isEmpty, let u = aroot["uid"] as? String { uid = u }
                if nickname.isEmpty, let n = aroot["nickname"] as? String { nickname = n }
            }
            let tok = ProxyToken(accessToken: token, refreshToken: refresh, uid: uid.isEmpty ? nil : uid,
                                 realmDomain: domain.isEmpty ? nil : domain,
                                 expiresAt: Date().addingTimeInterval(expiresIn))
            saveToken("workbuddy", tok)
            let acc = BoundAccount(id: "workbuddy", domain: domain.isEmpty ? "copilot.tencent.com" : domain,
                                   cookieCount: 0, boundAt: Date(), mode: "oauth",
                                   uid: uid.isEmpty ? nil : uid,
                                   nickname: nickname.isEmpty ? nil : nickname,
                                   tokenExpiresAt: tok.expiresAt)
            accounts["workbuddy"] = acc
            saveAccounts()
            log("已绑定 WorkBuddy 账号\(nickname.isEmpty ? "" : "（\(nickname)）") · OAuth Token")
            return .success(acc)
        } catch {
            return .failure(ProxyError(message: "获取 Token 失败：\(error.localizedDescription)"))
        }
    }

    /// WorkBuddy 积分查询：POST codebuddy.cn/v2/billing/meter/get-user-resource
    func fetchWorkBuddyCredits() async -> String {
        guard let tok = loadToken("workbuddy"), !tok.accessToken.isEmpty else { return "还没有绑定 WorkBuddy 账号（先点「OAuth 登录并绑定」）。" }
        guard let url = URL(string: "https://www.codebuddy.cn/v2/billing/meter/get-user-resource") else { return "URL 无效" }
        let fm = DateFormatter()
        fm.locale = Locale(identifier: "en_US_POSIX")
        fm.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let now = Date()
        let body: [String: Any] = [
            "PageNumber": 1,
            "PageSize": 100,
            "ProductCode": "p_tcaca",
            "Status": [0, 3],
            "PackageEndTimeRangeBegin": fm.string(from: now),
            "PackageEndTimeRangeEnd": fm.string(from: now.addingTimeInterval(365 * 101 * 86400))
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("Bearer " + tok.accessToken, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.wbOriginCN, forHTTPHeaderField: "Origin")
        req.setValue(Self.wbOriginCN + "/profile/account-settings", forHTTPHeaderField: "Referer")
        if let uid = tok.uid, !uid.isEmpty { req.setValue(uid, forHTTPHeaderField: "X-User-Id") }
        if let d = tok.realmDomain, !d.isEmpty { req.setValue(d, forHTTPHeaderField: "X-Domain") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            guard let code = obj["code"] as? Int, code == 0,
                  let dataObj = obj["data"] as? [String: Any],
                  let resp = dataObj["Response"] as? [String: Any],
                  let inner = resp["Data"] as? [String: Any] else {
                return "积分查询返回异常：\(String(decoding: data.prefix(200), as: UTF8.self))"
            }
            let total = intValue(inner["TotalDosage"])
            let packs = inner["Accounts"] as? [[String: Any]] ?? []
            var remain = 0.0, used = 0.0, size = 0.0
            for pk in packs {
                let r = doubleValue(pk["CapacityRemain"]), u = doubleValue(pk["CapacityUsed"]), s = doubleValue(pk["CapacitySize"])
                remain += r; used += u; size += s
            }
            if used == 0 && size > remain { used = size - remain }
            var lines = ["WorkBuddy 积分（TotalDosage \(total)）"]
            lines.append("剩余 \(Int(remain)) · 已用 \(Int(used)) · 总量 \(Int(size)) · 套餐 \(packs.count) 个")
            return lines.joined(separator: "\n")
        } catch {
            return "积分查询失败：\(error.localizedDescription)"
        }
    }

    private func intValue(_ v: Any?) -> Int {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(Double(s) ?? 0) }
        if let n = v as? NSNumber { return n.intValue }
        return 0
    }

    private func doubleValue(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) ?? 0 }
        if let n = v as? NSNumber { return n.doubleValue }
        return 0
    }

    func load() {
        if let d = try? Data(contentsOf: accountsFile),
           let list = try? JSONDecoder().decode([BoundAccount].self, from: d) {
            accounts = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        }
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

    private func saveAccounts() {
        let list = accounts.values.sorted { $0.id < $1.id }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(list) {
            try? d.write(to: accountsFile, options: .atomic)
            try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: accountsFile.path)
        }
    }

    /// 登录完成后把该站点的 Cookie 保存为绑定账号（Cookie 原文存受保护文件，日志不写内容）
    @discardableResult
    func bindAccount(targetID: String, cookies: [HTTPCookie], host: String) -> BoundAccount? {
        let hostLower = host.lowercased()
        let matched = cookies.filter { c in
            let d = c.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return d.isEmpty || hostLower == d || hostLower.hasSuffix("." + d)
        }
        let chosen = matched.isEmpty ? cookies : matched
        guard !chosen.isEmpty else { return nil }
        let header = chosen.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        let file = cookieFile(targetID)
        try? header.data(using: .utf8)?.write(to: file, options: .atomic)
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        let acc = BoundAccount(id: targetID,
                               domain: chosen.first?.domain ?? hostLower,
                               cookieCount: chosen.count,
                               boundAt: Date())
        accounts[targetID] = acc
        saveAccounts()
        log("已绑定 \(targetID) 账号（\(acc.domain) · \(acc.cookieCount) 个 Cookie）")
        return acc
    }

    func unbindAccount(_ id: String) {
        accounts[id] = nil
        try? fm.removeItem(at: cookieFile(id))
        try? fm.removeItem(at: tokenFile(id))
        saveAccounts()
        log("已解绑 \(id) 账号")
    }

    private func cookieHeader(for id: String) -> String? {
        guard accounts[id] != nil,
              let text = try? String(contentsOf: cookieFile(id), encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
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
        var cookieSnapshot: [String: String] = [:]
        for t in snapshot {
            if let c = cookieHeader(for: t.id) { cookieSnapshot[t.id] = c }
        }
        var authSnapshot: [String: String] = [:]
        for t in snapshot {
            if let b = bearerToken(for: t.id) { authSnapshot[t.id] = b }
        }
        let s = ReverseProxyServer()
        s.onLog = { [weak self] line in
            Task { @MainActor in self?.log(line) }
        }
        do {
            try s.start(port: UInt16(port), targets: snapshot, cookies: cookieSnapshot, authTokens: authSnapshot)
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
    private var cookies: [String: String] = [:]
    private var authTokens: [String: String] = [:]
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

    func start(port: UInt16, targets: [ReverseTarget], cookies: [String: String] = [:], authTokens: [String: String] = [:]) throws {
        guard port >= 1024 else { throw ReverseProxyError.invalidPort }
        self.targets = targets
        self.cookies = cookies
        self.authTokens = authTokens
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
        if let ck = cookies[id], !ck.isEmpty { req.setValue(ck, forHTTPHeaderField: "Cookie") }
        if let tk = authTokens[id], !tk.isEmpty,
           target.parsedHeaders.keys.first(where: { $0.lowercased() == "authorization" }) == nil {
            req.setValue("Bearer " + tk, forHTTPHeaderField: "Authorization")
        }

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
