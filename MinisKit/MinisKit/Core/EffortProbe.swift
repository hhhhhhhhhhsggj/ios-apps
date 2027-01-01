import Foundation

/// Only store structured observations. Never cache request bodies, keys or model output.
struct EffortObservation: Codable, Equatable {
    enum State: String, Codable { case accepted, echoed, remapped, rejected, unknown }
    let state: State
    var date = Date()
    var reasoningTokens: Int? = nil
    var reported: String? = nil
    var http: Int? = nil
    var accepted: Bool { state == .accepted || state == .echoed }
    var label: String {
        switch state {
        case .accepted: return "接口接受，档位未确认"
        case .echoed: return "接口回显同一档"
        case .remapped: return "接口返回其他档位" + (reported.map { " · " + $0 } ?? "")
        case .rejected: return "明确拒绝此参数"
        case .unknown: return "未能判断" + (http.map { " · HTTP \($0)" } ?? "")
        }
    }
}

enum EffortEvidence {
    typealias Record = [String:EffortObservation]
    static let ttl: TimeInterval = 7 * 86_400
    static func key(_ p: Provider) -> String {
        let parts = [p.id.uuidString, p.kind.rawValue, p.baseURL.trimmingCharacters(in:.whitespacesAndNewlines), p.model]
        return "lumo.effort.v2." + ReasoningEffortCache.fingerprint(parts.joined(separator:"\u{1f}"))
    }
    static func read(_ p: Provider, now: Date = Date()) -> Record {
        guard let data = UserDefaults.standard.data(forKey:key(p)), let values = try? JSONDecoder().decode(Record.self,from:data) else { return [:] }
        return values.filter { word, result in
            let age = now.timeIntervalSince(result.date)
            return age >= 0 && age < ttl && ReasoningEffortCatalog.wireValue(word) == word
        }
    }
    @MainActor static func update(_ p: Provider, word: String, observation: EffortObservation) {
        guard observation.state != .unknown, ReasoningEffortCatalog.wireValue(word) == word else { return }
        var items = read(p); items[word] = observation
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data,forKey:key(p)) }
        let positive = items.keys.sorted().filter { items[$0]?.accepted == true }
        if !positive.isEmpty {
            ReasoningEffortMemo.shared.recordProbe(positive,providerKey:key(p),model:p.model)
        } else {
            ReasoningEffortCache.shared.remove(providerKey:key(p)); ReasoningEffortMemo.shared.invalidate()
        }
    }
    @MainActor static func clear(_ p: Provider) {
        UserDefaults.standard.removeObject(forKey:key(p))
        ReasoningEffortCache.shared.remove(providerKey:key(p)); ReasoningEffortMemo.shared.invalidate()
    }
    static func conflict(_ p: Provider) -> Bool {
        var extras: [String:Any] = [:]; LLMService.mergeExtra(&extras,p.extraBody)
        return extras["reasoning_effort"] != nil || extras["reasoning"] != nil || extras["model"] != nil
    }
    /// Never treat a billing, routing, temperature, tool, or reasoning_content error as a rejection.
    static func rejected(_ code: Int, _ text: String) -> Bool {
        guard [400,422].contains(code) else { return false }
        var lower = text.lowercased()
        let fields: Set<String> = ["reasoning_effort", "reasoning.effort", "reasoning effort"]
        if let json = (try? JSONSerialization.jsonObject(with:Data(text.utf8))) as? [String:Any], let error = json["error"] as? [String:Any] {
            let field = (error["param"] as? String ?? "").lowercased()
            guard field.isEmpty || fields.contains(field) else { return false }
            lower = [field, error["message"] as? String ?? "",error["code"] as? String ?? ""].joined(separator:" ").lowercased()
        }
        guard fields.contains(where:{ lower.contains($0) }), !lower.contains("reasoning_content"),
              !lower.contains("stream_options"), !lower.contains("max_tokens"), !lower.contains("max_completion_tokens") else { return false }
        return ["unsupported", "not supported", "does not support", "not allowed", "invalid", "unknown parameter", "unrecognized", "not permitted", "must be one", "supported values", "expected one", "literal_error", "extra_forbidden", "不支持", "无效", "不允许", "不合法", "不接受"].contains { lower.contains($0) }
    }
    static func classify(word: String, code: Int, data: Data) -> EffortObservation {
        let object = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
        guard code == 200, let object, object["error"] == nil,
              let choices = object["choices"] as? [[String:Any]], let first = choices.first, let message = first["message"] as? [String:Any] else {
            let bad = rejected(code,String(decoding:data.prefix(4096),as:UTF8.self))
            return EffortObservation(state:bad ? .rejected : .unknown,http:code)
        }
        let usage = object["usage"] as? [String:Any]
        let details = (usage?["completion_tokens_details"] ?? usage?["output_tokens_details"]) as? [String:Any]
        let tokens = details?["reasoning_tokens"] as? Int
        let text = (message["content"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        let thinking = (message["reasoning_content"] as? String ?? message["reasoning"] as? String ?? "")
        guard !text.isEmpty || !thinking.isEmpty || (tokens ?? 0) > 0 else { return EffortObservation(state:.unknown,http:code) }
        let echoed = object["reasoning_effort"] as? String ?? (object["reasoning"] as? [String:Any])?["effort"] as? String
        let level = ReasoningEffortCatalog.sanitizeWord(echoed)
        let state: EffortObservation.State = level == nil ? .accepted : level == word ? .echoed : .remapped
        return EffortObservation(state:state,reasoningTokens:tokens,reported:level,http:code)
    }
}

/// Use the same URL, authentication and parameter encoder as the chat path,
/// but never include history, tools, system overrides or arbitrary extra bodies.
extension LLMService {
    func probeEffort(_ word: String, provider p: Provider, key: String) async throws -> (EffortObservation, Usage) {
        guard p.kind == .openAI, ReasoningEffortCatalog.wireValue(word) == word,
              !EffortEvidence.conflict(p), let url = Self.openAIEndpoint(p.baseURL), url.host != nil,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), !p.model.isEmpty else { throw LLMError.badURL }
        guard !key.isEmpty else { throw LLMError.noKey }
        var probe = p
        probe.temperature = nil; probe.topP = nil; probe.systemOverride = nil
        probe.reasoningEffort = word; probe.extraBody = nil; probe.maxTokens = nil
        var body: [String:Any] = ["model":p.model, "messages":[["role":"user", "content":"What is 17 + 26? Reply with just the number."]], "stream":false]
        Self.applyCommon(&body,probe)
        let m = p.model.lowercased().split(separator:"/").last.map(String.init) ?? ""
        let modern = ["gpt-5", "o1", "o3", "o4"].contains { m.hasPrefix($0) }
        body[modern ? "max_completion_tokens" : "max_tokens"] = 96
        var req = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:35)
        req.httpMethod = "POST"; req.httpShouldHandleCookies = false
        req.setValue("Bearer \(key)", forHTTPHeaderField:"Authorization")
        Self.applyHeaders(&req,p.extraHeaders)
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject:body)
        #if canImport(UIKit)
        try LumoAgentPolicy.requireNetwork()
        #endif
        let (data, response) = try await session.data(for:req)
        try Task.checkCancellation()
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard data.count <= 512 * 1024 else { return (EffortObservation(state:.unknown,http:code),Usage()) }
        let obj = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
        let usage = Self.parseOpenAIUsage(obj?["usage"] as? [String:Any] ?? [:])
        return (EffortEvidence.classify(word:word, code:code, data:data),usage)
    }
}

