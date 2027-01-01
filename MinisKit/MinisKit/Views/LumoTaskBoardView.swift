import SwiftUI
import PhotosUI
import QuickLook

@MainActor
struct LumoTaskBoardView: View {
    @ObservedObject private var board = LumoTaskBoard.shared
    @State private var notice = ""

    var body: some View {
        List {
            if board.ready {
                actions
                queue
            } else if board.busy || !board.loadFailed {
                ProgressView("正在读取本机任务…")
            } else {
                Text("无法读取本机队列，未覆盖原文件。请解锁后重试。")
                Button("重新读取") { Task { await board.load() } }
            }
        }
        .navigationTitle("本机任务")
        .navigationBarTitleDisplayMode(.inline)
        .task { await board.load() }
        .boardNotice($notice)
    }

    private var actions: some View {
        Section {
            NavigationLink { BoardEditor(original: nil) } label: { Label("新增任务", systemImage: "plus") }
            NavigationLink { BoardImportView() } label: { Label("从 Notes.md 导入", systemImage: "tray.and.arrow.down") }
            NavigationLink { BoardReportView() } label: { Label("任务结果报告", systemImage: "doc.richtext") }
                .disabled(board.tasks.isEmpty)
        } footer: {
            Text("任务只保存在本机，不同步、不自动执行，不会修改 work/Notes.md。最多 \(LumoTaskBoard.limit) 条。")
        }
    }

    private var queue: some View {
        let total = board.tasks.count
        let completed = board.tasks.filter(\.done).count
        return Section("队列 · 已完成 \(completed)/\(total)") {
            if total == 0 { Text("还没有任务，请新增或导入。").foregroundStyle(.secondary) }
            ForEach(board.tasks) { item in
                HStack(spacing: 12) {
                    Button { toggle(item) } label: {
                        Image(systemName: item.done ? "checkmark.circle.fill" : "circle").font(.title2)
                    }
                    .accessibilityLabel(item.done ? "取消完成" : "标记完成")
                    .buttonStyle(.borderless).disabled(board.busy)
                    NavigationLink { BoardEditor(original: item) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).foregroundStyle(.primary).lineLimit(3)
                            Text(item.status).font(.caption).foregroundStyle(.secondary)
                            ProgressView(value: Double(item.progress), total: 100)
                        }
                    }
                }
            }
        }
    }

    private func toggle(_ item: LumoBoardTask) {
        guard item.missing == 0 else { notice = "请点任务标题，先补齐问题卡中的必填项。"; return }
        var updated = item
        updated.progress = item.done ? 0 : 100
        Task { notice = await board.save([updated], replacing: item) ?? "" }
    }
}

private extension View {
    func boardNotice(_ text: Binding<String>) -> some View {
        alert("提示", isPresented: Binding(get: { !text.wrappedValue.isEmpty }, set: { if !$0 { text.wrappedValue = "" } })) {
            Button("好", role: .cancel) {}
        } message: { Text(text.wrappedValue) }
    }
}

