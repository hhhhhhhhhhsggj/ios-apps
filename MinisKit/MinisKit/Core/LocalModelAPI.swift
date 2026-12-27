import Foundation
import Network
import UIKit
import Security
import Darwin

enum LocalModelScope: String, Sendable { case loopback, lan }

/// 默认只绑定回环；局域网必须显式开启，并用本次启动随机 Bearer 令牌保护。
@MainActor final class LocalModelAPI: ObservableObject {
    static let shared = LocalModelAPI()
    @Published private(set) var port: UInt16?
    @Published private(set) var scope: LocalModelScope = .loopback
    @Published private(set) var token = ""
    @Published private(set) var lanAddresses: [String] = []
    @Published private(set) var modelName = ""
    @Published private(set) var busy = false
    @Published private(set) var lastError = ""
    private var listener: NWListener?
    private var selectedModel: URL?
    private var requestID: UInt64 = 0
    private let queue = DispatchQueue(label: "lumo.local-model-api", qos: .userInitiated)
    private init() {}
    var baseURL: String? {
        guard let port else { return nil }
        if scope == .lan, let ip = lanAddresses.first { return "http://\(ip):\(port)/v1" }
        return "http://127.0.0.1:\(port)/v1"
    }

    private static func makeToken() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func privateIPv4Addresses() -> [String] {
        var wifi: [String] = []
        var other: [String] = []
        var ptr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ptr) == 0 else { return [] }
        defer { freeifaddrs(ptr) }
        var node = ptr
        while let current = node {
            defer { node = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (current.pointee.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4, (parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 172 && (16...31).contains(parts[1]))) else { continue }
            if String(cString: current.pointee.ifa_name) == "en0" { wifi.append(ip) } else { other.append(ip) }
        }
        return wifi + other
    }

    func start(model: URL, requestedPort: UInt16 = 0, scope: LocalModelScope = .loopback) async throws -> UInt16 {
        guard model.isFileURL, model.pathExtension.lowercased() == "gguf",
              FileManager.default.fileExists(atPath: model.path) else {
            throw LocalModelAPIError.invalidModel
        }
        guard requestedPort == 0 || (1024...65535).contains(requestedPort) else { throw LocalModelAPIError.invalidPort }
        stop()
        selectedModel = model
        let requestedName = model.deletingPathExtension().lastPathComponent
        modelName = requestedName.isEmpty ? "lumo-local" : requestedName
        self.scope = scope
        self.token = scope == .lan ? (Self.makeToken() ?? "") : ""
        guard scope == .loopback || !token.isEmpty else { throw LocalModelAPIError.tokenUnavailable }
        lanAddresses = scope == .lan ? Self.privateIPv4Addresses() : []
        let p = NWParameters.tcp
        p.includePeerToPeer = false
        let host: NWEndpoint.Host = scope == .lan ? .ipv4(.any) : .ipv4(.loopback)
        p.requiredLocalEndpoint = .hostPort(host: host, port: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        let l = try NWListener(using: p)
        listener = l
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard !resumed else { return }
                    switch state {
                    case .ready:
                        guard let raw = l.port?.rawValue else {
                            resumed = true; continuation.resume(throwing: LocalModelAPIError.noPort); return
                        }
                        resumed = true; self?.port = raw; continuation.resume(returning: raw)
                    case .failed(let error):
                        resumed = true; self?.lastError = error.localizedDescription
                        continuation.resume(throwing: error)
                    case .cancelled:
                        if !resumed { resumed = true; continuation.resume(throwing: LocalModelAPIError.stopped) }
                    default: break
                    }
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.start(queue: queue)
        }
    }

    func stop() {
        if busy { GGUFEngine.shared.stop() }
        requestID &+= 1
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel(); listener = nil
        port = nil; selectedModel = nil; modelName = ""; busy = false
        token = ""; scope = .loopback; lanAddresses = []

    }

    nonisolated private func accept(_ c: NWConnection) {
        c.start(queue: DispatchQueue(label: "lumo.local-api.connection", qos: .userInitiated))
        Self.receive(c, Data()) { [weak self] data in
            guard let self else { c.cancel(); return }
            Task { @MainActor in await self.handle(data, connection: c) }
        }
    }

