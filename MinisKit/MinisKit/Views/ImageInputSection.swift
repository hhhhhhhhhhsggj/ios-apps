import SwiftUI
import UIKit
import CryptoKit

/// An explicit probe uses one plain chat call with no history, tool definitions or user images.
@MainActor struct ImageInputSection: View {
    let provider: Provider
    let apiKey: String
    @AppStorage private var enabled: Bool
    @AppStorage private var passedAt: Double
    @State private var result = ""
    @State private var confirm = false
    @State private var pending: Task<Void, Never>?
    @State private var testID = UUID()

    init(provider: Provider, apiKey: String) {
        self.provider = provider
        self.apiKey = apiKey
        let key = LLMService.visionKey(provider)
        _enabled = AppStorage(wrappedValue: LLMService.visionSupport(for: provider), key)
        let endpoint = SHA256.hash(data: Data(provider.baseURL.utf8)).map { String(format: "%02x", $0) }.joined()
        _passedAt = AppStorage(wrappedValue: 0.0, key + ".pass." + endpoint)
    }

    var body: some View {
        Section {
            Toggle(isOn: $enabled) { Label("发送图片", systemImage: "photo") }
                .onChange(of: enabled) { _, on in if !on { cancel(); result = "" } }
            if enabled {
                HStack {
                    Text(passedAt > 0 ? "测试已通过" : "识图能力未验证").font(.subheadline)
                    Spacer()
                    if pending != nil {
                        ProgressView()
                        Button("取消") { cancel() }
                    } else {
                        Button(passedAt > 0 ? "重新测试" : "测试识图") { confirm = true }
                            .disabled(apiKey.isEmpty || provider.model.isEmpty)
                    }
                }
                if !result.isEmpty { Text(result).font(.footnote).textSelection(.enabled) }
                else if passedAt > 0 { Text(Date(timeIntervalSince1970:passedAt), style:.date).font(.caption).foregroundStyle(.secondary) }
            }
        } header: { Text("图片输入 · " + provider.model).textCase(nil) } footer: { Text(enabled ? "仅此模型，即时保存。图片和历史图像可随请求发送；能否读图取决于服务商。测试只发送随机数字图。" : "本模型不再发送图片；含图的新消息会在本机提示。开关即时保存。") }
        .confirmationDialog("测试 \(provider.model) 的识图能力？", isPresented:$confirm, titleVisibility:.visible) {
            Button("发送一张测试图") { probe() }
            Button("取消",role:.cancel) {}
        } message: {
            Text("向 \(URL(string:provider.baseURL)?.host ?? "当前服务商") 发送一次独立请求，可能产生少量费用。不会使用你的相册、聊天记录或工具。")
        }
        .onDisappear { cancel() }
    }

    private func cancel() { testID = UUID(); pending?.cancel(); pending = nil }

    private func probe() {
        guard enabled, pending == nil, !apiKey.isEmpty else { return }
        let ticket = UUID(); testID = ticket; result = ""
        let digits = (0..<6).map { _ in String(Int.random(in: 0...9)) }.joined()
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        let data = UIGraphicsImageRenderer(size:CGSize(width:480,height:168),format:fmt).pngData { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x:0,y:0,width:480,height:168))
            let label = digits as NSString
            let style: [NSAttributedString.Key:Any] = [.font:UIFont.monospacedDigitSystemFont(ofSize:104,weight:.medium),.foregroundColor:UIColor.black]
            let size = label.size(withAttributes:style)
            label.draw(at:CGPoint(x:(480-size.width)/2,y:(168-size.height)/2),withAttributes:style)
        }
        var input = ChatMessage.user("Read the six digits in the image. Return only the digits, including any leading zeros.")
        input.imageData = data
        var p = provider
        p.systemOverride = nil; p.extraBody = nil; p.maxTokens = 512; p.thinkingBudget = nil; p.reasoningEffort = nil
        pending = Task { @MainActor in
            defer { if ticket == testID { pending = nil } }
            do {
                let reply = try await LLMService.shared.chat(provider:p,key:apiKey,system:"",messages:[input],tools:[])
                guard ticket == testID, !Task.isCancelled else { return }
                if !reply.usage.isEmpty {
                    TokenStats.shared.record(UsageEntry(provider:p.name,model:p.model,prompt:reply.usage.prompt,completion:reply.usage.completion,cached:reply.usage.cached))
                }
                let correct = reply.text.trimmingCharacters(in:.whitespacesAndNewlines) == digits
                passedAt = correct ? Date().timeIntervalSince1970 : 0
                result = correct ? "读数 \(digits) 与测试图一致。" : "接口返回了回复，但未准确读出测试图。请核实网关是否透传图片。"
            } catch {
                guard ticket == testID, !Task.isCancelled else { return }
                if case LLMError.http(let status, _) = error {
                    result = "本次未验证：HTTP \(status)。请检查服务商、额度、模型和图片格式。"
                } else { result = "本次未验证：网络、配置或响应异常，请检查连接后重试。" }
            }
        }
    }
}
