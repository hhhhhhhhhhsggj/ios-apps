import SwiftUI

/// 当前模型的推理/生成参数，从顶部小模型下拉进入
@MainActor
struct ModelParamsSheet: View {
    @EnvironmentObject var st: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var effort = ReasoningEffortCatalog.defaultWord
    /// 候选来自 Core/ReasoningEffort.swift 的统一目录（内置八档 + 服务商自定义词）
    @State private var effortOptions: [ReasoningEffortOption] = ReasoningEffortCatalog.options()
    @State private var temp = ""
    @State private var topP = ""
    @State private var maxTok = ""
    @State private var budget = ""

    private var provider: Provider? { st.current }

    var body: some View {
        NavigationStack {
            Form {
                if let p = provider {
                    Section {
                        row("服务商", p.name)
                        row("模型", p.model)
                    } header: {
                        Text("当前")
                    }

                    ImageInputSection(provider: p, apiKey: st.apiKey(for: p)).id(LLMService.visionKey(p) + p.baseURL)
                    Section {
                        if p.kind == .openAI {
                            Picker("思考强度", selection: $effort) {
                                ForEach(effortOptions) { option in
                                    Text(option.title).tag(option.id)
                                }
                            }
                            EffortProbeButton(provider:p,apiKey:st.apiKey(for:p),selection:$effort)
                        } else if p.kind == .anthropic || p.kind == .gemini {
                            numField("思考预算", $budget, "≥1024")
                        } else {
                            Text("本地 GGUF 不发送思考强度字段。")
                        }
                    } header: {
                        Text("推理")
                    } footer: {
                        Text("思考强度用于 OpenAI 系（reasoning_effort）；思考预算用于 Claude / Gemini（thinkingBudget）。")
                    }

                    Section("生成") {
                        numField("温度", $temp, "0–2")
                        numField("Top P", $topP, "0–1")
                        numField("最大输出", $maxTok, "tokens")
                    }

                    Section {
                        Text("生成参数由同一服务商下的模型共用；图片开关按模型独立保存。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("还没有配置模型").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("模型参数")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }.fontWeight(.semibold)
                }
            }
            .onAppear(perform: load)
            .onChange(of:effort) { _, word in
                if !effortOptions.contains(where: { $0.id == word }) {
                    effortOptions.append(ReasoningEffortCatalog.option(for:word,source:.probed))
                }
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
            Spacer()
            Text(v)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func numField(_ label: String,
                          _ text: Binding<String>,
                          _ hint: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(hint, text: text)
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
                .font(.system(size: 13, design: .monospaced))
                .frame(maxWidth: 120)
        }
    }

    private func load() {
        guard let p = provider else { return }
        let catalog = ReasoningEffortMemo.shared.resolution(
            providerKey: ReasoningEffortCatalog.providerKey(kind: p.kind.rawValue,
                                                           baseURL: p.baseURL,
                                                           model: p.model),
            model: p.model)
        effortOptions = catalog.options(current: p.reasoningEffort)
        effort = ReasoningEffortCatalog.normalize(p.reasoningEffort)
        temp = p.temperature.map { String(format: "%g", $0) } ?? ""
        topP = p.topP.map { String(format: "%g", $0) } ?? ""
        maxTok = p.maxTokens.map(String.init) ?? ""
        budget = p.thinkingBudget.map(String.init) ?? ""
    }

    private func save() {
        guard let current = provider, var p = st.providers.first(where:{ $0.id == current.id }) else { dismiss(); return }
        p.reasoningEffort = ReasoningEffortCatalog.wireValue(effort)
        p.temperature = Double(temp)
        p.topP = Double(topP)
        p.maxTokens = Int(maxTok)
        p.thinkingBudget = Int(budget)
        st.update(p)
        st.save()
        dismiss()
    }
}
