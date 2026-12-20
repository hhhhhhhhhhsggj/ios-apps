import SwiftUI

@MainActor
struct SettingsView: View {
    @ObservedObject private var st = AppState.shared
    @ObservedObject private var dsh = DSHBridge.shared
    @State private var editing: Provider?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(st.providers) { p in
                        Button {
                            editing = p
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).foregroundStyle(.primary)
                                    Text("\(p.kind.label) · \(p.model)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if p.id == st.current?.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                                if st.apiKey(for: p).isEmpty {
                                    Image(systemName: "exclamationmark.circle")
                                        .foregroundStyle(.orange)
                                        .font(.footnote)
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
                                st.addProvider(preset)
                            }
                        }
                    } label: {
                        Label("添加模型", systemImage: "plus.circle")
                    }
                } header: {
                    Text("模型")
                } footer: {
                    Text("点一项修改地址和密钥；左滑删除。")
                }

                Section {
                    HStack {
                        Text("DSH 插件宿主")
                        Spacer()
                        Text(dsh.running ? "运行中" : "未启动")
                            .foregroundStyle(dsh.running ? .green : .secondary)
                    }
                    HStack {
                        Text("已注册工具")
                        Spacer()
                        Text(dsh.toolNames.isEmpty ? "0" : "\(dsh.toolNames.count) 个")
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        dsh.start()
                    } label: {
                        Label("启动 DSH 插件宿主", systemImage: "play.circle")
                    }
                    .disabled(dsh.running)
                } header: {
                    Text("DSH 插件（Node）")
                } footer: {
                    Text("把 DSH 插件的 npm 包解压到 Documents/dsh/plugins/<名字>/（含 index.js）。")
                }

                Section("插件运行时") {
                    HStack {
                        Text("引擎")
                        Spacer()
                        Text(Runtime.shared.ready ? "就绪" : "初始化中")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("插件索引")
                        Spacer()
                        Text(PluginStore.shared.items.isEmpty
                             ? "未加载"
                             : "\(PluginStore.shared.items.count) 个")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("关于") {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"]
                             as? String ?? "0.1")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("运行时")
                        Spacer()
                        Text("WebKit + JavaScriptCore")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { p in
                ProviderEditor(provider: p)
            }
        }
    }
}

// MARK: - 编辑模型

struct ProviderEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var st = AppState.shared

    @State private var p: Provider
    @State private var key = ""
    @State private var showKey = false

    init(provider: Provider) {
        _p = State(initialValue: provider)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    Picker("协议", selection: $p.kind) {
                        ForEach(ProviderKind.allCases) { k in
                            Text(k.label).tag(k)
                        }
                    }
                    TextField("名称", text: $p.name)
                    TextField("Base URL", text: $p.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("模型名", text: $p.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    if showKey {
                        TextField("API Key", text: $key)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField("API Key", text: $key)
                    }
                    Button(showKey ? "隐藏" : "显示") {
                        showKey.toggle()
                    }
                    .font(.footnote)
                } header: {
                    Text("密钥")
                } footer: {
                    Text("存在系统钥匙串里，不写进配置文件。")
                }

                Section("参数") {
                    HStack {
                        Text("温度")
                        Slider(value: Binding(
                            get: { p.temperature ?? 0.7 },
                            set: { p.temperature = $0 }
                        ), in: 0...2, step: 0.1)
                        Text(String(format: "%.1f", p.temperature ?? 0.7))
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 30)
                    }
                    HStack {
                        Text("最大输出")
                        Spacer()
                        TextField("默认", value: Binding(
                            get: { p.maxTokens ?? 0 },
                            set: { p.maxTokens = $0 == 0 ? nil : $0 }
                        ), format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                    }
                }

                Section {
                    Button("设为当前模型") {
                        st.currentProviderID = p.id
                    }
                    .disabled(p.id != st.current?.id ? false : false)
                }
            }
            .navigationTitle(p.name.isEmpty ? "模型" : p.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        st.update(p)
                        st.setAPIKey(key, for: p)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                key = st.apiKey(for: p)
            }
        }
    }
}