extension EffortEvidence {
    static func fallbackKey(_ p: Provider) -> String { key(p) + ".fallback" }
    /// Explicit opt-in. A rejected extension value can only step down to an
    /// already accepted lower tier. Never silently turn thinking on/off.
    static func replacement(_ p: Provider) -> String? {
        guard p.kind == .openAI, !conflict(p), UserDefaults.standard.bool(forKey:fallbackKey(p)),
              let word = p.reasoningEffort else { return nil }
        let order = ["ultra","xhigh","high","medium","low","minimal"]
        guard let index = order.firstIndex(of:word) else { return nil }
        let values = read(p)
        return order.dropFirst(index + 1).first { values[$0]?.accepted == true }
    }
}

extension LLMService {
    /// Wrapping the original send path keeps fallback identical for SSE and plain JSON.
    /// Only a rejected HTTP header status before any response content can cause a retry.
    func withEffortPolicy(_ p: Provider, send: (Provider) async throws -> LLMReply) async throws -> LLMReply {
        guard let word = ReasoningEffortCatalog.wireValue(p.reasoningEffort), !EffortEvidence.conflict(p) else { return try await send(p) }
        func lower(_ next: String) async throws -> LLMReply {
            try Task.checkCancellation()
            var alternate = p; alternate.reasoningEffort = next
            var reply = try await send(alternate)
            reply.effortNotice = "\(word) 被接口拒绝，本次已改用 \(next)（根据你的回退设置）。"
            return reply
        }
        if EffortEvidence.read(p)[word]?.state == .rejected, let next = EffortEvidence.replacement(p) { return try await lower(next) }
        do { return try await send(p) }
        catch let error as LLMError {
            guard case .http(let status, let body) = error, EffortEvidence.rejected(status,body) else { throw error }
            await EffortEvidence.update(p,word:word,observation:EffortObservation(state:.rejected,http:status))
            guard let next = EffortEvidence.replacement(p) else { throw error }
            return try await lower(next)
        }
    }
}
