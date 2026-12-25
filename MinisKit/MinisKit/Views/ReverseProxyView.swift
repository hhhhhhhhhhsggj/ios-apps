import SwiftUI

/// 本机反代设置：Trae / WorkBuddy（也可自行加目标）→ 本机 http://127.0.0.1:8091/proxy/<id>/...
@MainActor
struct ReverseProxyView: View {
    @ObservedObject private var store = ReverseProxyStore.shared
    @State private var loginTarget: ReverseTarget?

    var body: some View {
        Form {
            Section {
                HStack {
                    Circle()
                        .fill(store.running ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                    Text(store.running ? "运行中" : "已停止")
                    Spacer()
                    Button(store.running ? "停止" : "启动") {
                        store.save()
                        if store.running { store.stop() } else { store.start() }
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .font(.footnote)
                }
                HStack {
                    Text("端口")
                    Spacer()
                    TextField("8091", value: $store.port, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .onChange(of: store.port) { _, _ in store.restart() }
                }
                if let e = store.lastError {
                    Text(e).font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("本机反代（仅 127.0.0.1）")
            } footer: {
                Text("独立于静态站点服务，单独端口，只监听回环地址。其它 App / Minis 在 Lumo 前台运行时可用 http://127.0.0.1:端口/proxy/<id>/... 访问你配置的上游。切后台后 iOS 可能暂停监听。")
            }

            ForEach($store.targets) { $t in
                Section {
                    Toggle("启用 \(t.name)", isOn: $t.enabled)
                        .onChange(of: t.enabled) { _, _ in store.restart() }
                    TextField("上游 Base URL，例如 https://api.example.com/v1", text: $t.baseURL)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onSubmit { store.restart() }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("额外请求头（JSON）").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $t.headersJSON)
                            .font(.caption.monospaced())
                            .frame(minHeight: 64)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .scrollContentBackground(.hidden)
                        Text("例如 {\"Authorization\":\"Bearer xxx\"}")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        store.restart()
                    } label: {
                        Label("保存并应用", systemImage: "checkmark.circle")
                    }
                    if t.baseURL.isEmpty {
                        Text("还没有填上游地址。把 Trae / WorkBuddy 的 API 地址填进来即可。")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Text("本地地址：\(store.endpointURL(for: t))")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    Divider()

                    Text("账号绑定").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    TextField("登录页 URL，例如 https://www.trae.ai/", text: Binding(
                        get: { t.loginURL ?? "" },
                        set: { t.loginURL = $0.isEmpty ? nil : $0; store.save() }))
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    if let acc = store.accounts[t.id] {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已绑定 \(acc.domain)").font(.footnote)
                                Text("\(acc.cookieCount) 个 Cookie · \(acc.boundAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("解绑", role: .destructive) {
                                store.unbindAccount(t.id)
                                store.restart()
                            }
                            .font(.footnote)
                        }
                    } else {
                        Button {
                            loginTarget = t
                        } label: {
                            Label("登录并绑定账号", systemImage: "person.crop.circle.badge.plus")
                        }
                    }
                    Text("在 App 内打开登录页，登录完成后点「完成绑定」，该站点的 Cookie 会保存（文件保护）并在反代转发时自动带上。未绑定也可以只用上面的额外请求头里的 Token。")
                        .font(.caption2).foregroundStyle(.secondary)
                } header: {
                    Text(t.name)
                }
            }

            Section("日志") {
                if store.logs.isEmpty {
                    Text("暂无").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.logs.prefix(10).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("本机反代")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $loginTarget) { t in
            AccountLoginView(target: t)
        }
    }
}
