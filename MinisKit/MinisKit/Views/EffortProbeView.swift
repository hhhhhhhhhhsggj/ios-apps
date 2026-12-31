import SwiftUI

/// This screen performs no network I/O until the user confirms a request count.
@MainActor struct EffortProbeView: View {
    let provider: Provider
    let apiKey: String
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var results: EffortEvidence.Record = [:]
    @State private var choices: [String] = []
    @State private var confirm = false
    @State private var checking = ""
    @State private var task: Task<Void,Never>?
    @State private var ticket = UUID()
    @State private var hint = ""
    @State private var autoFallback = false
    private var conflict: Bool { EffortEvidence.conflict(provider) }
    private var disabled: Bool { task != nil || apiKey.isEmpty || provider.model.isEmpty || conflict || provider.kind != .openAI }
    private var tiers: [String] {
        let core = ReasoningEffortLevel.allCases.reversed().compactMap { ReasoningEffortCatalog.wireValue($0.rawValue) }
        let extra = ReasoningEffortCatalog.customWords([selection] + (DSHInputChipStore.shared.active?.options ?? []))
        return core + extra
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("模型",value:provider.model)
                    LabeledContent("接口",value:URL(string:provider.baseURL)?.host ?? "请检查地址")
                    if conflict {
                        Text("额外请求体指定了 model、reasoning 或 reasoning_effort，会覆盖或干扰档位。请先移除这些键再探测。")
                            .foregroundStyle(.orange).font(.footnote)
                    } else if apiKey.isEmpty { Text("请先填写 API Key。") }
                    if task != nil {
                        HStack { ProgressView(); Text("正在探测 \(checking)"); Spacer(); Button("停止") { stop() } }
                    } else {
                        Button("优先探测 Ultra → xhigh → high") { ask(["ultra","xhigh","high"]) }.disabled(disabled)
                        Button("探测全部候选（\(tiers.count) 档）") { ask(tiers) }.disabled(disabled)
                    }
                    if !hint.isEmpty { Text(hint).font(.footnote).foregroundStyle(.secondary) }
                } footer: {
                    Text("不会读取历史、系统提示、附件或工具。只检测 OpenAI 兼容接口的 reasoning_effort，使用非流式短请求。接受参数不代表引擎按该档运行，推理 token 数也不能证明强度。")
                }
                Section("按档探测 · 点击右侧单测") {
                    ForEach(tiers,id:\.self) { word in tierRow(word) }
                    Button("改用默认（不发送强度字段）") { select("default") }.disabled(task != nil || conflict)
                }
                Section {
                    Toggle("拒绝时尝试已接受的较低档",isOn:$autoFallback)
                        .disabled(conflict)
                        .onChange(of:autoFallback) { _, value in UserDefaults.standard.set(value,forKey:EffortEvidence.fallbackKey(provider)) }
                    Button("清除本模型记录",role:.destructive) {
                        EffortEvidence.clear(provider); results = [:]; hint = ""; autoFallback = false
                    }.disabled(task != nil)
                } footer: {
                    Text("默认不回退。开启后，流式和普通请求仅在明确的参数拒绝时尝试一次已通过探测的较低档，可能增加请求；不修改你的原始选择。按配置、地址和模型保存 7 天，网络失败不记为拒绝。")
                }
            }
            .navigationTitle("探测思考强度").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
            .onAppear { results = EffortEvidence.read(provider); autoFallback = UserDefaults.standard.bool(forKey:EffortEvidence.fallbackKey(provider)) }
            .onDisappear { stop() }
            .alert("发送 \(choices.count) 次独立测试？",isPresented:$confirm) {
                Button("确认探测") { run() }
                Button("取消",role:.cancel) {}
            } message: {
                Text("模型：\(provider.model)\n档位：\(choices.joined(separator:", "))\n每次请求 96 个输出 token 上限，可能产生费用。仅发送固定算术题、鉴权和你配置的请求头。")
            }
        }
    }
    private func tierRow(_ word: String) -> some View {
        let observation = results[word]
        return HStack(spacing:10) {
            VStack(alignment:.leading,spacing:3) {
                Text((selection == word ? "✓ " : "") + word).font(.callout.monospaced().bold())
                Text(observation?.label ?? "未探测").font(.caption)
                    .foregroundStyle(observation?.state == .rejected ? Color.red : Color.secondary)
                if let observation {
                    HStack(spacing:5) {
                        Text(observation.date,style:.relative)
                        if let n = observation.reasoningTokens { Text("· 推理 \(n) tokens") }
                    }.font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if observation?.accepted == true {
                Button("选用") { select(word) }.disabled(task != nil || conflict)
            }
            Button("探测") { ask([word]) }.disabled(disabled)
        }.buttonStyle(.borderless)
    }
    private func select(_ word: String) { selection = word; dismiss() }
    private func ask(_ words: [String]) { choices = words; confirm = true }
    private func stop() { ticket = UUID(); task?.cancel(); task = nil; checking = "" }
    private func run() {
        guard !disabled else { return }
        let current = UUID(); ticket = current; hint = ""
        let batch = choices
        task = Task { @MainActor in
            defer { if current == ticket { task = nil; checking = "" } }
            for word in batch {
                guard current == ticket, !Task.isCancelled else { return }
                checking = word
                do {
                    let (value,usage) = try await LLMService.shared.probeEffort(word,provider:provider,key:apiKey)
                    guard !Task.isCancelled, current == ticket else { return }
                    results[word] = value
                    if !usage.isEmpty {
                        TokenStats.shared.record(UsageEntry(provider:provider.name,model:provider.model,prompt:usage.prompt,completion:usage.completion,cached:usage.cached))
                    }
                    EffortEvidence.update(provider,word:word,observation:value)
                    if value.state == .unknown, value.http != 200 {
                        hint = "无法确定是否为强度问题，已停止剩余请求。请检查模型、密钥、额度或 token 上限参数。"; return
                    }
                } catch {
                    guard !Task.isCancelled, current == ticket else { return }
                    hint = "探测未完成，请检查网络、地址及鉴权。已保留此前的记录。"; return
                }
            }
            if let best = ["ultra","xhigh","high","medium","low","minimal"].first(where:{ results[$0]?.accepted == true }) {
                hint = "最高已接受候选：\(best)。点「选用」可切换，不会自动改档。"
            } else { hint = "本轮探测结束。可用默认档省略强度字段。" }
        }
    }
}

@MainActor struct EffortProbeButton: View {
    let provider: Provider
    let apiKey: String
    @Binding var selection: String
    @State private var show = false
    var body: some View {
        Button { show = true } label: { Label("探测思考强度 · Ultra",systemImage:"waveform.path.ecg") }
            .sheet(isPresented:$show) { EffortProbeView(provider:provider,apiKey:apiKey,selection:$selection) }
    }
}