@MainActor
private struct BoardEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var board = LumoTaskBoard.shared
    @State private var saved: LumoBoardTask?
    @State private var task: LumoBoardTask
    @State private var deleting = false
    @State private var notice = ""

    init(original: LumoBoardTask?) {
        _saved = State(initialValue: original)
        _task = State(initialValue: original ?? LumoBoardTask())
    }

    var body: some View {
        Form {
            details
            questions
            draft
            if saved != nil {
                Button("删除本机任务", role: .destructive) { deleting = true }
                    .confirmationDialog("任务和问题卡将从本机队列移除，无法恢复。", isPresented: $deleting, titleVisibility: .visible) {
                        Button("确认删除", role: .destructive) { commit(delete: true) }
                    }
            }
        }
        .navigationTitle(saved == nil ? "新增任务" : "编辑任务")
        .toolbar { Button("保存") { commit() }.disabled(board.busy || saved == task) }
        .disabled(board.busy)
        .scrollDismissesKeyboard(.interactively)
        .boardNotice($notice)
    }

    private var details: some View {
        Section {
            TextField("任务标题（必填）", text: $task.title, axis: .vertical).lineLimit(1...4)
            Stepper("进度 \(task.progress)%", value: $task.progress, in: 0...100, step: 5)
            Toggle("已完成", isOn: Binding(get: { task.done }, set: { task.progress = $0 ? 100 : 0 }))
            TextField("结果或阶段记录（可选）", text: $task.result, axis: .vertical).lineLimit(2...6)
        } footer: {
            Text("返回前请点保存。不要填写密码、令牌或其他敏感信息；本机检查不能识别所有凭据。")
        }
    }

    private var questions: some View {
        Section {
            ForEach($task.questions) { $question in
                BoardQuestionRow(question: $question)
            }
            .onDelete { task.questions.remove(atOffsets: $0) }
            Button("添加缺少的字段", systemImage: "plus.circle") {
                task.questions.append(LumoBoardTask.Question())
            }.disabled(task.questions.count >= 8)
        } header: {
            Text("问题卡 · \(task.missing) 项必填待补充")
        } footer: {
            Text("最多 8 项，左滑可移除。没填完也可保存进度，下次打开继续；完成或填入草稿前须补齐。")
        }
    }

    private var draft: some View {
        Section {
            if saved != task {
                Text("请先保存任务，再核对草稿。")
            } else if task.missing > 0 {
                Text("还有 \(task.missing) 项必填，暂不能填入草稿。")
            } else {
                DisclosureGroup("核对草稿内容") { Text(task.prompt).font(.callout) }
                Button("填入聊天草稿") { fill() }
                if let saved, saved != board.tasks.first(where: { $0.id == saved.id }) {
                    Text("此任务已变化，请返回后重新打开。")
                }
            }
        } footer: {
            Text("包含回答和已记录的结果。仅填入空白输入框，不自动发送；请在聊天中再次检查。")
        }
    }

    private func fill() {
        guard saved == task, task.missing == 0, board.tasks.contains(task) else {
            notice = "请先补齐并保存；若任务已变化，请重新打开。"; return
        }
        let engine = ChatEngine.shared
        guard engine.draft.isEmpty else { notice = "输入框已有内容，未覆盖。请先自行清空。"; return }
        engine.draft = task.prompt
        notice = "已填入聊天草稿，尚未发送。"
    }

    private func commit(delete: Bool = false) {
        let copy = task
        Task {
            if let message = await board.save(delete ? [] : [copy], replacing: saved) {
                notice = message
            } else if delete {
                dismiss()
            } else {
                saved = copy
                notice = copy.missing > 0 ? "已暂存，可随时回来补齐问题卡。" : "已保存到本机队列。"
            }
        }
    }
}

@MainActor
private struct BoardQuestionRow: View {
    @Binding var question: LumoBoardTask.Question
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("还缺什么？例如交付日期", text: $question.label)
            Toggle("必填", isOn: $question.required).font(.subheadline)
            TextField(question.required ? "填写回答（必填）" : "填写回答（可选）", text: $question.answer, axis: .vertical)
                .lineLimit(1...4)
        }.padding(.vertical, 4)
    }
}

@MainActor
private struct BoardImportView: View {
    @ObservedObject private var board = LumoTaskBoard.shared
    @Environment(\.dismiss) private var dismiss
    @State private var preview: LumoBoardImport?
    @State private var selected: Set<UUID> = []
    @State private var error = ""
    @State private var notice = ""

    var body: some View {
        List {
            if let preview {
                Section {
                    if preview.tasks.isEmpty {
                        Text("没有可导入的新任务。")
                    } else {
                        Button("确认导入 \(selected.count) 项") { confirm(preview) }
                            .disabled(selected.isEmpty || board.busy)
                        Button(selected.isEmpty ? "选中可容纳的任务" : "取消全选") {
                            if selected.isEmpty { select(preview) } else { selected.removeAll() }
                        }
                    }
                } footer: {
                    Text("只预览 work/Notes.md 前 300 个「- [ ] 」未完成项，不改原文。跳过重复、超长或疑似含凭据的任务 \(preview.skipped) 项；队列剩余 \(LumoTaskBoard.limit - board.tasks.count) 个位置。")
                }
                ForEach(preview.tasks) { item in
                    Toggle(item.title, isOn: Binding(get: { selected.contains(item.id) }, set: { checked in
                        if checked { selected.insert(item.id) } else { selected.remove(item.id) }
                    }))
                }
            } else if error.isEmpty {
                ProgressView("正在检查本机计划…")
            } else { Text(error).foregroundStyle(.secondary) }
        }
        .navigationTitle("导入预览")
        .boardNotice($notice)
        .task { await load() }
    }

