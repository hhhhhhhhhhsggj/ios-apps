import Foundation
import Network
import UIKit

/// 仅绑定 127.0.0.1；不做局域网监听、不接收工具 schema、不持久化 prompt。
@MainActor final class LocalModelAPI: ObservableObject {
    static let shared = LocalModelAPI()
    @Published private(set) var port: UInt16?
    @Published private(set) var modelName = ""
    @Published private(set) var busy = false
    @Published private(set) var lastError = ""
    private var listener: NWListener?
    private var selectedModel: URL?
    private var requestID: UInt64 = 0
    private let queue = DispatchQueue(label: "lumo.local-model-api", qos: .userInitiated)
    private init() {}
    var baseURL: String? { port.map { "http://127.0.0.1:\($0)/v1" } }

    func start(model: URL, requestedPort: UInt16 = 0) async throws -> UInt16 {
        guard model.isFileURL, model.pathExtension.lowercased() == "gguf",
              FileManager.default.fileExists(atPath: model.path) else {
            throw LocalModelAPIError.invalidModel
        }
        stop()
        selectedModel = model
        modelName = "lumo-local"
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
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
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel(); listener = nil; port = nil; selectedModel = nil; modelName = ""; busy = false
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
        let headers = s[..<r.lowerBound]
        let n = headers.split(separator: "\n").first(where: { $0.lowercased().hasPrefix("content-length:") }).flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
        return data.distance(from: data.startIndex, to: r.upperBound.samePosition(in: data) ?? data.endIndex) + max(0, n)
    }

    private func handle(_ data: Data, connection: NWConnection) async {
        guard let raw = String(data: data, encoding: .utf8), let split = raw.range(of: "\r\n\r\n") else { send(400,["error":"bad_request"],connection); return }
        let head = raw[..<split.lowerBound].split(separator: "\n").map(String.init)
        let parts = (head.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { send(400,["error":"bad_request"],connection); return }
        let method = String(parts[0]), path = String(parts[1])
        if method == "GET" && path == "/v1/models" {
            send(200,["object":"list","data":[["id":"lumo-local","object":"model","owned_by":"local"]]],connection); return
        }
        guard method == "POST", path == "/v1/chat/completions" else { send(404,["error":"not_found","message":"Use /v1/models or /v1/chat/completions"],connection); return }
        guard !busy, let model = selectedModel else { send(503,["error":"model_unavailable","message":"Local model server is stopped or busy"],connection); return }
        let bodyStart = split.upperBound
        guard let body = String(data: Data(raw[bodyStart...].utf8), encoding: .utf8), let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String:Any],
              let messages = json["messages"] as? [[String:Any]] else { send(400,["error":"invalid_messages"],connection); return }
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
            let result: [String:Any] = ["id":"chatcmpl-local-\(id)","object":"chat.completion","model":"lumo-local","choices":[["index":0,"message":["role":"assistant","content":text],"finish_reason":"stop"]],"usage":["prompt_tokens":0,"completion_tokens":0,"total_tokens":0],"x_lumo_local":true]
            send(200,result,connection)
        } catch {
            busy = false; lastError = error.localizedDescription
            send(500,["error":["message":error.localizedDescription,"type":"local_inference_error"]],connection)
        }
    }

    nonisolated private func send(_ code: Int, _ payload: [String:Any], _ c: NWConnection) {
        let data = (try? JSONSerialization.data(withJSONObject:payload, options:[.fragmentsAllowed])) ?? Data("{}".utf8)
        let reason = code == 200 ? "OK" : "Error"
        let head = Data("HTTP/1.1 \(code) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(data.count)\r\n\r\n".utf8)
        var out = head; out.append(data); c.send(content:out,completion:.contentProcessed { _ in c.cancel() })
    }
}

enum LocalModelAPIError: LocalizedError {
    case invalidModel, noPort, stopped
    var errorDescription: String? { switch self { case .invalidModel: return "先选择已安装的 GGUF 模型"; case .noPort: return "系统未返回监听端口"; case .stopped: return "本地模型服务已停止" } }
}
