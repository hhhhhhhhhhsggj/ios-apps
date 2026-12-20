import SwiftUI
import UIKit

// MARK: - 任务

@MainActor
struct TasksView: View {
    @State private var tab = 0

    var body: some View {
        ZStack {
            LumoAuraBackground(intensity: 0.85).ignoresSafeArea()

            VStack(spacing: 0) {
                LumoSegmentBar(items: ["子 Agent", "记忆", "技能"], selection: $tab)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 10)

                switch tab {
                case 0: SubAgentList()
                case 1: MemoryPanel()
                default: SkillPanel()
                }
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
    @State private var query = ""

    private var runningCount: Int { pool.tasks.filter { $0.state == .running }.count }
    private var queuedCount: Int { pool.tasks.filter { $0.state == .queued }.count }
    private var doneCount: Int { pool.tasks.filter { $0.state == .done }.count }
    private var failedCount: Int { pool.tasks.filter { $0.state == .failed }.count }

    private var filtered: [SubTask] {
        let list = Array(pool.tasks.reversed())
        let k = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !k.isEmpty else { return list }
        return list.filter {
            $0.title.lowercased().contains(k)
                || $0.prompt.lowercased().contains(k)
                || $0.result.lowercased().contains(k)
        }
    }

    private var summarySubtitle: String {
        if pool.tasks.isEmpty {
            return "还没有任务 · 并发上限 \(pool.concurrency)"
        }
        var parts: [String] = []
        if runningCount > 0 { parts.append("运行中 \(runningCount)") }
        if queuedCount > 0 { parts.append("排队 \(queuedCount)") }
        if doneCount > 0 { parts.append("完成 \(doneCount)") }
        if failedCount > 0 { parts.append("失败 \(failedCount)") }
        if parts.isEmpty { parts.append("共 \(pool.tasks.count) 个任务") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summary

                if !pool.tasks.isEmpty {
                    LumoSearchField(placeholder: "搜索标题、说明或结果", text: $query)
                }

                LumoGradientButton(title: "新建子 Agent", icon: "plus") {
                    title = ""
                    prompt = ""
                    showNew = true
                }

                if filtered.isEmpty {
                    if pool.tasks.isEmpty {
                        LumoEmptyState(
                            icon: "square.stack.3d.up",
                            title: "还没有子 Agent 任务",
                            message: "把一件可以独立完成的事交给子 Agent：独立上下文、独立工具集，可并发运行、随时取消。"
                        )
                    } else {
                        LumoEmptyState(
                            icon: "sparkle.magnifyingglass",
                            title: "没有匹配的子任务",
                            message: "没有找到包含「\(query)」的任务，换个更短的关键词试试。"
                        ) {
                            Button {
                                query = ""
                            } label: {
                                Text("清除搜索")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(LumoTheme.violet)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(LumoTheme.violet.opacity(0.12), in: Capsule())
                                    .overlay {
                                        Capsule().strokeBorder(LumoTheme.violet.opacity(0.22),
                                                               lineWidth: 0.6)
                                    }
                            }
                            .buttonStyle(LumoPressStyle(scale: 0.95))
                        }
                    }
                } else {
                    LumoSectionTitle(title: "任务 · \(filtered.count)")
                    VStack(spacing: 0) {
                        ForEach(filtered) { t in
                            if t.id != filtered.first?.id {
                                LumoRowDivider(leading: 57)
                            }
                            row(t)
                        }
                    }
                    .lumoCard(radius: 22, elevated: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: query)
        .alert("新建子 Agent", isPresented: $showNew) {
            TextField("标题（可留空）", text: $title)
            TextField("任务说明", text: $prompt, axis: .vertical)
            Button("派发") { submit() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("子 Agent 拥有独立上下文与工具集，可并发运行。")
        }
    }

    private var summary: some View {
        LumoSummaryCard(
            symbol: "square.stack.3d.up.fill",
            colors: [LumoTheme.indigo, LumoTheme.violet],
            title: "子 Agent",
            subtitle: summarySubtitle,
            pill: runningCount > 0 ? "运行中" : (pool.tasks.isEmpty ? nil : "空闲"),
            pillIcon: runningCount > 0 ? "bolt.fill" : "checkmark",
            pillTint: runningCount > 0 ? LumoTheme.blue : .green
        )
    }

    // MARK: 行

    private func row(_ t: SubTask) -> some View {
        HStack(spacing: 4) {
            NavigationLink {
                SubDetail(task: t)
            } label: {
                HStack(alignment: .top, spacing: 11) {
                    LumoIconTile(symbol: symbolFor(t.state),
                                 gradient: colorsFor(t.state), size: 30)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(t.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text(t.state.rawValue)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(colorFor(t.state))
                        }

                        if !t.result.isEmpty {
                            Text(t.result)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        } else if !t.prompt.isEmpty && t.state != .running {
                            Text(t.prompt)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .multilineTextAlignment(.leading)
                        }

                        Text("\(String(format: "%.1f", t.elapsed))s · 轮数 \(ToolRounds.label(t.maxRounds)) · \(t.allowedTools.isEmpty ? "全部工具" : "\(t.allowedTools.count) 个工具")")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.quaternary)
                        .padding(.top, 6)
                }
                .padding(.leading, 13)
                .padding(.trailing, 8)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(LumoPressStyle(scale: 0.99))

            if t.state == .running || t.state == .queued {
                Button {
                    pool.cancel(t.id)
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 21))
                        .foregroundStyle(Color.red.opacity(0.85))
                        .frame(width: 34, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消 \(t.title)")
                .padding(.trailing, 6)
            }
        }
        .contextMenu {
            if t.state == .running || t.state == .queued {
                Button(role: .destructive) {
                    pool.cancel(t.id)
                } label: { Label("取消任务", systemImage: "stop.circle") }
            }
            Button {
                UIPasteboard.general.string = t.result.isEmpty ? t.prompt : t.result
            } label: { Label("复制内容", systemImage: "doc.on.doc") }
        }
    }

    private func submit() {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return }
        let raw = title.trimmingCharacters(in: .whitespacesAndNewlines)
        pool.submit(SubTask(title: raw.isEmpty ? "子任务" : raw, prompt: p))
        title = ""
        prompt = ""
    }

    private func colorFor(_ s: SubTask.State) -> Color {
        switch s {
        case .done:      return .green
        case .failed:    return .red
        case .running:   return LumoTheme.blue
        case .cancelled: return .gray
        case .queued:    return .orange
        }
    }

    private func symbolFor(_ s: SubTask.State) -> String {
        switch s {
        case .done:      return "checkmark"
        case .failed:    return "exclamationmark.triangle.fill"
        case .running:   return "bolt.fill"
        case .cancelled: return "slash.circle.fill"
        case .queued:    return "hourglass"
        }
    }

    private func colorsFor(_ s: SubTask.State) -> [Color] {
        switch s {
        case .done:
            return [Color(red: 0.20, green: 0.78, blue: 0.52), LumoTheme.cyan]
        case .failed:
            return [Color(red: 0.94, green: 0.35, blue: 0.42), Color(red: 0.98, green: 0.55, blue: 0.72)]
        case .running:
            return [LumoTheme.blue, LumoTheme.violet]
        case .cancelled:
            return [Color(white: 0.55), Color(white: 0.40)]
        case .queued:
            return [Color(red: 0.98, green: 0.62, blue: 0.30), LumoTheme.violet]
        }
    }
}

// MARK: - 子任务详情

@MainActor
struct SubDetail: View {
    let task: SubTask

    private var hasResult: Bool { !task.result.isEmpty }

    var body: some View {
        ZStack {
            LumoAuraBackground(intensity: 0.7).ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LumoSummaryCard(
                        symbol: symbolFor(task.state),
                        colors: colorsFor(task.state),
                        title: task.title,
                        subtitle: "\(task.state.rawValue) · \(String(format: "%.1f", task.elapsed))s · 轮数 \(ToolRounds.label(task.maxRounds))",
                        pill: task.state.rawValue,
                        pillIcon: "circle.fill",
                        pillTint: colorFor(task.state)
                    )

                    LumoSectionTitle(title: "任务")
                    card {
                        Text(task.prompt.isEmpty ? "(无任务说明)" : task.prompt)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }

                    LumoSectionTitle(title: "结果")
                    card {
                        Text(hasResult ? task.result : "(暂无结果)")
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(hasResult ? Color.primary : Color.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !task.allowedTools.isEmpty {
                        LumoSectionTitle(title: "限定工具 · \(task.allowedTools.count)")
                        card {
                            Text(task.allowedTools.joined(separator: " · "))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !task.transcript.isEmpty {
                        LumoSectionTitle(title: "过程 · \(task.transcript.count)")
                        VStack(spacing: 0) {
                            ForEach(task.transcript) { m in
                                if m.id != task.transcript.first?.id {
                                    LumoRowDivider(leading: 15)
                                }
                                transcriptRow(m)
                            }
                        }
                        .lumoCard(radius: 22)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 30)
            }
        }
        .navigationTitle(task.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: false)
    }

    private func transcriptRow(_ m: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("[\(m.role.rawValue)]")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(LumoTheme.violet.opacity(0.9))
            if !m.text.isEmpty {
                Text(m.text)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
            ForEach(m.toolCalls) { tc in
                Text("→ \(tc.name)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LumoTheme.blue)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
    }

    private func colorFor(_ s: SubTask.State) -> Color {
        switch s {
        case .done:      return .green
        case .failed:    return .red
        case .running:   return LumoTheme.blue
        case .cancelled: return .gray
        case .queued:    return .orange
        }
    }

    private func symbolFor(_ s: SubTask.State) -> String {
        switch s {
        case .done:      return "checkmark"
        case .failed:    return "exclamationmark.triangle.fill"
        case .running:   return "bolt.fill"
        case .cancelled: return "slash.circle.fill"
        case .queued:    return "hourglass"
        }
    }

    private func colorsFor(_ s: SubTask.State) -> [Color] {
        switch s {
        case .done:
            return [Color(red: 0.20, green: 0.78, blue: 0.52), LumoTheme.cyan]
        case .failed:
            return [Color(red: 0.94, green: 0.35, blue: 0.42), Color(red: 0.98, green: 0.55, blue: 0.72)]
        case .running:
            return [LumoTheme.blue, LumoTheme.violet]
        case .cancelled:
            return [Color(white: 0.55), Color(white: 0.40)]
        case .queued:
            return [Color(red: 0.98, green: 0.62, blue: 0.30), LumoTheme.violet]
        }
    }
}

// MARK: - 记忆

@MainActor
struct MemoryPanel: View {
    @StateObject private var mem = MemoryStore.shared
    @State private var globalText = ""
    @State private var editing = false
    @State private var open: Set<String> = []
    @State private var query = ""
    @State private var draft = ""
    @State private var remembered = false

    private var dailies: [(name: String, text: String)] {
        let k = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !k.isEmpty else { return mem.dailies }
        return mem.dailies.filter {
            $0.name.lowercased().contains(k) || $0.text.lowercased().contains(k)
        }
    }

    private func entries(_ scope: String) -> [MemoryStore.Entry] {
        mem.entries.filter { $0.scope == scope }
    }

    private var draftIsEmpty: Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LumoSectionTitle(title: "记住一条")
                rememberCard

                LumoSectionTitle(title: "长期记忆")
                globalCard

                LumoSectionTitle(title: "每日日志 · \(mem.dailies.count)")

                if mem.dailies.isEmpty {
                    LumoEmptyState(
                        icon: "calendar",
                        title: "还没有每日日志",
                        message: "在对话里说「记住…」就会写入当天的日志，之后可以在这里回看。"
                    )
                } else {
                    LumoSearchField(placeholder: "搜索日志内容", text: $query)

                    if dailies.isEmpty {
                        LumoEmptyState(
                            icon: "sparkle.magnifyingglass",
                            title: "没有匹配的日志",
                            message: "没有找到包含「\(query)」的日志，换个更短的关键词试试。"
                        ) {
                            Button {
                                query = ""
                            } label: {
                                Text("清除搜索")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(LumoTheme.violet)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(LumoTheme.violet.opacity(0.12), in: Capsule())
                                    .overlay {
                                        Capsule().strokeBorder(LumoTheme.violet.opacity(0.22),
                                                               lineWidth: 0.6)
                                    }
                            }
                            .buttonStyle(LumoPressStyle(scale: 0.95))
                        }
                    } else {
                        dailyCard
                    }
                }

                if mem.hiddenCount > 0 {
                    hiddenFooter
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { mem.reload() }
    }

    // MARK: 显式记住一条

    private var rememberCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LumoIconTile(symbol: "square.and.pencil",
                             gradient: [LumoTheme.blue, LumoTheme.violet],
                             size: 30)

                VStack(alignment: .leading, spacing: 1) {
                    Text("写入今日日志")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(remembered ? "已记住 · 可在下方今日日志里逐条隐藏或重新显示"
                                    : "写一条想让我记住的事，随时可以隐藏")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                Button {
                    let ok = mem.remember(draft)
                    remembered = ok
                    if ok {
                        draft = ""
                        open.insert(MemoryStore.dayName(Date()))
                    }
                } label: {
                    Text("记住")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(draftIsEmpty ? Color.secondary : LumoTheme.violet)
                }
                .buttonStyle(.plain)
                .disabled(draftIsEmpty)
            }

            TextField("例如：周五下午不要安排会议", text: $draft, axis: .vertical)
                .font(.footnote)
                .lineLimit(1...4)
                .padding(10)
                .background(Color.primary.opacity(0.045),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.6)
                }
                .onChange(of: draft) { _, _ in remembered = false }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 22, tint: LumoTheme.blue)
    }

    // MARK: 长期记忆

    private var globalCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LumoIconTile(symbol: "brain.head.profile",
                             gradient: [LumoTheme.violet,
                                        Color(red: 0.83, green: 0.36, blue: 0.93)],
                             size: 30)

                VStack(alignment: .leading, spacing: 1) {
                    Text("GLOBAL.md")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(mem.global.isEmpty ? "暂无长期偏好" : "跨会话生效的偏好与约定")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if editing {
                    Button("取消") {
                        editing = false
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)

                    Button("保存") {
                        mem.writeGlobal(globalText)
                        editing = false
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(LumoTheme.violet)
                    .buttonStyle(.plain)
                } else {
                    Button {
                        globalText = mem.global
                        editing = true
                    } label: {
                        Label("编辑", systemImage: "pencil")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(LumoTheme.violet)
                    }
                    .buttonStyle(.plain)
                }
            }

            if editing {
                TextEditor(text: $globalText)
                    .font(.system(size: 12.5, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 170)
                    .padding(8)
                    .background(Color.primary.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.6)
                    }
            } else if entries("GLOBAL").isEmpty {
                Text(mem.global.isEmpty ? "(空) 在对话里说「记住…」就会写到这里" : mem.global)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(mem.global.isEmpty ? Color.secondary : Color.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.primary.opacity(0.04),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    ForEach(entries("GLOBAL")) { e in
                        if e.id != entries("GLOBAL").first?.id {
                            LumoRowDivider(leading: 15)
                        }
                        entryRow(e)
                    }
                }
                .background(Color.primary.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 22, tint: LumoTheme.violet)
    }

    // MARK: 每日日志

    private var dailyCard: some View {
        VStack(spacing: 0) {
            ForEach(dailies.indices, id: \.self) { i in
                let d = dailies[i]
                if i > 0 {
                    LumoRowDivider(leading: 15)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        toggle(d.name)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "calendar")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(LumoTheme.violet)
                                .frame(width: 18)
                            Text(d.name)
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text("\(d.text.count) 字")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(open.contains(d.name) ? 90 : 0))
                        }
                        .padding(.horizontal, 15)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if open.contains(d.name) {
                        let list = entries(d.name)
                        if list.isEmpty {
                            Text(d.text.isEmpty ? "(空)" : d.text)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 15)
                                .padding(.bottom, 12)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(list) { e in
                                    if e.id != list.first?.id {
                                        LumoRowDivider(leading: 15)
                                    }
                                    entryRow(e)
                                }
                            }
                            .padding(.bottom, 4)
                        }
                    }
                }
            }
        }
        .lumoCard(radius: 22)
    }

    // MARK: 单条记忆（隐藏 / 重新显示）

    private func entryRow(_ e: MemoryStore.Entry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if !e.heading.isEmpty || e.isHidden {
                    HStack(spacing: 6) {
                        if !e.heading.isEmpty {
                            Text(e.heading.replacingOccurrences(of: "## ", with: ""))
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        if e.isHidden {
                            Text("已隐藏")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.orange)
                        }
                    }
                }
                Text(e.text)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(e.isHidden ? Color.secondary : Color.primary)
                    .strikethrough(e.isHidden, color: .secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                mem.toggleHidden(e)
            } label: {
                Label(e.isHidden ? "重新显示" : "隐藏",
                      systemImage: e.isHidden ? "eye" : "eye.slash")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(e.isHidden ? LumoTheme.violet : Color.secondary)
                    .fixedSize()
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }

    private var hiddenFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.orange)
                Text("已隐藏 \(mem.hiddenCount) 条")
                    .font(.footnote.weight(.medium))
                Spacer(minLength: 0)
                Button("全部重新显示") {
                    mem.unhideAll()
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(LumoTheme.violet)
                .buttonStyle(.plain)
            }
            Text("隐藏只是标记：原 .md 记录仍然保留，但不会再出现在 memory_get 的任何检索结果里。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 18)
    }

    private func toggle(_ name: String) {
        if open.contains(name) {
            open.remove(name)
        } else {
            open.insert(name)
        }
    }
}


// MARK: - 技能

@MainActor
struct SkillPanel: View {
    @StateObject private var store = SkillStore.shared
    @State private var query = ""

    private var shown: [Skill] {
        let k = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !k.isEmpty else { return store.skills }
        return store.skills.filter {
            $0.name.lowercased().contains(k) || $0.desc.lowercased().contains(k)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if store.skills.isEmpty {
                    LumoEmptyState(
                        icon: "doc.badge.gearshape",
                        title: "还没有技能",
                        message: "把 SKILL.md 放进 skills/<名字>/ 目录，这里就会出现可复用的技能说明。"
                    )
                } else {
                    LumoSearchField(placeholder: "搜索技能", text: $query)

                    if shown.isEmpty {
                        LumoEmptyState(
                            icon: "sparkle.magnifyingglass",
                            title: "没有匹配的技能",
                            message: "没有找到包含「\(query)」的技能，换个更短的关键词试试。"
                        ) {
                            Button {
                                query = ""
                            } label: {
                                Text("清除搜索")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(LumoTheme.violet)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(LumoTheme.violet.opacity(0.12), in: Capsule())
                                    .overlay {
                                        Capsule().strokeBorder(LumoTheme.violet.opacity(0.22),
                                                               lineWidth: 0.6)
                                    }
                            }
                            .buttonStyle(LumoPressStyle(scale: 0.95))
                        }
                    } else {
                        LumoSectionTitle(title: "技能 · \(shown.count)")
                        VStack(spacing: 0) {
                            ForEach(shown) { s in
                                if s.id != shown.first?.id {
                                    LumoRowDivider(leading: 57)
                                }
                                NavigationLink {
                                    SkillDocView(skill: s)
                                } label: {
                                    row(s)
                                }
                                .buttonStyle(LumoPressStyle(scale: 0.99))
                            }
                        }
                        .lumoCard(radius: 22, elevated: true)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { store.reload() }
    }

    private func row(_ s: Skill) -> some View {
        HStack(spacing: 11) {
            LumoIconTile(symbol: "doc.badge.gearshape",
                         gradient: [LumoTheme.cyan, LumoTheme.blue], size: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(s.name)
                    .font(.system(.subheadline, design: .monospaced).weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(s.desc.isEmpty ? "SKILL.md" : s.desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

// MARK: - 技能正文

struct SkillDocView: View {
    let skill: Skill

    var body: some View {
        ZStack {
            LumoAuraBackground(intensity: 0.7).ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !skill.desc.isEmpty {
                        Text(skill.desc)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Text(skill.body.isEmpty ? "(空)" : skill.body)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lumoCard(radius: 22, tint: LumoTheme.cyan)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
        }
        .navigationTitle(skill.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
