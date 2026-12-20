import SwiftUI

// AI 终端小窗：贴在输入框上方的"小黑终端"。
// - 只读投影当前会话（TerminalTrace），不执行命令、不重放历史；
// - 实时输出由工具通过 LiveTraceScope.key + TerminalFeed 推进来，调用结束即释放；
// - 键 = owner(assistant message ID) + ":" + call ID，退出/切换会话立即清空，绝不串台；
// - 缩略图、历史摘要默认脱敏，剪贴板等私有工具的结果根本不进缩略图；
// - 点一下展开全文（可左右切换本会话的真实历史），可收起、可关闭并从原位重新打开。

/// 请求作用域的实时尾巴。只留内存，不落盘，不建独立历史库。
@MainActor final class TerminalFeed: ObservableObject {
    static let shared = TerminalFeed()
    @Published private(set) var tails: [String: String] = [:]
    private var order: [String] = []
    /// 单条尾巴最多保留的字符（一次调用内）
    private let cap = 16000
    /// 同时最多保留的尾巴数量（防御异常情况下的泄漏）
    private let limit = 32

    func receive(_ key: String, _ text: String) {
        guard !key.isEmpty, !text.isEmpty else { return }
        let merged = (tails[key] ?? "") + text
        if tails[key] == nil {
            order.append(key)
            while order.count > limit {
                let stale = order.removeFirst()
                if stale != key { tails[stale] = nil }
            }
        }
        tails[key] = merged.count > cap ? String(merged.suffix(cap)) : merged
    }

    func finish(_ key: String) {
        tails[key] = nil
        order.removeAll { $0 == key }
    }

    /// 丢掉某个会话的全部尾巴（退出/删除会话时用），不会碰到别的会话。
    func discard(_ owner: UUID) {
        let prefix = owner.uuidString + ":"
        for key in tails.keys.filter({ $0.hasPrefix(prefix) }) { tails[key] = nil }
        order.removeAll { $0.hasPrefix(prefix) }
    }

    /// 同一会话内只保留仍在执行中的调用，其余（已结束/被中断）立即释放。
    func prune(owner: UUID, keeping: Set<String>) {
        let prefix = owner.uuidString + ":"
        for key in tails.keys.filter({ $0.hasPrefix(prefix) && !keeping.contains($0) }) { tails[key] = nil }
        order.removeAll { $0.hasPrefix(prefix) && !keeping.contains($0) }
    }

    func tail(_ key: String) -> String { tails[key] ?? "" }
}

// MARK: - 配色（小黑终端）

private enum PeekTheme {
    static let panel = Color(red: 0.075, green: 0.085, blue: 0.095)
    static let screen = Color(red: 0.02, green: 0.025, blue: 0.03)
    static let edge = Color.white.opacity(0.12)
    static let fg = Color(red: 0.90, green: 0.95, blue: 0.90)
    static let dim = Color(red: 0.52, green: 0.62, blue: 0.56)
    static let green = Color(red: 0.36, green: 0.92, blue: 0.48)
    static let cyan = Color(red: 0.45, green: 0.84, blue: 1.0)
    static let amber = Color(red: 1.0, green: 0.76, blue: 0.32)
    static let red = Color(red: 1.0, green: 0.45, blue: 0.40)
}

// MARK: - 小窗

