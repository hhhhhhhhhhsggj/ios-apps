import SwiftUI

/// 模型选择：直接列出所有云端模型，点一下即切换。
/// 配置（密钥/服务商）的编辑、删除、拉取放在分组头部的菜单里。
@MainActor
struct ModelPickerSheet: View {
    @EnvironmentObject var st: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var editing: Provider?
    @State private var confirmDelete: Provider?
    @State private var busyProvider: UUID?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(st.providers) { p in
                    providerSection(p)
                }

                Section {
                    Menu {
                        ForEach(Provider.presets) { preset in
                            Button {
                                var p = preset
                                p.id = UUID()
                                p.keyRef = UUID().uuidString
                                st.addProvider(p)
                                editing = p
                            } label: {
                                Text("\(preset.name) · \(preset.model)")
                            }
                        }
                    } label: {
                        Label("添加配置", systemImage: "plus.circle")
                    }
                }

                if let e = error {
                    Section {
                        Text(e).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background { LumoAuraBackground().ignoresSafeArea() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $editing) { p in
                ProviderEditor(provider: p).environmentObject(st)
            }
            .alert("删除这个配置？",
                   isPresented: Binding(
                    get: { confirmDelete != nil },
                    set: { if !$0 { confirmDelete = nil } })) {
                Button("删除", role: .destructive) {
                    if let p = confirmDelete { st.removeProvider(p) }
                    confirmDelete = nil
                }
                Button("取消", role: .cancel) { confirmDelete = nil }
            } message: {
                Text("会同时删除保存的 API Key。")
            }
        }
    }

    // MARK: 分组

    @ViewBuilder
    private func providerSection(_ p: Provider) -> some View {
        Section {
            let list = modelList(p)
            ForEach(list, id: \.self) { m in
                modelRow(p, m)
            }

            if p.models.isEmpty {
                Button {
                    Task { await refresh(p) }
                } label: {
                    HStack(spacing: 6) {
                        if busyProvider == p.id {
                            ProgressView().scaleEffect(0.7)
                        } else {
                            Image(systemName: "arrow.down.circle").font(.footnote)
                        }
                        Text(p.models.isEmpty
                             ? "从云端拉取完整列表"
                             : "重新拉取")
                            .font(.footnote)
                    }
                }
                .disabled(busyProvider != nil)
            }
        } header: {
            HStack(spacing: 6) {
                Text(p.name)
                if p.id == st.current?.id {
                    LumoPill(text: "当前", icon: "checkmark", tint: LumoTheme.violet)
                }
                Spacer()
                Menu {
                    Button {
                        editing = p
                    } label: { Label("编辑配置 / API Key", systemImage: "pencil") }
                    Button {
                        Task { await refresh(p) }
                    } label: { Label("拉取模型列表", systemImage: "arrow.down.circle") }
                    Divider()
                    Button(role: .destructive) {
                        confirmDelete = p
                    } label: { Label("删除配置", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                }
            }
        }
    }

    /// 优先用已保存的云端列表；没有就给出推荐 + 当前模型
    private func modelList(_ p: Provider) -> [String] {
        if !p.models.isEmpty { return p.models }
        var list = ModelSuggestions.forKind(p.kind, baseURL: p.baseURL)
        if !list.contains(p.model) {
            list.insert(p.model, at: 0)
        }
        return list
    }

    private func modelRow(_ p: Provider, _ m: String) -> some View {
        let selected = (p.id == st.current?.id && p.model == m)
        return Button {
            st.currentProviderID = p.id
            var np = p
            np.model = m
            st.update(np)
            st.save()
            dismiss()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: selected ? "sparkles" : "cpu")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(selected
                                     ? AnyShapeStyle(LumoTheme.gradient)
                                     : AnyShapeStyle(Color.secondary))
                    .frame(width: 16)

                Text(m)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular,
                                  design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(LumoTheme.gradient)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(colors: [LumoTheme.violet.opacity(0.13),
                                                      LumoTheme.blue.opacity(0.06)],
                                             startPoint: .leading, endPoint: .trailing))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(LumoTheme.violet.opacity(0.20), lineWidth: 0.6)
                        }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 拉取

    private func refresh(_ p: Provider) async {
        let key = st.apiKey(for: p)
        guard !key.isEmpty else {
            error = "「\(p.name)」还没填 API Key，点右侧 ⋯ → 编辑配置"
            return
        }
        busyProvider = p.id
        error = nil
        do {
            let list = try await LLMService.shared.fetchModels(provider: p, key: key)
            var np = p
            np.models = list
            if !list.contains(np.model), let first = list.first {
                np.model = first
            }
            st.update(np)
        } catch {
            self.error = "\(p.name)：\(error.localizedDescription)"
        }
        busyProvider = nil
    }
}
