import SwiftUI

/// 插件配置界面（现状：只有静态核对过配置表的插件才会出现，例如 dsh-emotion 0.4.x）。
///
/// 为什么需要它：dsh-emotion 的浏览器半包只在对话输入区挂一枚情绪 chip（slot conversation.input.left），
/// 既没有可独立打开的页面，也要靠宿主 webServer 的 /emotion/api 路由才有内容；
/// 而它真正的用户可调项是 schemastery Config 里的 5 个字段，这些只存在于 profile 的 cordis.patch.yml。
/// Lumo 里没有 DSH profile，所以这里做的是：按插件公开的 Config 读写一份本机记录 + 生成可复制的 patch 片段。
/// 不编造设置项、不填密钥、不假装宿主已经生效。
@MainActor
struct DSHPluginConfigSheet: View {
    @ObservedObject private var model: DSHConfigModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    init(plugin: DSHWebPlugin, schema: DSHConfigSchema) {
        _model = ObservedObject(wrappedValue: DSHConfigModel(plugin: plugin, schema: schema))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    boundary
                    fields
                    if let err = model.error {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .lumoCard(radius: 14, elevated: false)
                    }
                    if !model.savedNote.isEmpty {
                        Text(model.savedNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .lumoCard(radius: 14, elevated: false)
                    }
                    snippetCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
            .background(LumoAuraBackground(intensity: 0.85))
            .navigationTitle("插件配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { model.save() }
                        .disabled(!model.dirty)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            LumoIconTile(symbol: "slider.horizontal.3", gradient: [LumoTheme.violet, LumoTheme.blue], size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.plugin.displayName)
                    .font(.headline)
                Text(model.plugin.packageName + (model.plugin.version.isEmpty ? "" : " v\(model.plugin.version)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .lumoCard(radius: 18)
    }

    private var boundary: some View {
        VStack(alignment: .leading, spacing: 6) {
            LumoSectionTitle(title: "这些字段从哪来")
            Text(model.schema.basis)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Lumo 里没有 DSH 的 profile / cordis.patch.yml，宿主半侧也没有加载这个插件（它 inject 了 Lumo 不提供的服务），所以这里保存的只是本机记录：Documents/dsh/config/\(model.plugin.id).json。要让它真正生效，请把下面的片段贴进你自己的 profile。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let at = model.savedAt {
                Text("上次保存：" + Self.stamp.string(from: at))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 16, elevated: false)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            LumoSectionTitle(title: "配置项（\(model.schema.fields.count)）")
            ForEach(model.schema.fields) { f in
                fieldRow(f)
            }
        }
    }

    @ViewBuilder
    private func fieldRow(_ f: DSHConfigField) -> some View {
        let binding = Binding<String>(
            get: { model.values[f.key] ?? f.defaultValue },
            set: { model.values[f.key] = $0; model.dirty = true }
        )
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(f.label)
                    .font(.system(size: 14, weight: .medium))
                Spacer(minLength: 0)
                Text(f.key)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            switch f.kind {
            case .choice(let options):
                Picker(f.label, selection: binding) {
                    ForEach(options, id: \.self) { o in
                        Text(o).tag(o)
                    }
                }
                .pickerStyle(.segmented)
            case .number, .text:
                TextField(f.defaultValue, text: binding)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 14, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
            Text(f.note + "（插件默认值：\(f.defaultValue)）")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 14, elevated: false)
    }

    private var snippetCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                LumoSectionTitle(title: "profile 片段")
                Spacer(minLength: 0)
                Button {
                    UIPasteboard.general.string = model.snippet
                    copied = true
                } label: {
                    Text(copied ? "已复制" : "复制")
                        .font(.caption.weight(.semibold))
                }
                Button("恢复默认") { model.resetToDefaults() }
                    .font(.caption.weight(.semibold))
            }
            Text(model.snippet)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 16, elevated: false)
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}

/// 一个「配置」按钮：只有存在核对过的配置表时才显示。
@MainActor
struct DSHPluginConfigButton: View {
    let plugin: DSHWebPlugin
    var compact = true
    @State private var showing = false

    var body: some View {
        if let schema = DSHConfigStore.schema(for: plugin) {
            Button {
                showing = true
            } label: {
                if compact {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.06), in: Circle())
                } else {
                    Label("配置", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                }
            }
            .buttonStyle(LumoPressStyle())
            .accessibilityLabel("配置 \(plugin.displayName)")
            .sheet(isPresented: $showing) {
                DSHPluginConfigSheet(plugin: plugin, schema: schema)
            }
        }
    }
}
