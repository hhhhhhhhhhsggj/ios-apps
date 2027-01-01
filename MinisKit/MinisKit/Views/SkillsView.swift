import SwiftUI
import UniformTypeIdentifiers

// MARK: - 技能页（全局）与 会话里的技能页（多一层按会话控制）

@MainActor
struct SkillsView: View {
    @ObservedObject private var store = SkillStore.shared
    @State private var msg = ""
    /// 有会话 id 时，多出「本会话可用」与「路由提示」两段
    let conversation: UUID?

    /// 技能页（全局开关；设置页里用这个）
    init() {
        conversation = nil
    }

    /// 会话里的技能页（按会话启用 / 停用 + 路由提示预览）
    init(conversation: UUID) {
        self.conversation = conversation
    }

    var body: some View {
        Form {
            if let c = conversation {
                LumoSkillSessionSection(conversation: c)
                routingHintSection(c)
            }
            installSection
            globalSection
            installedSection
            SkillOrphanRevisionsSection()
            if let n = store.lastNote {
                Section {
                    Text(n)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("最近一次操作")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("技能")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.reload() }
    }

    // MARK: 路由提示（只列名字 + 短说明）

    private func routingHintSection(_ c: UUID) -> some View {
        let hint = store.routingHint(in: c)
        let total = store.modelInvocable(in: c).count
        return Section {
            if hint.isEmpty {
                Text("这个会话里没有能被模型自动挑的技能（都停用了，或都写着 disable-model-invocation）。用户点名仍然可以用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(hint)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("路由提示（\(total) 个可自动挑，最多 \(LumoSkillLimits.maxRoutingChars) 字）")
        } footer: {
            Text("真正塞给模型的只有这一段：技能目录名 + 一句短说明（description 截到 \(LumoSkillLimits.maxRoutingDescChars) 字）。技能正文不会进提示，模型需要时得自己用 skill_read 读；disable-model-invocation 的技能不会出现在这里。")
        }
    }

    // MARK: 安装

    private var installSection: some View {
        Section {
            NavigationLink {
                LumoSkillInstallView()
            } label: {
                Label("安装技能包…", systemImage: "shippingbox")
            }

            Button {
                FilePick.pick([UTType(filenameExtension: "md") ?? .plainText, .plainText, .item]) { u in
                    guard let u else { return }
                    msg = store.importFile(u)
                }
            } label: {
                Label("从 .md 文件导入", systemImage: "square.and.arrow.down")
            }

            if !msg.isEmpty {
                Text(msg)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("安装")
        } footer: {
            Text("「安装技能包」支持公开 GitHub 仓库 / 目录、ZIP、本地文件夹和内置的 Emil 设计技能包（17 个技能，离线）：先预检、勾选、再明确点导入。同名已有技能不覆盖，不执行任何第三方脚本。\n单个 .md 导入会覆盖同名技能，覆盖前先留一版。")
        }
    }

    // MARK: 全局启用

    @ViewBuilder
    private var globalSection: some View {
        if !store.skills.isEmpty {
            Section {
                ForEach(store.skills) { s in
                    Toggle(isOn: Binding(get: { store.isEnabled(s.name, in: nil) },
                                        set: { store.setEnabled(s.name, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(s.name == s.title ? "目录：\(s.name)" : "目录：\(s.name) · 显示名：\(s.title)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            } header: {
                Text("全局启用（\(store.skills.filter { store.activation.isGloballyEnabled($0.name) }.count) / \(store.skills.count)）")
            } footer: {
                Text("停用只是不再读它：目录、参考文档和版本记录都原样留着，随时能再打开。会话里的开关在会话的技能页里单独设。")
            }
        }
    }

    // MARK: 已安装

    private var installedSection: some View {
        Section {
            if store.skills.isEmpty {
                Text("还没有技能")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.skills) { s in
                NavigationLink {
                    SkillDetailView(skill: s)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(s.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if s.disableModelInvocation {
                                Text("仅手动")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            if !store.activation.isGloballyEnabled(s.name) {
                                Text("已停用")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !s.desc.isEmpty {
                            Text(s.desc)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Text(metaLine(s))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("\(store.skills.count) 个技能")
        } footer: {
            Text("删掉的技能不会立刻消失：正文还在它的版本记录里——还留在列表里的进详情回滚，已经不在的看下面「已删除技能的版本」。技能目录名和显示名是分开存的：目录名唯一、只拿它做路径，同名技能互不影响。")
        }
    }

    private func metaLine(_ s: Skill) -> String {
        var bits: [String] = []
        if s.name != s.title { bits.append("目录：\(s.name)") }
        bits.append(s.files.isEmpty ? "只有 SKILL.md" : "另有 \(s.files.count) 份参考文档")
        bits.append("正文 \(s.body.count) 字")
        return bits.joined(separator: " · ")
    }
}

// MARK: - 技能详情

@MainActor
struct SkillDetailView: View {
    let skill: Skill
    @ObservedObject private var store = SkillStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var pendingDelete = false
    @State private var msg = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if skill.name != skill.title {
                    Text("目录：\(skill.name)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                if !skill.desc.isEmpty {
                    Text(skill.desc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if skill.disableModelInvocation {
                    Text("这个技能写着 disable-model-invocation: 模型不会自己挑它，需要用户在请求里点名。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(skill.body)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !skill.files.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        LumoSectionTitle(title: "参考文档（\(skill.files.count)）")
                        ForEach(skill.files, id: \.self) { f in
                            NavigationLink {
                                LumoSkillAssetView(skillName: skill.name, file: f)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                    Text(f)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                        Text("只按纯文本读，不执行里面的任何内容。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                SkillCapabilitySection(skill: skill)
                SkillRevisionSection(skillName: skill.name)

                VStack(alignment: .leading, spacing: 6) {
                    LumoSectionTitle(title: "删除")
                    Button(role: .destructive) {
                        pendingDelete = true
                    } label: {
                        Text("删除这个技能")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text("删除前会先把整个目录收进版本记录，删掉之后还能从「已删除技能的版本」回滚恢复。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !msg.isEmpty {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle(skill.title)
        .navigationBarTitleDisplayMode(.inline)
        .alert("删除技能「\(skill.title)」？", isPresented: $pendingDelete) {
            Button("删除", role: .destructive) {
                store.delete(skill.name)
                msg = store.lastNote ?? "已删除"
                dismiss()
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("目录 skills/\(skill.name) 会被删掉（先留一份版本记录）；`skills/` 里同名目录以外的任何东西都不会被碰。")
        }
    }
}
