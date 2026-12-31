import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var st: AppState
    @State private var editing: Provider?
    @State private var balance: String = ""
    @State private var checking = false
    @AppStorage("pref.ctxTokens") private var ctxTokens = 128_000

    var body: some View {
        Group {
            List {
                Section("Providers") {
                    ForEach(st.providers) { p in
                        Button {
                            editing = p
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).foregroundStyle(.primary)
                                    Text("\(p.kind.label) · \(p.model)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if p.id == st.current?.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                    .onDelete { idx in
                        for i in idx { st.removeProvider(st.providers[i]) }
                    }

                    Menu {
                        ForEach(Provider.presets) { preset in
                            Button(preset.name) {
                                var p = preset
                                p.keyRef = UUID().uuidString
                                if p.id == preset.id { p.id = UUID() }
                                st.addProvider(p)
                            }
                        }
                    } label: {
                        Label("添加 Provider", systemImage: "plus.circle")
                    }
                }

                Section("余额") {
                    Button {
                        Task { await checkBalance() }
                    } label: {
                        HStack {
                            Label("查询 DeepSeek 余额", systemImage: "yensign.circle")
                            Spacer()
                            if checking { ProgressView() }
                        }
                    }
                    .disabled(checking)
                    if !balance.isEmpty {
                        Text(balance)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }

                Section {
                    Picker("上下文上限", selection: $ctxTokens) {
                        Text("32k").tag(32_000)
                        Text("64k").tag(64_000)
                        Text("128k").tag(128_000)
                        Text("200k").tag(200_000)
                        Text("400k").tag(400_000)
                        Text("1M").tag(1_000_000)
                    }
                    HStack {
                        Text("压缩时机")
                        Spacer()
                        Text("达到 \(ctxTokens / 1000 * 8 / 10)k 时由模型自动摘要")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("上下文")
                } footer: {
                    Text("超过阈值后，较早的消息会被模型总结成一段摘要再发送；对话记录本身不会删除。")
                }

                Section {
                    Toggle("流式输出", isOn: Binding(
                        get: { UserDefaults.standard.object(forKey: "pref.streaming") == nil
                            ? true
                            : UserDefaults.standard.bool(forKey: "pref.streaming") },
                        set: { UserDefaults.standard.set($0, forKey: "pref.streaming") }
                    ))
                } header: {
                    Text("回复方式")
                } footer: {
                    Text("开：逐字显示（推荐）。关：等全部生成完再一次性出现，网络不稳时更不容易断。")
                }

                Section("关于") {
                    row("工具数量", "\(ToolRunner.specs.count)")
                    row("控制台", "JavaScriptCore 内置")
                    row("依赖", "无第三方")
                    row("版本", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                }
            }
            .navigationTitle("模型与密钥")
            .sheet(item: $editing) { p in
                ProviderEditor(provider: p)
                    .environmentObject(st)
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
            Spacer()
            Text(v).foregroundStyle(.secondary)
        }
    }

    private func checkBalance() async {
        guard let p = st.current else { balance = "未选择 provider"; return }
        let key = st.apiKey(for: p)
        guard !key.isEmpty else { balance = "该 provider 未填 API Key"; return }
        checking = true
        balance = ""
        do {
            let r = try await LLMService.shared.deepseekBalance(key: key, baseURL: p.baseURL)
            if r.infos.isEmpty {
                balance = "无数据（available=\(r.available)）"
            } else {
                balance = r.infos.map {
                    "\($0.currency) 总 \($0.total)｜赠金 \($0.granted)｜充值 \($0.toppedUp)"
                }.joined(separator: "\n") + "\n状态: \(r.available ? "可用" : "不可用")"
            }
        } catch {
            balance = "查询失败：\(error.localizedDescription)"
        }
        checking = false
    }
}

// MARK: - Provider 编辑器

@MainActor
struct ProviderEditor: View {
    @EnvironmentObject var st: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var p: Provider
    @State private var key = ""
    @State private var models: [String] = []
    @State private var loading = false
    @State private var msg: String?
    @State private var msgIsError = false
    @State private var showModels = false

    // 高级参数
    @State private var tempText = ""
    @State private var topPText = ""
    @State private var maxTokText = ""
    @State private var budgetText = ""
    @State private var reasoning = ReasoningEffortCatalog.defaultWord
    /// 候选来自 Core/ReasoningEffort.swift 的统一目录（内置八档 + 自定义词）
    @State private var effortOptions: [ReasoningEffortOption] = ReasoningEffortCatalog.options()
    @State private var effortSource: ReasoningEffortSource = .fallback
    @State private var sysOverride = ""
    @State private var extraHeaders = ""
    @State private var extraBody = ""

    init(provider: Provider) {
        _p = State(initialValue: provider)
    }

    var body: some View {
        NavigationStack {
            Form {
                protocolSection
                addressSection
                keySection
                modelSection
                if !p.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ImageInputSection(provider: p, apiKey: key).id(LLMService.visionKey(p) + p.baseURL)
                }
                advancedSection
                promptSection
                extraSection
                actionSection
            }
            .navigationTitle(p.name.isEmpty ? "模型配置" : p.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }.fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showModels) { modelSheet }
            .onChange(of:EffortEvidence.key(p)) { _, _ in refreshEffort() }
            .onChange(of:reasoning) { _, _ in refreshEffort() }
            .onAppear {
                key = st.apiKey(for: p)
                tempText = p.temperature.map { String(format: "%g", $0) } ?? ""
                topPText = p.topP.map { String(format: "%g", $0) } ?? ""
                maxTokText = p.maxTokens.map(String.init) ?? ""
                budgetText = p.thinkingBudget.map(String.init) ?? ""
                let effort = ReasoningEffortMemo.shared.resolution(
                    providerKey: ReasoningEffortCatalog.providerKey(kind: p.kind.rawValue,
                                                                   baseURL: p.baseURL,
                                                                   model: p.model),
                    model: p.model)
                effortOptions = effort.options(current: p.reasoningEffort)
                effortSource = effort.source
                reasoning = ReasoningEffortCatalog.normalize(p.reasoningEffort)
                sysOverride = p.systemOverride ?? ""
                extraHeaders = p.extraHeaders ?? ""
                extraBody = p.extraBody ?? ""
            }
        }
    }

    // MARK: 分区

    @ViewBuilder
    private var protocolSection: some View {
        Section {
            Picker("协议", selection: $p.kind) {
                ForEach(ProviderKind.allCases) { k in
                    Text(k.label).tag(k)
                }
            }
            .onChange(of: p.kind) { _, k in applyDefaults(k) }

            TextField("显示名称", text: $p.name)
        } header: {
            Text("协议")
        } footer: {
            Text(kindHint)
        }
    }

    @ViewBuilder
    private var addressSection: some View {
        Section {
            TextField("https://api.deepseek.com", text: $p.baseURL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
        } header: {
            Text("接口地址")
        } footer: {
            Text("只填域名即可，会自动补 /v1；也可以直接粘贴完整端点。")
        }
    }

    @ViewBuilder
    private var keySection: some View {
        Section {
            SecureField("sk-…", text: $key)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            Button {
                Task { await testConnection() }
            } label: {
                HStack {
                    Label("测试并拉取模型", systemImage: "bolt.horizontal.circle")
                    Spacer()
                    if loading { ProgressView() }
                }
            }
            .disabled(loading)

            if let m = msg {
                Text(m)
                    .font(.caption)
                    .foregroundStyle(msgIsError ? .red : .green)
                    .textSelection(.enabled)
            }
        } header: {
            Text("API Key")
        } footer: {
            Text("存于系统 Keychain，不写入 UserDefaults。")
        }
    }

    @ViewBuilder
    private var modelSection: some View {
        Section {
            HStack {
                TextField("模型名", text: $p.model)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !models.isEmpty {
                    Button("选择") { showModels = true }
                        .font(.footnote)
                }
            }
            if !p.models.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9))
                    Text("已保存 \(p.models.count) 个可选模型")
                        .font(.caption2)
                }
                .foregroundStyle(.green)
            }
        } header: {
            Text("模型")
        } footer: {
            Text("先填 Key 点上面的按钮拉取，或直接手填。")
        }
    }

    @ViewBuilder
    private var actionSection: some View {
        Section {
            if st.providers.contains(where: { $0.id == p.id }) {
                Button("删除这个配置", role: .destructive) {
                    st.removeProvider(p)
                    dismiss()
                }
            }
        }
    }

    private var modelSheet: some View {
        NavigationStack {
            List(models, id: \.self) { m in
                Button {
                    p.model = m
                    showModels = false
                } label: {
                    HStack {
                        Text(m).foregroundStyle(.primary)
                        Spacer()
                        if m == p.model {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
            }
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showModels = false }
                }
            }
        }
    }

    // MARK: 逻辑

    private var kindHint: String {
        switch p.kind {
        case .openAI:
            return "兼容 OpenAI 协议的服务：DeepSeek、Moonshot、硅基流动、通义、Ollama 等。填对应的域名即可。"
        case .anthropic:
            return "Anthropic 官方接口，Base URL 一般是 https://api.anthropic.com"
        case .gemini:
            return "Google AI Studio 的 Gemini 接口。"
        case .localGGUF:
            return "Lumo 内置 llama.cpp，在手机本机离线运行 GGUF；从本地模型页面选择已安装模型。"
        }
    }

    private func applyDefaults(_ k: ProviderKind) {
        let known = ["DeepSeek", "Moonshot", "硅基流动", "通义千问",
                     "本地 Ollama", "Claude", "Gemini", "OpenAI 兼容"]
        guard p.name.isEmpty || known.contains(p.name) else { return }
        switch k {
        case .openAI:
            p.name = "OpenAI 兼容"
            if p.baseURL.isEmpty || p.baseURL.contains("anthropic")
                || p.baseURL.contains("googleapis") {
                p.baseURL = "https://api.openai.com"
                p.model = "gpt-4o-mini"
            }
        case .anthropic:
            p.name = "Claude"
            p.baseURL = "https://api.anthropic.com"
            p.model = "claude-sonnet-4-20250514"
        case .gemini:
            p.name = "Gemini"
            p.baseURL = "https://generativelanguage.googleapis.com"
            p.model = "gemini-2.0-flash"
        case .localGGUF:
            p.name = "本地 GGUF"
            p.baseURL = "local://gguf"
            p.model = "lumo-local"
            p.localModelID = nil
        }
        models = []
        msg = nil
    }

    private func testConnection() async {
        loading = true
        msg = nil
        msgIsError = false
        do {
            let list = try await LLMService.shared.fetchModels(provider: p, key: key)
            models = list
            // 全部保存，便于在对话页随时切换
            p.models = list
            msg = "连接成功，已保存 \(list.count) 个模型，可在对话页切换"
            msgIsError = false
            if !list.contains(p.model), let first = list.first {
                p.model = first
            }
        } catch {
            msg = error.localizedDescription
            msgIsError = true
            models = []
        }
        loading = false
    }

    @ViewBuilder
    private var advancedSection: some View {
        Section {
            if p.kind == .openAI {
                Picker("思考强度", selection: $reasoning) {
                    ForEach(effortOptions) { option in
                        Text(option.title).tag(option.id)
                    }
                }
                EffortProbeButton(provider:probeProfile,apiKey:key,selection:$reasoning)
            }
            numField("温度", $tempText, "0–2")
            numField("Top P", $topPText, "0–1")
            numField("最大输出", $maxTokText, "tokens")
            if p.kind == .anthropic || p.kind == .gemini { numField("思考预算", $budgetText, "≥1024") }
        } header: {
            Text("高级参数")
        } footer: {
            Text("留空使用服务端默认。思考强度用于 OpenAI 系（候选来源：\(effortSource.label)）；思考预算用于 Claude / Gemini。")
        }
    }

    @ViewBuilder
    private var promptSection: some View {
        Section {
            TextEditor(text: $sysOverride)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 70)
        } header: {
            Text("系统提示词覆盖")
        } footer: {
            Text("留空使用内置提示词。")
        }
    }

    @ViewBuilder
    private var extraSection: some View {
        Section {
            TextEditor(text: $extraHeaders)
                .font(.system(size: 11, design: .monospaced))
                .frame(minHeight: 46)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        } header: {
            Text("额外请求头")
        } footer: {
            Text("JSON，例如 {\"X-Title\": \"Lumo\"}")
        }

        Section {
            TextEditor(text: $extraBody)
                .font(.system(size: 11, design: .monospaced))
                .frame(minHeight: 56)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        } header: {
            Text("额外请求体")
        } footer: {
            Text("JSON，会合并进请求体，例如 {\"chat_template_kwargs\": {\"thinking\": true}}")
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

    private func refreshEffort() {
        let profile = EffortEvidence.read(p)
        let accepted = profile.keys.sorted().filter { profile[$0]?.accepted == true }
        effortOptions = ReasoningEffortCatalog.options(current:reasoning,customWords:accepted,source:.probed)
        effortSource = !accepted.isEmpty ? .probed : ReasoningEffortInference.supportsEffort(model:p.model) ? .inferred : .fallback
    }

    private var probeProfile: Provider {
        var profile = p
        profile.extraHeaders = extraHeaders.isEmpty ? nil : extraHeaders
        profile.extraBody = extraBody.isEmpty ? nil : extraBody
        return profile
    }

    private func applyAdvanced() {
        p.temperature = Double(tempText)
        p.topP = Double(topPText)
        p.maxTokens = Int(maxTokText)
        p.thinkingBudget = Int(budgetText)
        p.reasoningEffort = ReasoningEffortCatalog.wireValue(reasoning)
        p.systemOverride = sysOverride.isEmpty ? nil : sysOverride
        p.extraHeaders = extraHeaders.isEmpty ? nil : extraHeaders
        p.extraBody = extraBody.isEmpty ? nil : extraBody
    }

    private func save() {
        applyAdvanced()
        if !key.isEmpty { st.setAPIKey(key, for: p) }
        if st.providers.contains(where: { $0.id == p.id }) {
            st.update(p)
        } else {
            st.addProvider(p)
        }
        if st.currentProviderID == nil { st.currentProviderID = p.id }
        dismiss()
    }
}