    nonisolated private static func receive(_ c: NWConnection, _ old: Data, done: @escaping @Sendable (Data)->Void) {
        guard old.count <= 1_100_000 else { c.cancel(); return }
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
            if let data { var all = old; all.append(data); if let expected = bodyLength(all), all.count >= expected { done(all); return }; if all.count > 1_100_000 { c.cancel(); return }; if complete || error != nil { c.cancel(); return }; receive(c, all, done: done) }
        }
    }

    nonisolated private static func bodyLength(_ data: Data) -> Int? {
        guard let s = String(data: data, encoding: .utf8), let r = s.range(of: "\r\n\r\n") else { return nil }
        let header = String(s[..<r.upperBound])
        let n = header.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }).flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
        return header.lengthOfBytes(using: .utf8) + max(0, n)
    }

    private func handle(_ data: Data, connection: NWConnection) async {
        guard let raw = String(data: data, encoding: .utf8), let split = raw.range(of: "\r\n\r\n") else { send(400,["error":"bad_request"],connection); return }
        let head = String(raw[..<split.lowerBound]).components(separatedBy: "\r\n")
        let parts = (head.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { send(400,["error":"bad_request"],connection); return }
        let method = String(parts[0]), path = String(parts[1])
        let fields = head.dropFirst().compactMap { line -> (String, String)? in
            let pieces = line.split(separator: ":", maxSplits: 1).map(String.init)
            guard pieces.count == 2 else { return nil }
            return (pieces[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), pieces[1].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var headers = [String:String]()
        for (k,v) in fields {
            guard headers[k] == nil else { send(400,["error":"duplicate_header"],connection); return }
            headers[k] = v
        }
        if scope == .lan {
            guard let auth = headers["authorization"], auth.lowercased().hasPrefix("bearer "),
                  auth.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines) == token else {
                send(401, ["error": "unauthorized"], connection, extra: ["WWW-Authenticate": "Bearer realm=\"Lumo Local\""]); return
            }
        }
        if method == "OPTIONS" { send(405, ["error": "method_not_allowed"], connection, extra: ["Allow": "GET, POST"]); return }
        if method == "GET" && path == "/v1/models" {
            let id = modelName.isEmpty ? "lumo-local" : modelName
            let aliases = id == "lumo-local" ? ["lumo-local"] : [id, "lumo-local"]
            let models: [[String: String]] = aliases.map { ["id": $0, "object": "model", "owned_by": "local"] }
            send(200,["object":"list","data":models],connection); return
        }
        guard method == "POST", path == "/v1/chat/completions" else { send(404,["error":"not_found","message":"Use /v1/models or /v1/chat/completions"],connection); return }
        let bodyStart = split.upperBound
        guard let body = String(data: Data(raw[bodyStart...].utf8), encoding: .utf8),
              let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String:Any],
              let messages = json["messages"] as? [[String:Any]] else { send(400,["error":"invalid_messages"],connection); return }
        if let requested = json["model"] as? String,
           requested != "lumo-local", requested != modelName {
            send(404, ["error":"model_not_found", "message":"请求模型 \(requested) 不在当前本地服务中；可用模型：\(modelName)"], connection); return
        }
        guard !busy, let model = selectedModel else { send(503,["error":"model_unavailable","message":"Local model server is stopped or busy"],connection); return }
        // Only user/system/developer text is accepted. Tool calls are deliberately not executed.
        let prompt = messages.compactMap { m -> String? in
            guard let role = m["role"] as? String, ["system","developer","user"].contains(role), let text = m["content"] as? String else { return nil }
            return "\(role.uppercased()): \(text)"
        }.joined(separator:"\n\n")
        guard !prompt.isEmpty, prompt.utf8.count <= 48_000 else { send(400,["error":"prompt_empty_or_too_large"],connection); return }
        busy = true; requestID &+= 1; let id = requestID
        do {
            let text = try await GGUFEngine.shared.generate(model:model,prompt:prompt) { _ in }
            if id != requestID { return }
            busy = false
            let result: [String:Any] = ["id":"chatcmpl-local-\(id)","object":"chat.completion","model":modelName,"choices":[["index":0,"message":["role":"assistant","content":text],"finish_reason":"stop"]],"usage":["prompt_tokens":0,"completion_tokens":0,"total_tokens":0],"x_lumo_local":true]
            send(200,result,connection)
        } catch {
            busy = false; lastError = error.localizedDescription
            send(500,["error":["message":error.localizedDescription,"type":"local_inference_error"]],connection)
        }
    }

    nonisolated private func send(_ code: Int, _ payload: [String:Any], _ c: NWConnection, extra: [String: String] = [:]) {
        let data = (try? JSONSerialization.data(withJSONObject:payload, options:[.fragmentsAllowed])) ?? Data("{}".utf8)
        let reason = code == 200 ? "OK" : (code == 401 ? "Unauthorized" : code == 405 ? "Method Not Allowed" : "Error")
        var lines = ["HTTP/1.1 \(code) \(reason)", "Content-Type: application/json; charset=utf-8", "Cache-Control: no-store", "X-Content-Type-Options: nosniff", "Connection: close", "Content-Length: \(data.count)"]
        for (key, value) in extra { lines.append("\(key): \(value)") }
        let head = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        var out = head; out.append(data); c.send(content:out,completion:.contentProcessed { _ in c.cancel() })
    }
}

enum LocalModelAPIError: LocalizedError {
    case invalidModel, invalidPort, tokenUnavailable, noPort, stopped
    var errorDescription: String? {
        switch self {
        case .invalidModel: return "先选择已安装的 GGUF 模型"
        case .invalidPort: return "端口需为 1024–65535，或设为自动"
        case .tokenUnavailable: return "无法生成局域网访问令牌，已拒绝启动"
        case .noPort: return "系统未返回监听端口"
        case .stopped: return "本地模型服务已停止"
        }
    }
}
