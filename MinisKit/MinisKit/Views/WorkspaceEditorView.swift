import SwiftUI
import UIKit

// MARK: - 工作区单文件编辑器
//
// 由工作区列表推入：顶部文件信息、代码编辑区、底部状态与保存按钮，
// 工具栏提供预览 / 运行入口，菜单里保留浏览器、API 调试、格式化等原有能力。

struct WorkspaceEditorView: View {
    let rel: String
    var deskDirty: ((Bool) -> Void)? = nil

    @State private var text = ""
    @State private var original = ""
    @State private var loaded = false
    @State private var missing = false
    @State private var discardDraft = false
    @State private var savedAt: Date?
    @State private var showPreview = false
    @State private var previewSrc: WebView.Source = .html("")
    @State private var previewTitle = ""
    @State private var runURL: URL?
    @State private var showBrowser = false
    @State private var showAPI = false
    @State private var pendingDelete = false
    @State private var showHistory = false
    @State private var saveError: String?
    @AppStorage("pref.codeFont") private var codeFont: Double = 12.5
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    private var url: URL { WorkspaceFiles.url(for: rel) }
    private var ext: String { (rel as NSString).pathExtension.lowercased() }
    private var name: String { (rel as NSString).lastPathComponent }
    private var dirty: Bool { loaded && text != original }
    private var editable: Bool { !WorkspaceFiles.isBinary(ext) }
    private var runnable: Bool { WorkspaceFiles.isRunnable(ext) }
    private var previewable: Bool { WorkspaceFiles.isPreviewable(ext) }
    /// 最近一次可还原的快照（含「原本不存在」的记录）
    private var latestSnapshot: WorkspaceSnapshot? {
        WorkspaceSnapshots.shared.latest(for: "work/" + rel)
    }
    private var lineCount: Int { text.isEmpty ? 0 : text.components(separatedBy: "\n").count }
    private var fileSize: Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    }

    var body: some View {
        ZStack {
            LumoAuraBackground(intensity: 0.65).ignoresSafeArea()

            VStack(spacing: 0) {
                header

                if missing {
                    missingView
                } else if !editable {
                    binaryView
                } else {
                    editor
                    footer
                }
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            KeyboardDoneBar { dismissKeyboard() }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !missing && runnable {
                    Button {
                        runFile()
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .accessibilityLabel("运行")
                } else if !missing && previewable {
                    Button {
                        previewText()
                    } label: {
                        Image(systemName: "safari")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .accessibilityLabel("预览")
                }

                Menu {
                    Button {
                        save()
                    } label: { Label("保存", systemImage: "square.and.arrow.down") }
                    if previewable {
                        Button {
                            previewText()
                        } label: { Label("预览", systemImage: "safari") }
                    }
                    if runnable {
                        Button {
                            runFile()
                        } label: { Label("运行", systemImage: "play.fill") }
                    }
                    if looksLikeJSON {
                        Button {
                            formatJSON()
                        } label: { Label("格式化 JSON", systemImage: "text.alignleft") }
                    }
                    Button {
                        UIPasteboard.general.string = text
                    } label: { Label("复制全文", systemImage: "doc.on.doc") }
                    if deskDirty != nil && dirty {
                        Button("放弃草稿并返回", systemImage:"xmark", role:.destructive) { discardDraft = true }
                    }
                    Button {
                        load(force: true)
                    } label: { Label("重新读取", systemImage: "arrow.clockwise") }
                    Divider()
                    Button {
                        restoreLatest()
                    } label: { Label("还原上一版本", systemImage: "arrow.uturn.backward") }
                    Button {
                        showHistory = true
                    } label: { Label("历史快照（可还原）", systemImage: "clock.arrow.circlepath") }
                    Divider()
                    Button {
                        if dirty { save() }
                        showBrowser = true
                    } label: { Label("浏览器", systemImage: "globe") }
                    Button {
                        if dirty { save() }
                        showAPI = true
                    } label: { Label("API 调试", systemImage: "network") }
                    Divider()
                    Button(role: .destructive) {
                        pendingDelete = true
                    } label: { Label("删除此文件", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15, weight: .medium))
                }
                .accessibilityLabel("更多操作")
            }
        }
        .onAppear { load() }
        .onChange(of:dirty) { _,value in deskDirty?(value) }
        .navigationBarBackButtonHidden(deskDirty != nil && dirty)
        .confirmationDialog("放弃当前草稿？磁盘上的文件不会改变。", isPresented: $discardDraft, titleVisibility: .visible) {
            Button("放弃草稿", role:.destructive) { deskDirty?(false); dismiss() }
            Button("取消", role:.cancel) {}
        }
        .onChange(of: text) { _, _ in
            if savedAt != nil { savedAt = nil }
        }
        .sheet(isPresented: $showPreview) {
            PreviewSheet(source: previewSrc, title: previewTitle)
        }
        .sheet(isPresented: $showHistory, onDismiss: { load(force: true) }) {
            WorkspaceHistoryView(rel: rel)
        }
        .alert("操作未完成", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } })) {
            Button("好", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
        .sheet(item: Binding(
            get: { runURL.map { RunTarget(url: $0, rel: rel) } },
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
        .alert("删除此文件？", isPresented: $pendingDelete) {
            Button("删除", role: .destructive) { deleteFile() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从 work/ 移除 \(rel)。删除前会自动留一份快照，之后可在「历史快照」里一键还原。")
        }
    }

    // MARK: 顶部文件信息

    private var header: some View {
        HStack(spacing: 10) {
            LumoIconTile(symbol: WorkspaceFiles.symbol(for: ext),
                         gradient: WorkspaceFiles.colors(for: ext), size: 32)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if dirty {
                        LumoPill(text: "未保存", icon: "circle.fill", tint: .orange)
                    } else if savedAt != nil {
                        LumoPill(text: "已保存", icon: "checkmark", tint: .green)
                    }
                }

                Text(rel)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    // MARK: 编辑器

    private var editor: some View {
        TextEditor(text: $text)
            .font(.system(size: codeFont, design: .monospaced))
            .foregroundStyle(Color.primary)
            .scrollContentBackground(.hidden)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(scheme == .dark
                          ? Color(white: 0.10).opacity(0.94)
                          : Color.white.opacity(0.92))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(LinearGradient(
                        colors: [Color.white.opacity(scheme == .dark ? 0.16 : 0.90),
                                 LumoTheme.violet.opacity(scheme == .dark ? 0.24 : 0.16)],
                        startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8)
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("\(lineCount) 行 · \(text.count) 字符 · \(WorkspaceFiles.sizeText(text.utf8.count))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 0)

            Button {
                save()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 12, weight: .semibold))
                    Text("保存")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background {
                    Capsule().fill(LumoTheme.solidGradient)
                        .opacity(dirty ? 1 : 0.35)
                }
            }
            .buttonStyle(LumoPressStyle(scale: 0.95))
            .disabled(!dirty)
            .accessibilityLabel("保存")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)
        }
    }

    // MARK: 特殊文件

    private var missingView: some View {
        ScrollView {
            VStack(spacing: 14) {
                LumoEmptyState(icon: "questionmark.folder.fill",
                               title: "文件不存在",
                               message: "可能已在别处删除或被重命名：\(rel)。删除前的快照还在，可以直接还原回来。")
                    .padding(.horizontal, 16)
                    .padding(.top, 20)

                if latestSnapshot != nil {
                    LumoGradientButton(title: "从快照还原", icon: "arrow.uturn.backward") {
                        restoreLatest()
                    }
                    .padding(.horizontal, 32)
                }
            }
        }
    }

    private var binaryView: some View {
        ScrollView {
            VStack(spacing: 12) {
                LumoIconTile(symbol: WorkspaceFiles.symbol(for: ext),
                             gradient: WorkspaceFiles.colors(for: ext), size: 56)
                    .padding(.top, 12)
                Text(name)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text("\(WorkspaceFiles.kindLabel(ext)) · \(WorkspaceFiles.sizeText(fileSize))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("这类文件不支持文本编辑，可以直接预览或分享。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                VStack(spacing: 10) {
                    if previewable {
                        LumoGradientButton(title: "预览", icon: "eye.fill") {
                            previewText()
                        }
                    }
                    Button {
                        ShareBus.shared.share(url)
                    } label: {
                        Label("分享", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(LumoTheme.violet)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(LumoTheme.violet.opacity(0.12), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(LumoTheme.violet.opacity(0.22),
                                                       lineWidth: 0.6)
                            }
                    }
                    .buttonStyle(LumoPressStyle(scale: 0.98))
                }
                .padding(.horizontal, 6)
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
            .padding(22)
            .lumoCard(radius: 24, tint: LumoTheme.violet)
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
    }

    // MARK: 文件操作

    private var looksLikeJSON: Bool {
        if ext == "json" { return true }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("{") || t.hasPrefix("[")
    }

    private func load(force: Bool = false) {
        if loaded && !force { return }
        let u = url
        guard FileManager.default.fileExists(atPath: u.path) else {
            missing = true
            loaded = true
            return
        }
        missing = false
        if !editable {
            text = ""
            original = ""
            loaded = true
            return
        }
        let s = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
        text = s
        original = s
        loaded = true
    }

    private func save() {
        guard editable, !missing else { return }
        let u = url
        guard let current = try? String(contentsOf:u, encoding:.utf8), current == original else {
            saveError = "文件已被其他操作修改。请先复制草稿，再重新读取核对。"; return
        }
        let data = Data(text.utf8)

        // 1. 保存前先留改前快照：快照失败就老老实实不保存，并告诉用户
        let snaps: [WorkspaceSnapshot]
        do {
            snaps = try WorkspaceSnapshots.shared.capture("work/" + rel, reason: "editor_save")
        } catch {
            saveError = "保存前快照失败，未保存：\(error.localizedDescription)"
            SideloadStore.shared.log(.warn, "保存前快照失败：\(rel)")
            return
        }

        // 2. 原子写：同目录临时文件 + 替换，失败不会留下半截文件
        do {
            try AtomicFile.write(data, to: u)
        } catch {
            // 没写成就把这次快照撤回，历史里不留废记录
            WorkspaceSnapshots.shared.discardIfUnchanged(snaps)
            saveError = "保存失败：\(error.localizedDescription)"
            SideloadStore.shared.log(.warn, "保存失败：\(rel)")
            return
        }

        // 3. 读回核对，确认落盘才算成功
        guard let back = try? Data(contentsOf: u), back == data else {
            WorkspaceSnapshots.shared.discardIfUnchanged(snaps)
            saveError = "保存后校验不一致，未确认成功。可用「历史快照」还原上一版本。"
            SideloadStore.shared.log(.warn, "保存校验失败：\(rel)")
            return
        }

        original = text
        savedAt = Date()
    }

    private func restoreLatest() {
        guard let snap = latestSnapshot else {
            saveError = "还没有可还原的快照"
            return
        }
        do {
            _ = try WorkspaceSnapshots.shared.restore(snap)
        } catch {
            saveError = "还原失败：\(error.localizedDescription)"
            return
        }
        load(force: true)
        savedAt = Date()
    }

    private func previewText() {
        previewSrc = WorkspaceFiles.source(for: rel, text: text, url: url)
        previewTitle = name
        showPreview = true
    }

    private func runFile() {
        if dirty { save() }
        guard !dirty else { return }
        runURL = url
    }

    private func formatJSON() {
        guard let f = PreviewKit.formatJSON(text) else {
            SideloadStore.shared.log(.warn, "JSON 解析失败：\(rel)")
            return
        }
        text = f
    }

    private func deleteFile() {
        // 删除前留快照，失败就不删，保证文件可恢复
        let snaps: [WorkspaceSnapshot]
        do {
            snaps = try WorkspaceSnapshots.shared.capture("work/" + rel, reason: "editor_delete")
        } catch {
            saveError = "删除前快照失败，未删除：\(error.localizedDescription)"
            return
        }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            WorkspaceSnapshots.shared.discardIfUnchanged(snaps)
            saveError = "删除失败：\(error.localizedDescription)"
            return
        }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            WorkspaceSnapshots.shared.discardIfUnchanged(snaps)
            saveError = "删除后文件仍存在，操作未完成"
            return
        }
        SideloadStore.shared.log(.info, "已删除 \(rel)（可在历史快照里还原）")
        dismiss()
    }
}