@MainActor struct TerminalPeek: View {
    @EnvironmentObject private var st: AppState
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.scenePhase) private var scene
    @ObservedObject private var live = TerminalFeed.shared
    @AppStorage("peek.enabled") private var enabled = true
    @State private var pinned: String?
    @State private var collapsed = false
    @State private var overlay = false
    @State private var items: [TerminalTrace] = []
    @State private var owner: UUID?
    @State private var reference: UUID?
    @State private var showAll = false
    @State private var follow = true
    @State private var reveal = false
    /// 宿主页面是否在前台：ChatView / CodeAgentView 离开时传 false，小窗隐藏并清空跟随
    var isActive = true
    var compact = false

    // MARK: 派生状态

    /// 宿主活跃且前台：后台/切走时不做任何工作，也不显示
    private var hostActive: Bool { isActive && scene == .active }
    private var visible: [TerminalTrace] { showAll ? items : items.filter { $0.terminal } }

    private var refreshID: String {
        let p = st.checkpoint
        return [
            st.currentID.uuidString,
            String(st.messages.count),
            st.messages.last?.id.uuidString ?? "",
            p?.messageID?.uuidString ?? "",
            p?.pendingIDs.joined(separator: ",") ?? "",
            p?.phase ?? "",
            enabled ? "1" : "0",
            hostActive ? "1" : "0"
        ].joined(separator: "/")
    }

    private func currentIndex(_ rows: [TerminalTrace]) -> Int {
        if let p = pinned, let i = rows.firstIndex(where: { $0.id == p }) { return i }
        return max(0, rows.count - 1)
    }

    // MARK: 主体

    var body: some View {
        let rows = visible
        let index = currentIndex(rows)
        ZStack(alignment: .leading) {
            if !hostActive || owner != st.currentID || rows.isEmpty {
                Color.clear.frame(height: 0)
            } else if enabled {
                strip(rows, index)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .sheet(isPresented: $overlay) { details }
            } else {
                reopen(rows)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: refreshID) { await refresh() }
        .onChange(of: st.currentID) { _, _ in reset() }
        .onDisappear { reset() }
    }

    /// 换会话/离开页面：立刻清掉跟随状态与投影，绝不把上一个会话的记录带到下一个
    private func reset() {
        pinned = nil
        collapsed = false
        overlay = false
        reveal = false
        reference = nil
        follow = true
        items = []
        owner = nil
    }

    private func refresh() async {
        guard hostActive else {
            if !items.isEmpty { items = [] }
            owner = nil
            pinned = nil
            overlay = false
            reveal = false
            return
        }
        let conversation = st.currentID
        let point = st.checkpoint
        let messages = st.messages
        let updated = await Task.detached(priority: .userInitiated) {
            TerminalTrace.rows(messages, point: point)
        }.value
        guard !Task.isCancelled, conversation == st.currentID else { return }
        // 新的一轮终端调用开始：自动还原小窗
        if updated.contains(where: { $0.terminal && $0.phase == .running }), reference != point?.messageID {
            collapsed = false
            reference = point?.messageID
        }
        if let p = pinned, !updated.contains(where: { $0.id == p }) { pinned = nil }
        items = updated
        owner = conversation
        if updated.isEmpty { overlay = false }
        // 只保留仍在执行中的调用尾巴；已结束的立即释放
        live.prune(owner: conversation, keeping: Set(updated.filter { $0.phase == .running }.map { $0.key }))
    }

    // MARK: 行内小窗

    private func strip(_ rows: [TerminalTrace], _ index: Int) -> some View {
        let current = rows[index]
        let small = compact || collapsed || vertical == .compact
        return HStack(spacing: 2) {
            Button { openDetails() } label: {
                HStack(spacing: 8) {
                    if small || !current.terminal || current.secret { glyph(current) } else { thumbnail(current) }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            if current.phase == .running {
                                ProgressView().controlSize(.mini).tint(PeekTheme.cyan)
                            } else {
                                Image(systemName: current.phase == .done ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(status(current))
                            }
                            Text(name(current))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PeekTheme.fg)
                                .lineLimit(1)
                            Text(current.engine)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(PeekTheme.dim)
                                .lineLimit(1)
                        }
                        Text(caption(current))
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .foregroundStyle(PeekTheme.dim)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开 AI 终端 " + name(current) + " " + duration(current))
            if rows.count > 1 { navigation(rows, index) }
            menu(current)
        }
        .padding(.leading, 7)
        .padding(.trailing, 3)
        .padding(.vertical, 5)
        .background(PeekTheme.panel, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(PeekTheme.edge, lineWidth: 0.6) }
        .simultaneousGesture(DragGesture(minimumDistance: 24, coordinateSpace: .local).onEnded { value in
            guard rows.count > 1, abs(value.translation.width) > abs(value.translation.height) * 1.4 else { return }
            move(value.translation.width < 0 ? 1 : -1, rows, index)
        })
    }

    private func name(_ row: TerminalTrace) -> String {
        let mapped = ToolGuide.title(row.name)
        return mapped == row.name ? row.title : mapped
    }

    private func status(_ row: TerminalTrace) -> Color {
        switch row.phase {
        case .running: return PeekTheme.cyan
        case .done: return PeekTheme.green
        case .failed: return PeekTheme.red
        case .interrupted: return PeekTheme.amber
        }
    }

    private func duration(_ row: TerminalTrace) -> String {
        guard let t = row.elapsed else { return row.phase.rawValue }
        return row.phase.rawValue + " · " + (t < 1000 ? "\(t) ms" : String(format: "%.1f s", Double(t) / 1000))
    }

    /// 第二行：状态 + 最新一行（始终脱敏；私有工具只说"已折叠"）
    private func caption(_ row: TerminalTrace) -> String {
        let time = duration(row)
        let line = brief(row)
        return line.isEmpty ? time : time + " · " + line
    }

    private func brief(_ row: TerminalTrace) -> String {
        if row.secret { return "私有内容已折叠" }
        if row.phase == .running {
            let t = TerminalTrace.redact(TerminalTrace.clean(live.tail(row.key)))
            let line = TerminalTrace.firstLine(t, limit: 72)
            return line.isEmpty ? TerminalTrace.snippet(row.request, limit: 72) : line
        }
        let line = TerminalTrace.firstLine(String(row.result.prefix(1200)), limit: 72)
        if line.isEmpty { return TerminalTrace.snippet(row.request, limit: 72) }
        return TerminalTrace.redact(line)
    }

    /// 小尺寸用图标（私有工具永远不进缩略图）
    private func glyph(_ row: TerminalTrace) -> some View {
        Image(systemName: row.secret ? "lock.fill" : (row.terminal ? "terminal.fill" : "wrench.and.screwdriver.fill"))
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(status(row))
            .frame(width: 30, height: 32)
    }

    /// 缩略图：迷你小黑屏，最多 3 行（执行中带光标）。只用脱敏文本；私有工具返回空 → 画锁。
    private func thumbnail(_ row: TerminalTrace) -> some View {
        let lines = screenLines(row)
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(PeekTheme.screen)
            if lines.isEmpty {
                Image(systemName: row.secret ? "lock.fill" : "terminal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(PeekTheme.dim)
                    .frame(width: 62, height: 34)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { item in
                        Text(item.element)
                            .font(.system(size: 7, weight: .medium, design: .monospaced))
                            .foregroundStyle(PeekTheme.green)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2.5)
                .frame(width: 62, height: 34, alignment: .topLeading)
                .clipped()
            }
        }
        .frame(width: 62, height: 34)
        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5) }
        .accessibilityHidden(true)
    }

    private func screenLines(_ row: TerminalTrace) -> [String] {
        guard !row.secret else { return [] }
        var raw = row.cleanResult
        if row.phase == .running {
            let tail = TerminalTrace.clean(live.tail(row.key))
            raw = tail.isEmpty ? row.cleanRequest : row.cleanRequest + "\n" + tail
        }
        let safe = TerminalTrace.redact(raw)
        var lines = TerminalTrace.tailLines(safe, count: row.phase == .running ? 2 : 3, width: 12)
        if row.phase == .running { lines.append("▊") }
        return lines
    }

    // MARK: 左右切换真实历史

    private func navigation(_ rows: [TerminalTrace], _ index: Int) -> some View {
        HStack(spacing: 0) {
            pagerButton("chevron.left", "上一条历史", disabled: index <= 0) { move(-1, rows, index) }
            Text("\(index + 1)/\(rows.count)")
                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                .foregroundStyle(PeekTheme.dim)
                .frame(minWidth: 24)
            pagerButton("chevron.right", "下一条历史", disabled: index >= rows.count - 1) { move(1, rows, index) }
        }
    }

    private func pagerButton(_ icon: String, _ label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PeekTheme.fg)
                .frame(width: 22, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.25 : 1)
        .accessibilityLabel(label)
    }

    private func move(_ delta: Int, _ rows: [TerminalTrace], _ index: Int) {
        let next = index + delta
        guard rows.indices.contains(next) else { return }
        reveal = false   // 换一条记录就回到默认脱敏
        if next == rows.count - 1 {
            pinned = nil
            follow = true
        } else {
            pinned = rows[next].id
            follow = false
        }
    }

    // MARK: 菜单 / 关闭 / 重开

    private func menu(_ current: TerminalTrace) -> some View {
        Menu {
            Button { openDetails() } label: { Label("展开全文", systemImage: "arrow.up.left.and.arrow.down.right") }
            Button { collapsed.toggle() } label: { Label(collapsed ? "还原小窗" : "收起小窗", systemImage: "rectangle.compress.vertical") }
            Button { showAll.toggle(); pinned = nil; follow = true } label: {
                Label(showAll ? "只看终端" : "显示全部工具", systemImage: "line.3.horizontal.decrease.circle")
            }
            Button { pinned = nil; follow = true } label: { Label("回到最新", systemImage: "forward.end") }
            Divider()
            Button(role: .destructive) { close() } label: { Label("关闭小窗", systemImage: "eye.slash") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PeekTheme.dim)
                .frame(width: 26, height: 32)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("AI 终端小窗选项")
    }

    private func openDetails() {
        reveal = false
        overlay = true
    }

    private func close() {
        overlay = false
        reveal = false
        enabled = false
    }

    /// 关闭后的原位入口：有记录时露出一个小胶囊，点一下重新打开小窗
    private func reopen(_ rows: [TerminalTrace]) -> some View {
        let running = rows.contains { $0.phase == .running }
        return HStack(spacing: 0) {
            Button {
                pinned = nil
                collapsed = false
                follow = true
                enabled = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(running ? PeekTheme.cyan : PeekTheme.green)
                    Text("AI 终端")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PeekTheme.fg)
                    Text(running ? "执行中" : "\(rows.count) 条记录")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(PeekTheme.dim)
                    Text("展开")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PeekTheme.green)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(PeekTheme.panel, in: Capsule())
                .overlay { Capsule().strokeBorder(PeekTheme.edge, lineWidth: 0.6) }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("重新打开 AI 终端小窗")
            Spacer(minLength: 0)
        }
    }

    // MARK: 展开全文（详情）

    private var details: some View {
        let rows = visible
        let index = currentIndex(rows)
        return NavigationStack {
            VStack(spacing: 0) {
                if rows.indices.contains(index) {
                    detailHeader(rows, index)
                    Divider().overlay(PeekTheme.edge)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            detailBlock("命令", text: rows[index].safeRequest)
                            detailBlock(rows[index].phase == .running ? "实时输出" : "完整输出", text: outputText(rows[index]))
                            if rows[index].secret { secretRow() }
                            Text("只读投影：小窗不会重新执行任何命令；历史与缩略图默认脱敏，实时输出仅在本次调用期间留在内存里。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PeekTheme.dim)
                        }
                        .padding(14)
                    }
                } else {
                    Text("暂无终端记录")
                        .foregroundStyle(PeekTheme.dim)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(PeekTheme.panel.ignoresSafeArea())
            .navigationTitle("AI 终端")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { overlay = false }
                        .foregroundStyle(PeekTheme.green)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(collapsed ? "还原小窗" : "收起小窗") { collapsed.toggle() }
                        .foregroundStyle(PeekTheme.green)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .onDisappear { reveal = false }
    }

    private func detailHeader(_ rows: [TerminalTrace], _ index: Int) -> some View {
        let row = rows[index]
        return HStack(spacing: 8) {
            pagerButton("chevron.left", "上一条历史", disabled: index <= 0) { move(-1, rows, index) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: row.phase == .done ? "checkmark.circle.fill" : (row.phase == .running ? "clock" : "exclamationmark.triangle.fill"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(status(row))
                    Text(name(row))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(PeekTheme.fg)
                        .lineLimit(1)
                    Text(row.engine)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(PeekTheme.dim)
                        .lineLimit(1)
                }
                Text(duration(row) + " · 第 \(index + 1)/\(rows.count) 条真实历史" + (follow ? " · 跟随最新" : ""))
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(PeekTheme.dim)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            pagerButton("chevron.right", "下一条历史", disabled: index >= rows.count - 1) { move(1, rows, index) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func detailBlock(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(PeekTheme.cyan)
            Text(text.isEmpty ? "（无输出）" : text)
                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                .foregroundStyle(PeekTheme.fg)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(11)
        .background(PeekTheme.screen, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(PeekTheme.edge, lineWidth: 0.5) }
    }

    private func secretRow() -> some View {
        Button {
            reveal.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: reveal ? "eye.slash" : "eye")
                    .font(.system(size: 11, weight: .semibold))
                Text(reveal ? "重新脱敏（当前显示私有原文）" : "显示原文（私有工具，默认脱敏）")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(PeekTheme.amber)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(PeekTheme.screen, in: Capsule())
            .overlay { Capsule().strokeBorder(PeekTheme.edge, lineWidth: 0.5) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// 详情里的输出文本：私有工具默认只显示占位说明；只有用户手动点"显示原文"才给未脱敏原文。
    private func outputText(_ row: TerminalTrace) -> String {
        if row.secret && !reveal { return row.secretNote }
        let raw: String
        if row.phase == .running {
            let t = live.tail(row.key)
            if t.isEmpty { return "等待引擎输出…" }
            raw = t
        } else {
            raw = row.cleanResult
        }
        let cleaned = TerminalTrace.clean(raw)
        return reveal ? cleaned : TerminalTrace.redact(cleaned)
    }
}
