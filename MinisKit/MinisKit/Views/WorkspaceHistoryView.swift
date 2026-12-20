import SwiftUI
import Foundation

// MARK: - 工作区历史快照
//
// 从工作区菜单进入：列出 AI 写入 / 替换 / 删除和编辑器保存前留下的改前快照，
// 每条都能一键还原；目录快照整组还原，被删掉的文件和文件夹都能找回来。

struct WorkspaceHistoryView: View {
    /// 传 nil 看整个工作区；传相对 work/ 的路径则只看该文件（或目录内）的历史。
    var rel: String? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var snapshots: [WorkspaceSnapshot] = []
    @State private var rows: [HistoryRow] = []
    @State private var message: String?
    @State private var isError = false
    @State private var confirmClear = false

    struct HistoryRow: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let reason: String
        let date: Date
        let bytes: Int
        let entries: [WorkspaceSnapshot]
        let isGroup: Bool
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        NavigationStack {
            ZStack {
                LumoAuraBackground(intensity: 0.65).ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        header

                        if let message = message {
                            banner(message)
                        }

                        if rows.isEmpty {
                            LumoEmptyState(
                                icon: "clock.arrow.circlepath",
                                title: "还没有历史快照",
                                message: "AI 写入、替换、删除文件或编辑器保存之前，都会自动在 work/ 之外留一份轻量改前快照，改坏了可以在这里一键还原。"
                            )
                            .lumoAppear()
                        } else {
                            ForEach(rows) { row in
                                rowCard(row)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                }
                .refreshable { reload() }
            }
            .navigationTitle(rel == nil ? "工作区历史" : "历史版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if rel == nil && !rows.isEmpty {
                        Button("清空") { confirmClear = true }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog("清空全部历史快照？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { clearAll() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("清空后无法再还原任何历史版本，当前 work/ 里的文件不受影响。")
            }
            .onAppear { reload() }
        }
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 10) {
            LumoIconTile(symbol: "clock.arrow.circlepath",
                         gradient: [LumoTheme.blue, LumoTheme.violet], size: 30)
            Text(headerText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .lumoCard(radius: 18, elevated: false)
    }

    private var headerText: String {
        let scope = rel.map { "work/" + $0 } ?? "work/ 工作区"
        if snapshots.isEmpty {
            return "\(scope) 还没有历史快照。改动前会自动留档，改坏了可一键还原。"
        }
        let total = snapshots.reduce(0) { $0 + ($1.kind == .file ? $1.byteCount : 0) }
        return "\(scope)：\(rows.count) 条历史，快照占用 \(byteText(total))。上限 100 条 / 每文件 12 个版本 / 16MB，超出自动淘汰最旧记录。"
    }

    private func banner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isError ? Color.orange : Color.green)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background((isError ? Color.orange : Color.green).opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: 单条历史

    private func rowCard(_ row: HistoryRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LumoIconTile(symbol: row.isGroup ? "folder.fill" : (row.subtitle.hasPrefix("原本不存在") ? "questionmark.folder.fill" : "doc.text.fill"),
                             gradient: [LumoTheme.blue, LumoTheme.violet], size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title)
                        .font(.system(.subheadline, design: .monospaced).weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(row.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                LumoPill(text: row.reason, icon: "clock.arrow.circlepath", tint: LumoTheme.violet)
            }

            HStack(spacing: 8) {
                Text(Self.formatter.string(from: row.date))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)

                Button {
                    discard(row)
                } label: {
                    Text("删除记录")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(LumoPressStyle(scale: 0.95))

                Button {
                    restore(row)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11, weight: .semibold))
                        Text(row.isGroup ? "还原整组" : "一键还原")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(LumoTheme.solidGradient))
                }
                .buttonStyle(LumoPressStyle(scale: 0.95))
                .accessibilityLabel(row.isGroup ? "还原整组" : "一键还原 \(row.title)")
            }
        }
        .padding(14)
        .lumoCard(radius: 20, elevated: true)
    }

    // MARK: 数据

    private func reload() {
        let scope = rel.map { "work/" + $0 }
        let list = WorkspaceSnapshots.shared.snapshots(for: scope)
        snapshots = list
        rows = buildRows(list)
    }

    private func buildRows(_ list: [WorkspaceSnapshot]) -> [HistoryRow] {
        var order: [String] = []
        var buckets: [String: [WorkspaceSnapshot]] = [:]
        for s in list {
            let key = s.group ?? ("id:" + s.id)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(s)
        }
        var out: [HistoryRow] = []
        for key in order {
            guard let entries = buckets[key], let first = entries.first else { continue }
            let dir = entries.first(where: { $0.kind == .dir })
            let files = entries.filter { $0.kind == .file }
            let isGroup = entries.count > 1 || dir != nil
            let title = "work/" + (dir?.rel ?? first.rel)
            let bytes = entries.reduce(0) { $0 + $1.byteCount }

            let subtitle: String
            if let d = dir {
                if d.rel == first.rel && files.isEmpty {
                    subtitle = "空目录 · 还原将重建该目录"
                } else {
                    subtitle = "\(files.count) 个文件 · \(byteText(bytes)) · 还原将重建目录并写回全部文件"
                }
            } else if first.kind == .absent {
                subtitle = "原本不存在 · 还原将删除这个新建项"
            } else {
                subtitle = "\(byteText(bytes)) · 还原为这一版内容"
            }

            out.append(HistoryRow(id: key,
                                  title: title,
                                  subtitle: subtitle,
                                  reason: WorkspaceSnapshots.label(for: first.reason),
                                  date: first.createdAt,
                                  bytes: bytes,
                                  entries: entries,
                                  isGroup: isGroup))
        }
        return out
    }

    private func byteText(_ n: Int) -> String {
        if n < 1024 { return "\(n) B" }
        if n < 1024 * 1024 { return String(format: "%.1f KB", Double(n) / 1024.0) }
        return String(format: "%.1f MB", Double(n) / (1024.0 * 1024.0))
    }

    // MARK: 操作

    private func restore(_ row: HistoryRow) {
        guard let target = row.entries.first(where: { $0.group != nil && $0.kind == .dir })
            ?? row.entries.first(where: { $0.group != nil })
            ?? row.entries.first else { return }
        do {
            let text = try WorkspaceSnapshots.shared.restore(target)
            message = text
            isError = false
            reload()
        } catch {
            message = "还原失败：\(error.localizedDescription)"
            isError = true
        }
    }

    private func discard(_ row: HistoryRow) {
        WorkspaceSnapshots.shared.discard(row.entries)
        message = "已删除这条历史记录"
        isError = false
        reload()
    }

    private func clearAll() {
        WorkspaceSnapshots.shared.clear()
        message = "已清空全部历史快照"
        isError = false
        reload()
    }
}
