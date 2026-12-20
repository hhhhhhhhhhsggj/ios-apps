import SwiftUI
import UIKit

// MARK: - 工作区
//
// work/ 目录的原生工作区：顶部摘要、快速搜索与排序、一键新建、空状态；
// 每行给出「编辑（点行）/ 预览或运行（行尾按钮）/ 更多（菜单）」三个入口。
// 文件仍存在原来的 Documents/work 目录，旧数据与运行、预览、分享、删除能力全部保留。

struct EditorView: View {
    var deskRefresh: Int = 0
    var deskPreview: ((String) -> Void)? = nil
    var deskEdit: ((String) -> Void)? = nil
    var deskMention: ((String) -> Void)? = nil
    @State private var scanJob: Task<Void,Never>?
    @State private var items: [WorkspaceItem] = []
    @State private var query = ""
    @State private var openRel: String?
    @State private var showNew = false
    @State private var newName = ""
    @State private var pendingDelete: WorkspaceItem?
    @State private var showPreview = false
    @State private var previewSrc: WebView.Source = .html("")
    @State private var previewTitle = ""
    @State private var runURL: URL?
    @State private var runRel = ""
    @State private var showBrowser = false
    @State private var showAPI = false
    @State private var showScripts = false
    @State private var operations = false
    @State private var showHistory = false
    @State private var snapshotError: String?
    @AppStorage("pref.workSortKey") private var sortRaw = WorkspaceSort.name.rawValue
    @AppStorage("pref.workSortAsc") private var sortAsc = true
    @Environment(\.colorScheme) private var scheme

    private var sortKey: WorkspaceSort { WorkspaceSort(rawValue: sortRaw) ?? .name }

    private var files: [WorkspaceItem] { items.filter { !$0.isDir } }
    private var folders: [WorkspaceItem] { items.filter { $0.isDir } }
    private var totalSize: Int { files.reduce(0) { $0 + $1.size } }

    private var shown: [WorkspaceItem] {
        let k = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = k.isEmpty ? files : files.filter { $0.rel.lowercased().contains(k) }
        return WorkspaceFiles.sort(base, by: sortKey, ascending: sortAsc)
    }

