import SwiftUI

struct PromptTemplate: Identifiable, Hashable, Codable {
    var id: String { title }
    let icon: String
    let title: String
    let hint: String
    let text: String
}

/// 用户自定义的提示词，和内置模板合并显示
@MainActor
final class PromptStore: ObservableObject {
    static let shared = PromptStore()
    private let key = "prompts.custom.v1"

    @Published var custom: [PromptTemplate] = []

    init() { load() }

    var all: [PromptTemplate] { PromptLibrary.all + custom }

    func load() {
        guard let d = UserDefaults.standard.data(forKey: key),
              let v = try? JSONDecoder().decode([PromptTemplate].self, from: d)
        else { return }
        custom = v
    }

    func save() {
        if let d = try? JSONEncoder().encode(custom) {
            UserDefaults.standard.set(d, forKey: key)
        }
    }

    func add(_ t: PromptTemplate) {
        custom.append(t)
        save()
    }

    func update(_ t: PromptTemplate) {
        if let i = custom.firstIndex(where: { $0.id == t.id }) {
            custom[i] = t
            save()
        }
    }

    func delete(at offsets: IndexSet) {
        custom.remove(atOffsets: offsets)
        save()
    }
}

enum PromptLibrary {
    static let all: [PromptTemplate] = [
        PromptTemplate(icon: "globe", title: "做个网页",
                       hint: "生成单文件 HTML 到 work/",
                       text: "帮我做一个网页：所有样式和脚本内联在一个 HTML 文件里，写到 work/ 下，做完用 open_url 打开预览。需求："),
        PromptTemplate(icon: "text.alignleft", title: "总结要点",
                       hint: "长文压成几条",
                       text: "把下面的内容总结成要点，保留数字和结论，控制在 5 条以内：\n\n"),
        PromptTemplate(icon: "character.book.closed", title: "翻译",
                       hint: "中英互译，保持语气",
                       text: "翻译成英文，保持原意和语气，专业术语保留原文：\n\n"),
        PromptTemplate(icon: "chevron.left.forwardslash.chevron.right", title: "改代码",
                       hint: "定位问题并给修改",
                       text: "看下这段代码哪里有问题，直接用 fs_edit 改好，然后说明改了什么：\n\n"),
        PromptTemplate(icon: "magnifyingglass", title: "查资料",
                       hint: "搜完给结论",
                       text: "帮我查一下，先用 web_search 找资料，再用 web_read 读正文，最后给我结论和出处："),
        PromptTemplate(icon: "wand.and.stars", title: "润色",
                       hint: "更自然、更短",
                       text: "把下面这段改得更自然、更简洁，不要改变意思：\n\n"),
        PromptTemplate(icon: "list.bullet.clipboard", title: "拆步骤",
                       hint: "把模糊需求变成可执行步骤",
                       text: "把这件事拆成可执行的步骤，按顺序列出来，每步说明用什么工具："),
        PromptTemplate(icon: "lightbulb", title: "给方案",
                       hint: "列 3 个思路再推荐",
                       text: "给这件事 3 个不同思路，比较优缺点，然后推荐一个并说明理由："),
        PromptTemplate(icon: "envelope", title: "写邮件",
                       hint: "正式、得体、有礼貌",
                       text: "帮我写一封邮件，语气得体，结构清晰，开头点明来意、中间说清楚、结尾给出下一步：\n\n"),
        PromptTemplate(icon: "doc.text", title: "写周报",
                       hint: "做了什么 + 进展 + 下周计划",
                       text: "把下面这些整理成一份周报，分三块：本周完成、当前进展、下周计划。语气简洁务实：\n\n"),
        PromptTemplate(icon: "bubble.left.and.bubble.right", title: "朋友圈文案",
                       hint: "自然不油腻",
                       text: "帮我写一条朋友圈文案，口语化、不油腻、不堆砌形容词，可以带一点具体细节：\n\n"),
        PromptTemplate(icon: "textformat.size", title: "起标题",
                       hint: "给 5 个备选",
                       text: "给下面这段内容起 5 个标题，风格各不相同（直白、悬念、数字、提问、口语）：\n\n"),
        PromptTemplate(icon: "curlybraces", title: "解释代码",
                       hint: "逐行说人话",
                       text: "解释下面这段代码在干什么，逐段说人话，最后指出可能的坑：\n\n")
    ]
}

