import SwiftUI

// MARK: - 工作区文件选择器
//
// 从 work/ 里挑一个文件加进对话。扫描、排序、图标与工作区页面共用
// WorkspaceFiles，所以两处列表长得一样、排序设置也同步。

@MainActor
struct WorkFilePicker: View {
    var onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("pref.workSortKey") private var sortRaw = WorkspaceSort.name.rawValue
    @AppStorage("pref.workSortAsc") private var sortAsc = true

    @State private var items: [WorkspaceItem] = []
    @State private var query = ""

    private var sortKey: WorkspaceSort { WorkspaceSort(rawValue: sortRaw) ?? .name }
    private var files: [WorkspaceItem] { items.filter { !$0.isDir } }
    private var totalSize: Int { files.reduce(0) { $0 + $1.size } }

    private var shown: [WorkspaceItem] {
        let k = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = k.isEmpty ? files : files.filter { $0.rel.lowercased().contains(k) }
        return WorkspaceFiles.sort(base, by: sortKey, ascending: sortAsc)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LumoAuraBackground(intensity: 0.75).ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        summary

                        if files.isEmpty {
                            emptyWorkspace
                        } else {
                            LumoSearchField(placeholder: "搜索文件名或路径", text: $query)

                            if shown.isEmpty {
                                filteredEmpty
                            } else {
                                HStack(spacing: 6) {
                                    LumoSectionTitle(title: "文件 · \(shown.count)")
                                    WorkspaceSortMenu()
                                }
                                listCard
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("选择工作区文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear(perform: scan)
        }
    }

    // MARK: 顶部摘要

    private var summary: some View {
        LumoSummaryCard(
            symbol: "folder.fill",
            colors: [LumoTheme.blue, LumoTheme.violet],
            title: "work/",
            subtitle: files.isEmpty
                ? "还没有文件"
                : "\(files.count) 个文件 · 共 \(WorkspaceFiles.sizeText(totalSize))",
            pill: files.isEmpty ? nil : "\(files.count)",
            pillIcon: "doc.on.doc.fill"
        )
    }

    // MARK: 列表

    private var listCard: some View {
        VStack(spacing: 0) {
            ForEach(shown) { item in
                if item.id != shown.first?.id {
                    LumoRowDivider(leading: 57)
                }
                row(item)
            }
        }
        .lumoCard(radius: 22)
    }

    private func row(_ item: WorkspaceItem) -> some View {
        Button {
            onPick(item.url)
            dismiss()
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
                    Text("\(item.displayDirectory) · \(WorkspaceFiles.timeText(item.modified))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 0)

                Text(WorkspaceFiles.sizeText(item.size))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(LumoTheme.violet)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(LumoPressStyle(scale: 0.99))
        .accessibilityLabel("选择 \(item.rel)")
        .accessibilityHint("加入当前对话")
    }

    // MARK: 空状态

    private var emptyWorkspace: some View {
        LumoEmptyState(
            icon: "folder",
            title: "工作区是空的",
            message: "让 AI 生成文件后，这里就会出现可选的文件。"
        )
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

    // MARK: 扫描

    private func scan() {
        items = WorkspaceFiles.scan(includeDirs: true)
    }
}
