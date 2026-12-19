import SwiftUI

@MainActor
struct TasksView: View {
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("子 Agent").tag(0)
                Text("记忆").tag(1)
                Text("技能").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 6)

            switch tab {
            case 0: SubAgentList()
            case 1: MemoryPanel()
            default: SkillPanel()
            }
        }
        .navigationTitle("任务")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 子 Agent

@MainActor
struct SubAgentList: View {
    @StateObject private var pool = SubAgentPool.shared
    @State private var showNew = false
    @State private var title = ""
    @State private var prompt = ""

    var body: some View {
        List {
            Section {
                Button {
                    title = ""; prompt = ""; showNew = true
                } label: { Label("新建子 Agent", systemImage: "plus.circle") }
            }

            if pool.tasks.isEmpty {
                Text("还没有子 agent 任务").foregroundStyle(.secondary)
            }

            ForEach(pool.tasks.reversed()) { t in
                NavigationLink {
                    SubDetail(task: t)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(t.title).font(.headline)
                            Spacer()
                            Text(t.state.rawValue)
                                .font(.caption)
                                .foregroundStyle(color(t.state))
                        }
                        if !t.result.isEmpty {
                            Text(t.result)
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Text("\(String(format: "%.1f", t.elapsed))s · \(t.allowedTools.isEmpty ? "全部工具" : "\(t.allowedTools.count) 个工具")")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .swipeActions {
                    if t.state == .running || t.state == .queued {
                        Button("取消", role: .destructive) { pool.cancel(t.id) }
                    }
                }
            }
        }
        .alert("新建子 Agent", isPresented: $showNew) {
            TextField("标题", text: $title)
            TextField("任务说明", text: $prompt, axis: .vertical)
            Button("派发") {
                guard !prompt.isEmpty else { return }
                pool.submit(SubTask(title: title.isEmpty ? "子任务" : title,
                                    prompt: prompt))
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func color(_ s: SubTask.State) -> Color {
        switch s {
        case .done: return .green
        case .failed: return .red
        case .running: return .blue
        case .cancelled: return .gray
        case .queued: return .orange
        }
    }
}

@MainActor
struct SubDetail: View {
    let task: SubTask

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("状态", value: task.state.rawValue)
                LabeledContent("轮数上限", value: ToolRounds.label(task.maxRounds))
                LabeledContent("耗时", value: String(format: "%.1fs", task.elapsed))
                if !task.allowedTools.isEmpty {
                    LabeledContent("工具", value: task.allowedTools.joined(separator: ", "))
                }
                Divider()
                Text("任务").font(.caption).foregroundStyle(.secondary)
                Text(task.prompt).font(.callout)
                Divider()
                Text("结果").font(.caption).foregroundStyle(.secondary)
                Text(task.result.isEmpty ? "(暂无)" : task.result)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                Divider()
                Text("过程").font(.caption).foregroundStyle(.secondary)
                ForEach(task.transcript) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("[\(m.role.rawValue)]").font(.caption2).foregroundStyle(.tertiary)
                        Text(m.text).font(.caption)
                        ForEach(m.toolCalls) { tc in
                            Text("→ \(tc.name)").font(.caption2).foregroundStyle(.blue)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle(task.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 记忆

@MainActor
struct MemoryPanel: View {
    @StateObject private var mem = MemoryStore.shared
    @State private var globalText = ""
    @State private var editing = false

    var body: some View {
        List {
            Section("GLOBAL.md") {
                if editing {
                    TextEditor(text: $globalText)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 160)
                    HStack {
                        Button("保存") {
                            mem.writeGlobal(globalText); editing = false
                        }
                        Button("取消") { editing = false }
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(mem.global.isEmpty ? "(空)" : mem.global)
                        .font(.system(.caption, design: .monospaced))
                    Button("编辑") {
                        globalText = mem.global; editing = true
                    }
                }
            }

            Section("每日日志（\(mem.dailies.count)）") {
                if mem.dailies.isEmpty {
                    Text("(无)").foregroundStyle(.secondary)
                }
                ForEach(mem.dailies, id: \.name) { d in
                    DisclosureGroup(d.name) {
                        Text(d.text)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .onAppear { mem.reload() }
    }
}

// MARK: - 技能

@MainActor
struct SkillPanel: View {
    @StateObject private var store = SkillStore.shared

    var body: some View {
        List {
            if store.skills.isEmpty {
                Text("没有技能。把 SKILL.md 放进 skills/<名字>/ 即可。")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.skills) { s in
                NavigationLink {
                    ScrollView {
                        Text(s.body)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding()
                    }
                    .navigationTitle(s.name)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name).font(.headline)
                        Text(s.desc).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { store.reload() }
    }
}