    var body: some View {
        ZStack {
            LumoAuraBackground().ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summary

                    if files.isEmpty && query.isEmpty {
                        emptyWorkspace
                    } else {
                        searchRow
                        if shown.isEmpty {
                            filteredEmpty
                        } else {
                            listHeader
                            listCard
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 34)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { reload() }
        }
        .navigationTitle("工作区")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        newName = ""
                        showNew = true
                    } label: { Label("新建文件", systemImage: "doc.badge.plus") }
                    Button {
                        reload()
                    } label: { Label("重新扫描", systemImage: "arrow.clockwise") }
                    Button("任务撤销与文件交换", systemImage:"arrow.uturn.backward") { operations = true }
                    Button {
                        showHistory = true
                    } label: { Label("历史快照（可还原）", systemImage: "clock.arrow.circlepath") }
                    Button {
                        showScripts = true
                    } label: { Label("脚本（scripts/）", systemImage: "scroll.fill") }
                    Divider()
                    Button {
                        showBrowser = true
                    } label: { Label("浏览器", systemImage: "globe") }
                    Button {
                        showAPI = true
                    } label: { Label("API 调试", systemImage: "network") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15, weight: .medium))
                }
                .accessibilityLabel("工作区菜单")
            }
        }
        .onAppear(perform: reload)
        .onChange(of: deskRefresh) { _, _ in reload() }
        .navigationDestination(item: $openRel) { rel in
            WorkspaceEditorView(rel: rel)
        }
        .navigationDestination(isPresented: $showScripts) {
            ScriptsView()
        }
        .alert("新建文件", isPresented: $showNew) {
            TextField("index.html 或 pages/about.md", text: $newName)
            Button("创建") { createFile() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("支持带子目录的路径，会自动建好目录与基础模板。")
        }
        .confirmationDialog(
            "删除文件？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { item in
            Button("删除 \(item.name)", role: .destructive) { delete(item) }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("将从 work/ 移除 \(item.rel)。删除前会自动留一份快照，之后可在「历史快照」里一键还原。")
        }
        .sheet(isPresented: $operations, onDismiss: { reload() }) { WorkOperations() }
        .sheet(isPresented: $showHistory, onDismiss: { reload() }) {
            WorkspaceHistoryView()
        }
        .alert("操作未完成", isPresented: Binding(
            get: { snapshotError != nil },
            set: { if !$0 { snapshotError = nil } })) {
            Button("好", role: .cancel) { snapshotError = nil }
        } message: {
            Text(snapshotError ?? "")
        }
        .sheet(isPresented: $showPreview) {
            PreviewSheet(source: previewSrc, title: previewTitle)
        }
        .sheet(item: Binding(
            get: { runURL.map { RunTarget(url: $0, rel: runRel) } },
            set: { if $0 == nil { runURL = nil } })) { t in
                RunSheet(file: t.url, relPath: t.rel)
            }
        .fullScreenCover(isPresented: $showAPI) {
            APIDebugView()
        }
        .fullScreenCover(isPresented: $showBrowser) {
            NavigationStack {
                BrowserView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showBrowser = false }
                        }
                    }
            }
        }
    }

    // MARK: 顶部摘要

    private var summary: some View {
        LumoSummaryCard(
            symbol: "folder.fill",
            colors: [LumoTheme.blue, LumoTheme.violet],
            title: "work/",
            subtitle: files.isEmpty
                ? "工作区还没有文件，点上方的加号新建一个"
                : "\(files.count) 个文件 · \(folders.count) 个文件夹 · 共 \(WorkspaceFiles.sizeText(totalSize))",
            pill: files.isEmpty ? nil : "\(files.count)",
            pillIcon: "doc.on.doc.fill",
            trailing: AnyView(
                Button {
                    reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LumoTheme.violet)
                        .frame(width: 34, height: 34)
                        .background(LumoTheme.violet.opacity(scheme == .dark ? 0.22 : 0.11),
                                    in: Circle())
                }
                .buttonStyle(LumoPressStyle(scale: 0.92))
                .accessibilityLabel("重新扫描工作区")
            )
        )
        .lumoAppear()
    }

    // MARK: 搜索 + 新建

    private var searchRow: some View {
        HStack(spacing: 9) {
            LumoSearchField(placeholder: "搜索文件名或路径", text: $query)

            // 明确的脚本入口：work/ 是工作区，scripts/ 是脚本文件夹（.py/.js/.sh/.html/.css）
            Button {
                showScripts = true
            } label: {
                Image(systemName: "scroll.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LumoTheme.violet)
                    .frame(width: 38, height: 38)
                    .background(LumoTheme.violet.opacity(scheme == .dark ? 0.22 : 0.11),
                                in: Circle())
            }
            .buttonStyle(LumoPressStyle(scale: 0.93))
            .accessibilityLabel("脚本")
            .accessibilityHint("打开 scripts/ 脚本文件夹，可运行 .py / .js / .sh，预览 .html / .css")

            Button {
                newName = ""
                showNew = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background {
                        Circle().fill(LumoTheme.solidGradient)
                            .shadow(color: LumoTheme.violet.opacity(0.32),
                                    radius: 6, x: 0, y: 3)
                    }
            }
            .buttonStyle(LumoPressStyle(scale: 0.93))
            .accessibilityLabel("新建文件")
        }
    }

    private var listHeader: some View {
        HStack(spacing: 6) {
            LumoSectionTitle(title: "文件 · \(shown.count)")
            WorkspaceSortMenu()
        }
    }

    // MARK: 列表

    private var listCard: some View {
        VStack(spacing: 0) {
            ForEach(shown) { item in
                if item.id != shown.first?.id {
                    LumoRowDivider(leading: 57)
                }
                fileRow(item)
            }
        }
        .lumoCard(radius: 22, elevated: true)
        .lumoAppear(delay: 0.04)
    }

    private func fileRow(_ item: WorkspaceItem) -> some View {
        HStack(spacing: 6) {
            Button {
                if let show = deskPreview { show(item.rel) } else { openRel = item.rel }
            } label: {
                HStack(spacing: 11) {
                    LumoIconTile(symbol: WorkspaceFiles.symbol(for: item.ext),
                                 gradient: WorkspaceFiles.colors(for: item.ext), size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.system(.subheadline, design: .monospaced).weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(meta(item))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 13)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel((deskPreview == nil ? "编辑 " : "预览 ") + item.rel)

            quickAction(item)

            Menu {
                if let mention = deskMention {
                    Button("引用到对话",systemImage:"text.bubble") { mention(item.rel) }
                }
                Button {
                    if let edit = deskEdit { edit(item.rel) } else { openRel = item.rel }
                } label: { Label("编辑", systemImage: "pencil") }
                if WorkspaceFiles.isPreviewable(item.ext) {
                    Button {
                        preview(item)
                    } label: { Label("预览", systemImage: "safari") }
                }
                if WorkspaceFiles.isRunnable(item.ext) {
                    Button {
                        run(item)
                    } label: { Label("运行", systemImage: "play.fill") }
                }
                Button {
                    ShareBus.shared.share(item.url)
                } label: { Label("分享", systemImage: "square.and.arrow.up") }
                Divider()
                Button(role: .destructive) {
                    pendingDelete = item
                } label: { Label("删除", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(item.name) 的更多操作")
            .padding(.trailing, 4)
        }
    }

    @ViewBuilder
    private func quickAction(_ item: WorkspaceItem) -> some View {
        if WorkspaceFiles.isRunnable(item.ext) {
            Button {
                run(item)
            } label: {
                LumoRowAction(symbol: "play.fill", filled: true)
                    .padding(.vertical, 9)
                    .padding(.horizontal, 2)
            }
            .buttonStyle(LumoPressStyle(scale: 0.90))
            .accessibilityLabel("运行 \(item.name)")
        } else if WorkspaceFiles.isPreviewable(item.ext) {
            Button {
                preview(item)
            } label: {
                LumoRowAction(symbol: "eye.fill")
                    .padding(.vertical, 9)
                    .padding(.horizontal, 2)
            }
            .buttonStyle(LumoPressStyle(scale: 0.90))
            .accessibilityLabel("预览 \(item.name)")
        }
    }

    private func meta(_ item: WorkspaceItem) -> String {
        "\(item.displayDirectory) · \(WorkspaceFiles.sizeText(item.size)) · \(WorkspaceFiles.timeText(item.modified))"
    }

    // MARK: 空状态

    private var emptyWorkspace: some View {
        LumoEmptyState(
            icon: "folder.badge.plus",
            title: "工作区是空的",
            message: "点右上角加号新建文件，或者让 AI 生成文件后再回来编辑、预览、运行。"
        ) {
            VStack(spacing: 10) {
                LumoGradientButton(title: "新建文件", icon: "plus") {
                    newName = ""
                    showNew = true
                }
                HStack(spacing: 8) {
                    ForEach(["index.html", "note.md", "main.py"], id: \.self) { t in
                        Button {
                            newName = t
                            createFile()
                        } label: {
                            Text(t)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(LumoTheme.violet)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(LumoTheme.violet.opacity(0.12), in: Capsule())
                                .overlay {
                                    Capsule().strokeBorder(LumoTheme.violet.opacity(0.22),
                                                           lineWidth: 0.6)
                                }
                        }
                        .buttonStyle(LumoPressStyle(scale: 0.95))
                        .accessibilityLabel("新建 \(t)")
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
        }
        .lumoAppear(delay: 0.04)
    }

    private var filteredEmpty: some View {
        LumoEmptyState(
            icon: "sparkle.magnifyingglass",
            title: "没有匹配的文件",
            message: "没有找到包含「\(query)」的文件，换个更短的关键词试试。"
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
                        Capsule().strokeBorder(LumoTheme.violet.opacity(0.22), lineWidth: 0.6)
                    }
            }
            .buttonStyle(LumoPressStyle(scale: 0.95))
        }
    }

    // MARK: 文件操作

    private func reload() {
        scanJob?.cancel()
        scanJob = Task { @MainActor in
            let next = await Task.detached(priority:.userInitiated) { WorkspaceFiles.scan(includeDirs: true) }.value
            if !Task.isCancelled { items = next }
        }
    }

    private func createFile() {
        var rel = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        while rel.hasPrefix("/") { rel.removeFirst() }
        guard !rel.isEmpty else { return }
        let parts = rel.split(separator: "/")
        guard !parts.contains(".."), !parts.isEmpty else { return }

        let u = WorkspaceFiles.url(for: rel)
        let fm = FileManager.default
        try? fm.createDirectory(at: u.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        if !fm.fileExists(atPath: u.path) {
            let ext = u.pathExtension.lowercased()
            let seed = WorkspaceFiles.template(for: ext, name: u.lastPathComponent)
            try? seed.write(to: u, atomically: true, encoding: .utf8)
            SideloadStore.shared.log(.info, "新建 \(rel)")
        }
        newName = ""
        reload()
        if let edit = deskEdit { edit(rel) } else { openRel = rel }
    }

    private func delete(_ item: WorkspaceItem) {
        // 删除前先留快照；快照失败就不删，保证可恢复
        let snaps: [WorkspaceSnapshot]
        do {
            snaps = try WorkspaceSnapshots.shared.capture("work/" + item.rel, reason: "workspace_delete")
        } catch {
            snapshotError = "删除前快照失败，已取消删除：\(error.localizedDescription)"
            return
        }
        do {
            try FileManager.default.removeItem(at: item.url)
        } catch {
            WorkspaceSnapshots.shared.discardIfUnchanged(snaps)
            snapshotError = "删除失败：\(error.localizedDescription)"
            reload()
            return
        }
        guard !FileManager.default.fileExists(atPath: item.url.path) else {
            WorkspaceSnapshots.shared.discardIfUnchanged(snaps)
            snapshotError = "删除后文件仍存在，操作未完成"
            reload()
            return
        }
        reload()
        SideloadStore.shared.log(.info, "已删除 \(item.rel)（可在历史快照里还原）")
    }

    private func preview(_ item: WorkspaceItem) {
        let text = WorkspaceFiles.isBinary(item.ext)
            ? ""
            : ((try? String(contentsOf: item.url, encoding: .utf8)) ?? "")
        switch item.ext {
        case "html", "htm":
            // 打开真实文件，页面里相对路径的 css / js / 图片才能正常加载
            previewSrc = .file(item.url)
        case "css":
            // CSS 不是脚本也不只是文本：套到示例页上真实渲染，样式效果一眼可见
            previewSrc = .html(ScriptPreviewHTML.cssDemo(css: text, name: item.name))
        default:
            previewSrc = WorkspaceFiles.source(for: item.rel, text: text, url: item.url)
        }
        previewTitle = item.name
        showPreview = true
    }

    private func run(_ item: WorkspaceItem) {
        runRel = item.rel
        runURL = item.url
    }
}

// MARK: - 预览

struct PreviewSheet: View {
    let source: WebView.Source
    let title: String
    @State private var loading = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                WebView(source: source, loading: $loading)

                if loading {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("加载中…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .background(.ultraThinMaterial,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