@MainActor
struct PromptLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var draft: String

    @ObservedObject private var store = PromptStore.shared
    @State private var editing: PromptTemplate?
    @State private var editTitle = ""
    @State private var editHint = ""
    @State private var editText = ""
    @State private var creating = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(PromptLibrary.all) { t in
                        cell(t)
                    }
                } header: {
                    Text("内置")
                }

                let pluginPresets = PluginNativeUI.items(kind: .promptPreset)
                if !pluginPresets.isEmpty {
                    Section("插件") {
                        ForEach(Array(pluginPresets.enumerated()), id: \.element.item.id) { _, entry in
                            Button {
                                if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft = entry.item.payload }
                                else { draft += "\\n\\n" + entry.item.payload }
                                dismiss()
                            } label: {
                                Label(entry.item.title, systemImage: entry.item.symbol)
                            }
                            Text("来自 \(entry.plugin) · \(entry.item.subtitle)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    if store.custom.isEmpty {
                        Text("还没有自定义提示词")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.custom) { t in
                        cell(t)
                    }
                    .onDelete { store.delete(at: $0) }
                } header: {
                    Text("我的")
                } footer: {
                    Text("左滑删除。删除只影响自定义的，内置模板不会动。")
                }
            }
            .navigationTitle("提示词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        creating = true
                        editTitle = ""
                        editHint = ""
                        editText = ""
                    } label: {
                        Image(systemName: "plus")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $editing) { t in
                editor(for: t)
            }
            .sheet(isPresented: $creating) {
                editor(for: nil)
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func cell(_ t: PromptTemplate) -> some View {
        Button {
            if draft.trimmingCharacters(in: .whitespaces).isEmpty {
                draft = t.text
            } else {
                draft += "\n\n" + t.text
            }
            dismiss()
        } label: {
            HStack(spacing: 11) {
                Image(systemName: t.icon)
                    .font(.system(size: 15))
                    .foregroundStyle(.tint)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(t.hint.isEmpty ? String(t.text.prefix(30)) : t.hint)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "arrow.down.left.circle")
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 2)
        }
        .swipeActions(edge: .trailing) {
            if store.custom.contains(where: { $0.id == t.id }) {
                Button {
                    if let i = store.custom.firstIndex(where: { $0.id == t.id }) {
                        store.delete(at: IndexSet(integer: i))
                    }
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
        .contextMenu {
            Button {
                editTitle = t.title
                editHint = t.hint
                editText = t.text
                if store.custom.contains(where: { $0.id == t.id }) {
                    editing = t
                } else {
                    creating = true
                }
            } label: {
                Label(store.custom.contains(where: { $0.id == t.id }) ? "编辑" : "另存为我的",
                      systemImage: "square.and.pencil")
            }
        }
    }

    @ViewBuilder
    private func editor(for original: PromptTemplate?) -> some View {
        NavigationStack {
            Form {
                Section {
                    TextField("标题", text: $editTitle)
                    TextField("一句话说明", text: $editHint)
                }
                Section {
                    TextEditor(text: $editText)
                        .font(.system(size: 13))
                        .frame(minHeight: 160)
                } header: {
                    Text("内容")
                }
            }
            .navigationTitle(original == nil ? "新建提示词" : "编辑提示词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        editing = nil
                        creating = false
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        let t = PromptTemplate(
                            icon: original?.icon ?? "text.bubble",
                            title: editTitle.trimmingCharacters(in: .whitespaces),
                            hint: editHint.trimmingCharacters(in: .whitespaces),
                            text: editText)
                        if t.title.isEmpty || t.text.isEmpty { return }
                        if original == nil {
                            store.add(t)
                        } else {
                            store.update(t)
                        }
                        editing = nil
                        creating = false
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