    private func select(_ batch: LumoBoardImport) {
        selected = Set(batch.tasks.prefix(LumoTaskBoard.limit - board.tasks.count).map(\.id))
    }

    private func load() async {
        let current = board.tasks
        do {
            let batch = try await Task.detached(priority: .userInitiated) {
                try LumoBoardImport.preview(existing: current)
            }.value
            guard !Task.isCancelled else { return }
            preview = batch
            select(batch)
        } catch let failure as LumoBoardFailure { error = failure.message }
        catch { self.error = "无法读取 work/Notes.md，请检查文件后重新打开。" }
    }

    private func confirm(_ batch: LumoBoardImport) {
        let items = batch.tasks.filter { selected.contains($0.id) }
        guard !items.isEmpty else { return }
        Task {
            if let message = await board.save(items) { notice = message } else { dismiss() }
        }
    }
}

@MainActor
private struct BoardReportView: View {
    @ObservedObject private var board = LumoTaskBoard.shared
    @Environment(\.scenePhase) private var phase
    @State private var results = false
    @State private var picked: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var notice = ""
    @State private var busy = false
    @State private var operation: Task<Void, Never>?
    @StateObject private var report = BoardReportFile()

    var body: some View {
        Form {
            Section {
                Toggle("附上任务结果", isOn: $results)
                photo
            } footer: {
                Text("报告包含全部 \(board.tasks.count) 条任务的标题和状态，不含问题卡。截图最多 32 MiB，不写入队列，图中内容不会自动打码，请先遮盖隐私信息。")
            }
            Section {
                if busy {
                    ProgressView("正在本机处理…")
                } else {
                    Button("生成并预览 PDF", systemImage: "doc.text.magnifyingglass") { generate() }
                        .disabled(board.tasks.isEmpty || board.busy)
                }
            } footer: {
                Text("仅在本机临时生成。请核对后自行决定是否通过预览中的系统菜单分享；关闭预览后清理临时 PDF，已分享的副本不受影响。")
            }
        }
        .navigationTitle("任务结果报告")
        .disabled(busy)
        .boardNotice($notice)
        .onChange(of: picked) { _, item in if let item { load(item) } }
        .quickLookPreview($report.preview)
        .onDisappear { reset() }
        .onChange(of: phase) { _, value in
            if value == .background { reset(); report.preview = nil }
        }
    }

    @ViewBuilder private var photo: some View {
        PhotosPicker(selection: $picked, matching: .images) {
            Label(image == nil ? "选择一张截图（可选）" : "更换截图", systemImage: "photo")
        }
        if let image {
            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240)
            Button("移除截图", role: .destructive) { self.image = nil }
        }
    }

    private func reset() {
        operation?.cancel()
        operation = nil
        picked = nil
        image = nil
        busy = false
    }

    private func load(_ item: PhotosPickerItem) {
        image = nil
        busy = true
        operation = Task {
            defer { if !Task.isCancelled { busy = false; picked = nil } }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw LumoVisualCheck.Failure.emptyImage
                }
                try Task.checkCancellation()
                // 复用原截图模块的 ImageIO 长边 1600 像素上限、方向校正和体积校验。
                let thumbnail = try await Task.detached(priority: .userInitiated) {
                    try LumoVisualCheck.downsample(data)
                }.value
                try Task.checkCancellation()
                image = thumbnail
            } catch {
                if !Task.isCancelled { notice = "图片不可用或超过 32 MiB，请重新选择。" }
            }
        }
    }

    private func generate() {
        guard !busy else { return }
        busy = true
        operation = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                let url = try await LumoBoardPDF.shared.make(board.tasks, results: results, image: image)
                guard !Task.isCancelled else { await LumoBoardPDF.shared.remove(url); return }
                report.preview = url
            } catch {
                if !Task.isCancelled { notice = (error as? LumoBoardFailure)?.message ?? "生成失败，请检查设备解锁状态和可用空间。" }
            }
        }
    }
}

/// 系统预览可能临时遮住整个报告页；等绑定清空或所有者释放后再移除文件。
private final class BoardReportFile: ObservableObject {
    @Published var preview: URL? = nil {
        didSet {
            if let oldValue, oldValue != preview { Task { await LumoBoardPDF.shared.remove(oldValue) } }
        }
    }
    deinit {
        if let url = preview { Task { await LumoBoardPDF.shared.remove(url) } }
    }
}
