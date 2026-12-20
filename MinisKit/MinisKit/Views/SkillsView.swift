import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct SkillsView: View {
    @ObservedObject private var store = SkillStore.shared
    @State private var msg = ""

    var body: some View {
        List {
            Section {
                Button {
                    FilePick.pick([.plainText, .item]) { u in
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
                }
            } header: {
                Text("导入")
            } footer: {
                Text("支持带 front matter 的 SKILL.md：\n---\nname: xxx\ndescription: 说明\n---\n技能正文…")
            }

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
                            Text(s.name)
                                .font(.system(size: 14, weight: .medium))
                            if !s.desc.isEmpty {
                                Text(s.desc)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .onDelete { idx in
                    for i in idx { store.delete(store.skills[i].name) }
                }
            } header: {
                Text("\(store.skills.count) 个技能")
            } footer: {
                Text("对话里可以直接说「用 xxx 技能」，或者让模型自己用 skill_write 建一个。删掉的技能不会立刻消失：正文还在它的版本记录里——还留在列表里的进详情回滚，已经不在的看下面「已删除技能的版本」。")
            }

            SkillOrphanRevisionsSection()

            if let n = store.lastNote {
                Section {
                    Text(n)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("最近一次操作")
                }
            }
        }
        .navigationTitle("技能")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.reload() }
    }
}

@MainActor
struct SkillDetailView: View {
    let skill: Skill
    @ObservedObject private var store = SkillStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !skill.desc.isEmpty {
                    Text(skill.desc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text(skill.body)
                    .font(.system(size: 13, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SkillCapabilitySection(skill: skill)
                SkillRevisionSection(skillName: skill.name)
            }
            .padding(16)
        }
        .navigationTitle(skill.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
