import SwiftUI

// MARK: - 代理

@MainActor
struct LumoNetworkProxyView: View {
    @ObservedObject private var model = LumoNetworkSettingsModel.shared
    @State private var editing: LumoProxyDraft?
    @State private var deleting: LumoProxyConfig?

    var body: some View {
        Form {
            if model.settings.proxies.isEmpty {
                Section {
                    LumoNetworkFeedback(symbol: "tray", text: "还没有自配代理",
                                        detail: "点下方「添加代理」填写 HTTP / HTTPS / SOCKS5 上游代理；添加后到「网络路由」把模型、MCP 或网页请求指向它。")
                }
            } else {
                Section {
                    ForEach(model.settings.proxies) { proxy in
                        proxyRow(proxy)
                    }
                } header: {
                    Text("自配代理（\(model.settings.proxies.count)）")
                } footer: {
                    LumoNetworkHint("代理只在被「网络路由」选中时使用；删除代理会让引用它的路由回到默认。")
                }
            }

            Section {
                Button {
                    editing = LumoProxyDraft(config: LumoProxyConfig(), isNew: true)
                } label: {
                    Label("添加代理", systemImage: "plus.circle.fill")
                        .font(.body.weight(.medium))
                }
            }

            Section {
                ForEach(LumoNetworkScope.allCases) { scope in
                    LumoNetworkValueRow(title: scope.title, value: scopeRouteText(scope))
                }
            } header: {
                Text("当前使用情况")
            } footer: {
                LumoNetworkHint(model.settings.routingEnabled
                    ? "以上是 LumoNetworkPolicy 现在会给各 scope 使用的路由。"
                    : "网络路由总开关已关闭：自配代理暂停，所有请求都按「跟随系统」发出。")
            }

            Section("说明") {
                ForEach(LumoNetworkPolicyNotes.proxy, id: \.self) { note in
                    LumoNetworkHint(note)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { draft in
            LumoNetworkProxyEditor(draft: draft)
        }
        .confirmationDialog("删除这个代理？", isPresented: deleteBinding, titleVisibility: .visible, presenting: deleting) { proxy in
            Button("删除「\(proxy.name)」", role: .destructive) {
                delete(proxy)
            }
            Button("取消", role: .cancel) {
                deleting = nil
            }
        } message: { proxy in
            Text("删除后无法恢复；引用它的路由会自动回到「跟随默认 / 跟随系统」，保存的代理密码也会从 Keychain 移除。")
        }
    }

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        )
    }

    @ViewBuilder
    private func proxyRow(_ proxy: LumoProxyConfig) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(proxy.name.isEmpty ? "（未命名代理）" : proxy.name)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(proxy.kind.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
            }
            Text(proxy.endpointText + (proxy.username.isEmpty ? "" : " · 认证用户：\(proxy.username)"))
                .font(.footnote.monospaced())
                .foregroundStyle(.secondary)
            let used = usages(for: proxy)
            if used.isEmpty {
                Text("尚未被任何路由使用")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("被路由使用：\(used.joined(separator: "、"))" + (model.settings.routingEnabled ? "" : "（路由总开关关闭，暂停生效）"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 18) {
                Button("编辑") {
                    editing = LumoProxyDraft(config: proxy, isNew: false)
                }
                .buttonStyle(.borderless)
                .font(.subheadline)
                Button("删除", role: .destructive) {
                    deleting = proxy
                }
                .buttonStyle(.borderless)
                .font(.subheadline)
            }
        }
        .padding(.vertical, 3)
    }

    private func usages(for proxy: LumoProxyConfig) -> [String] {
        var list: [String] = []
        if model.settings.defaultRoute == .proxy(proxy.id) { list.append("默认路由") }
        for scope in LumoNetworkScope.allCases where model.settings.scopedRoutes[scope.rawValue] == .proxy(proxy.id) {
            list.append(scope.title)
        }
        return list
    }

    private func scopeRouteText(_ scope: LumoNetworkScope) -> String {
        let settings = model.settings
        guard settings.routingEnabled else { return "跟随系统（路由已关闭）" }
        return settings.title(for: settings.route(for: scope.rawValue))
    }

    private func delete(_ proxy: LumoProxyConfig) {
        var next = model.settings
        next.proxies.removeAll { $0.id == proxy.id }
        model.settings = next.sanitized()
        deleting = nil
    }
}

// MARK: - 编辑草稿

struct LumoProxyDraft: Identifiable {
    let config: LumoProxyConfig
    let isNew: Bool
    var id: String { "\(config.id.uuidString)|\(isNew ? "new" : "edit")" }
}

// MARK: - 添加 / 编辑代理

@MainActor
private struct LumoNetworkProxyEditor: View {
    let draft: LumoProxyDraft

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var model = LumoNetworkSettingsModel.shared
    @State private var config: LumoProxyConfig
    @State private var portText: String
    @State private var saveError: String?

    init(draft: LumoProxyDraft) {
        self.draft = draft
        _config = State(initialValue: draft.config)
        _portText = State(initialValue: String(draft.config.port))
    }

    private var issues: [String] { config.validate() }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称（用于在路由里选择）", text: $config.name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("类型", selection: $config.kind) {
                        ForEach(LumoProxyKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    TextField("主机（IP 或域名，不含 http://）", text: $config.host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("端口（1–65535）", text: $portText)
                        .keyboardType(.numberPad)
                        .onChange(of: portText) { _, newValue in
                            config.port = Int(newValue.trimmingCharacters(in: .whitespaces)) ?? 0
                        }
                } header: {
                    Text("上游代理")
                } footer: {
                    LumoNetworkHint(config.kind.detail)
                }

                Section {
                    TextField("用户名（可选）", text: $config.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密码（可选，只存 Keychain）", text: $config.password)
                } header: {
                    Text("代理认证")
                } footer: {
                    LumoNetworkHint("不需要认证就都留空；密码保存在本机 Keychain，不写进偏好文件。")
                }

                if let saveError {
                    Section {
                        Text(saveError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if !issues.isEmpty {
                    Section("需要修正") {
                        ForEach(issues, id: \.self) { issue in
                            LumoNetworkFeedback(symbol: "exclamationmark.triangle.fill", text: issue, tint: .orange)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(draft.isNew ? "添加代理" : "编辑代理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!issues.isEmpty)
                }
            }
        }
    }

    private func save() {
        let problems = config.validate()
        guard problems.isEmpty else {
            saveError = "未保存：" + problems.joined(separator: "；")
            return
        }
        saveError = nil
        var cleaned = config
        cleaned.name = cleaned.name.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.host = cleaned.host.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.username = cleaned.username.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = model.settings
        if draft.isNew {
            next.proxies.append(cleaned)
        } else if let index = next.proxies.firstIndex(where: { $0.id == cleaned.id }) {
            next.proxies[index] = cleaned
        } else {
            next.proxies.append(cleaned)
        }
        model.settings = next.sanitized()
        dismiss()
    }
}
