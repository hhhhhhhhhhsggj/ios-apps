import SwiftUI
import UniformTypeIdentifiers

// ============================================================================
// Lumo · 本地手机量化模型市场（界面）
//
// 对接方式：
//   LocalModelMarket { url in
//       // 推理页：用 url 加载本地 GGUF（本页不实现推理）
//   }
//
// 只负责：展示已实测目录、下载 / 暂停 / 续传 / 取消 / 删除 / 导入 / 校验。
// 风格：Lumo 简洁原生——inset grouped 列表 + lumoCard 卡片 + LumoPill 胶囊标签 + 系统语义色。
// ============================================================================

/// 下载确认弹窗的模型（独立于视图隔离，避免 actor 隔离带来的值类型限制）
private struct DownloadPrompt: Identifiable {
    let id: String
    let spec: LocalModelSpec
    let disclosure: LocalModelDisclosure
}

/// 导入确认弹窗的模型
private struct ImportPrompt: Identifiable {
    let id: String
    let name: String
    let file: ScopedFile
    let disclosure: LocalModelDisclosure
}

/// 文件选择器返回的 URL 需要持有安全作用域访问；取消 / 确认后由视图负责释放
private final class ScopedFile {
    let url: URL
    private let scoped: Bool
    private var released = false

    init(url: URL) {
        self.url = url
        self.scoped = url.startAccessingSecurityScopedResource()
    }

    func release() {
        guard scoped, !released else { return }
        released = true
        url.stopAccessingSecurityScopedResource()
    }

    deinit {
        if scoped, !released {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

@MainActor
struct LocalModelMarket: View {
    @ObservedObject private var store: LocalModelStore
    private let open: (URL) -> Void
    private let useInChat: ((LocalModelEntry) -> Void)?

    /// 选中的文件及其安全作用域访问（取消 / 关闭页面 / 导入结束都会释放）
    @State private var candidateFile: ScopedFile?
    @State private var downloadPrompt: DownloadPrompt?
    @State private var importPrompt: ImportPrompt?
    @State private var deletePrompt: LocalModelEntry?
    @State private var showImporter = false
    @State private var showMethodology = false
    @State private var showMirrorEditor = false
    @State private var mirrorDraft = ""
    @State private var actionError: String?
    @State private var notice: String?

    init(open: @escaping (URL) -> Void,
         useInChat: ((LocalModelEntry) -> Void)? = nil) {
        self.open = open
        self.useInChat = useInChat
        self._store = ObservedObject(wrappedValue: LocalModelStore.shared)
    }

    // MARK: 视图

    var body: some View {
        NavigationStack {
            List {
                headerRow
                sourceSection

                if let message = actionError {
                    errorRow(message)
                }

                Section {
                    ForEach(store.catalogEntries) { entry in
                        catalogRow(entry)
                    }
                } header: {
                    sectionHeader("推荐模型 · 已实测目录（\(store.catalogEntries.count) 个）")
                } footer: {
                    Text("目录固定到具体提交版本，大小与 SHA-256 来自官方元数据并用 Range 探测核对；无论官方直链还是自定义镜像，落盘前都按同一组固定值校验。这里展示的是元数据核验，不是真机跑分。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                if !store.importedEntries.isEmpty {
                    Section {
                        ForEach(store.importedEntries) { entry in
                            importedRow(entry)
                        }
                    } header: {
                        sectionHeader("本机导入的 GGUF（\(store.importedEntries.count) 个）")
                    }
                }

                importSection

                Section {
                    EmptyView()
                } footer: {
                    Text("本页只做下载、校验与导入管理；推理由推理页完成。已安装文件位于 Application Support/LocalModels，不参与 iCloud 备份。内存建议为理论估算，真机表现取决于系统内存压力与热降频。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(LumoAuraBackground(intensity: 0.85))
            .navigationTitle("本地模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showImporter = true
                        } label: {
                            Label("导入 GGUF…", systemImage: "square.and.arrow.down")
                        }
                        Button {
                            store.refresh()
                        } label: {
                            Label("刷新存储状态", systemImage: "arrow.clockwise")
                        }
                        Button {
                            showMethodology = true
                        } label: {
                            Label("目录验证方式", systemImage: "checkmark.seal")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .tint(LumoTheme.violet)
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [UTType.data],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { handlePicked(url) }
            case .failure(let error):
                actionError = "选择文件失败：\(error.localizedDescription)"
            }
        }
        .alert(downloadPrompt?.disclosure.title ?? "确认下载",
               isPresented: downloadPromptBinding,
               presenting: downloadPrompt) { prompt in
            Button(prompt.disclosure.confirmTitle) {
                store.startDownload(prompt.spec)
            }
            Button("取消", role: .cancel) { }
        } message: { prompt in
            Text(prompt.disclosure.message)
        }
        .alert(importPrompt?.disclosure.title ?? "确认导入",
               isPresented: importPromptBinding,
               presenting: importPrompt) { prompt in
            Button(prompt.disclosure.confirmTitle) {
                importPrompt = nil
                beginImport(prompt.file, name: prompt.name)
            }
            Button("取消", role: .cancel) {
                releaseCandidate()
            }
        } message: { prompt in
            Text(prompt.disclosure.message)
        }
        .alert(deletePrompt.map { "删除 \($0.title)？" } ?? "确认删除",
               isPresented: deletePromptBinding,
               presenting: deletePrompt) { entry in
            Button("删除", role: .destructive) {
                delete(entry)
            }
            Button("取消", role: .cancel) { }
        } message: { entry in
            Text("会从本机删除 \(entry.fileName)（约 \(LocalModelKit.formatBytes(entry.totalBytes))）及同名断点，不影响下载源；之后需要重新下载或导入。")
        }
        .alert("目录验证方式", isPresented: $showMethodology) {
            Button("知道了", role: .cancel) { }
        } message: {
            Text("\(LocalModelCatalog.methodology)\n\n最近一次实测：\(LocalModelCatalog.verifiedAt)（UTC）。\n\n\(LocalModelKit.resourceNote)\n\n内存建议 = 权重体积 + 上下文 KV 缓存 + 运行时开销的理论估算，不是真机测试结果。")
        }
        .alert("自定义下载镜像", isPresented: $showMirrorEditor) {
            TextField("https://hf-mirror.com", text: $mirrorDraft)
            Button("保存并启用") {
                if let message = store.setDownloadSource(.customMirror, mirrorBaseURL: mirrorDraft) {
                    actionError = message
                } else {
                    notice = "已启用自定义镜像：\(store.downloadSourceHost)"
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("只替换下载根地址（必须 https），路径仍为 /<仓库>/resolve/<固定提交>/<文件名>。无论用哪个源，最终都按目录固定的字节数与 SHA-256 校验，不一致就丢弃。")
        }
        .onDisappear {
            releaseCandidate()
        }
    }

    // MARK: 绑定

    private var downloadPromptBinding: Binding<Bool> {
        Binding(get: { downloadPrompt != nil },
                set: { value in if !value { downloadPrompt = nil } })
    }

    private var importPromptBinding: Binding<Bool> {
        Binding(get: { importPrompt != nil },
                set: { value in if !value { importPrompt = nil } })
    }

    private var deletePromptBinding: Binding<Bool> {
        Binding(get: { deletePrompt != nil },
                set: { value in if !value { deletePrompt = nil } })
    }

    // MARK: 顶部概览

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                LumoIconTile(symbol: "cpu", gradient: [LumoTheme.blue, LumoTheme.violet], size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text("手机本地 GGUF 模型")
                        .font(.headline)
                    Text("0.5B–3B 量化 · Qwen 官方 / DeepSeek 蒸馏")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            Text("挑一个装进手机：下载可随时暂停、断点继续；装好后交给推理页使用。下载与导入前都会先说明网络流量和本地存储占用。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    LumoPill(text: "已安装 \(installedCount) 个", icon: "checkmark.circle", tint: .green)
                    LumoPill(text: "已占用 \(LocalModelKit.formatBytes(store.installedBytes))", icon: "internaldrive", tint: LumoTheme.blue)
                    if store.partialBytes > 0 {
                        LumoPill(text: "断点 \(LocalModelKit.formatBytes(store.partialBytes))", icon: "pause.circle", tint: .orange)
                    }
                    if let free = store.freeDiskBytes {
                        LumoPill(text: "可用 \(LocalModelKit.formatBytes(free))", icon: "externaldrive", tint: LumoTheme.violet)
                    }
                    LumoPill(text: "本机内存约 \(store.deviceMemoryGB) GB", icon: "memorychip", tint: LumoTheme.cyan)
                }
                .padding(.vertical, 1)
            }

            Button {
                showMethodology = true
            } label: {
                Label("目录怎么验证的？", systemImage: "checkmark.seal")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(LumoTheme.violet)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 16, elevated: false)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var installedCount: Int {
        store.entries.reduce(0) { sum, entry in
            if case .installed = entry.status { return sum + 1 }
            return sum
        }
    }

    // MARK: 下载源（官方 HF / 用户自定义镜像）

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .foregroundStyle(LumoTheme.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("下载源")
                        .font(.subheadline.weight(.semibold))
                    Text(store.downloadSource == .huggingFace
                         ? "Hugging Face 官方 · huggingface.co"
                         : "自定义镜像 · \(store.downloadSourceHost)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                sourceButton("官方 HF", icon: "globe", active: store.downloadSource == .huggingFace) {
                    actionError = nil
                    if let message = store.setDownloadSource(.huggingFace) {
                        actionError = message
                    } else if store.activeTransferCount > 0 {
                        notice = "已切回官方源；正在传输的任务仍用原地址，暂停后继续才使用新源。"
                    } else {
                        notice = "下载源：Hugging Face 官方"
                    }
                }
                sourceButton("自定义镜像", icon: "arrow.triangle.branch", active: store.downloadSource == .customMirror) {
                    actionError = nil
                    if LocalModelKit.normalizedMirrorBaseURL(store.mirrorBaseURL) != nil {
                        if let message = store.setDownloadSource(.customMirror) {
                            actionError = message
                        } else if store.activeTransferCount > 0 {
                            notice = "已启用镜像 \(store.downloadSourceHost)；正在传输的任务仍用原地址，暂停后继续才使用新源。"
                        } else {
                            notice = "下载源：\(store.downloadSourceHost)"
                        }
                    } else {
                        mirrorDraft = store.mirrorBaseURL
                        showMirrorEditor = true
                    }
                }
            }

            if store.downloadSource == .customMirror {
                Button {
                    mirrorDraft = store.mirrorBaseURL
                    showMirrorEditor = true
                } label: {
                    Label("修改镜像地址…", systemImage: "pencil")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LumoTheme.violet)
                }
                .buttonStyle(.plain)
            }

            Text("官方源与自定义镜像只改变下载地址，固定 revision 不变；完成后始终按目录固定的字节数与 SHA-256 校验，镜像内容不一致会被丢弃，不会落盘。切换只影响新发起或继续的下载。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 16, elevated: false)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func sourceButton(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.white : LumoTheme.violet)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(active ? LumoTheme.violet : Color(uiColor: .tertiarySystemFill),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(LumoPressStyle())
    }

    // MARK: 错误条

    private func errorRow(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("知道了") { actionError = nil }
                .font(.footnote.weight(.semibold))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 14, tint: Color.orange, elevated: false)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // MARK: 目录条目卡片

    private func catalogRow(_ entry: LocalModelEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                LumoIconTile(symbol: icon(for: entry), gradient: gradient(for: entry), size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    if let spec = entry.spec {
                        Text(spec.publisher)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                statusBadge(entry)
            }

            if let spec = entry.spec {
                Text(spec.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                chipRow(for: spec)
                VStack(alignment: .leading, spacing: 2) {
                    Label("内存建议约 \(LocalModelKit.formatBytes(Int64(spec.peakMemoryMB) * 1_000_000)) · 建议设备内存 ≥ \(spec.recommendedDeviceRAMGB) GB（理论估算，非真机实测）", systemImage: "memorychip")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("许可：\(spec.license) · \(spec.licenseNote)", systemImage: "doc.text")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            progressBlock(entry)
            controls(entry)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 16, elevated: false)
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func importedRow(_ entry: LocalModelEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                LumoIconTile(symbol: "shippingbox", gradient: [LumoTheme.cyan, LumoTheme.blue], size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.headline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("自定义 GGUF · \(LocalModelKit.formatBytes(entry.totalBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                statusBadge(entry)
            }

            if let sha = entry.actualSHA256 {
                Text("SHA-256 \(sha.prefix(16))…")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            if let message = entry.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            controls(entry)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 16, tint: LumoTheme.cyan, elevated: false)
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // MARK: 卡片内部件

    private func icon(for entry: LocalModelEntry) -> String {
        guard let spec = entry.spec else { return "shippingbox" }
        if spec.id.contains("deepseek") { return "brain" }
        if spec.family.contains("Qwen3") { return "sparkles" }
        if spec.parameterCount.hasPrefix("3") { return "bolt.fill" }
        if spec.parameterCount.hasPrefix("0.") { return "leaf.fill" }
        return "cpu"
    }

    private func gradient(for entry: LocalModelEntry) -> [Color] {
        guard let spec = entry.spec else { return [LumoTheme.cyan, LumoTheme.blue] }
        if spec.id.contains("deepseek") { return [LumoTheme.violet, LumoTheme.blue] }
        if spec.family.contains("Qwen3") { return [LumoTheme.cyan, LumoTheme.violet] }
        return [LumoTheme.blue, LumoTheme.violet]
    }

    @ViewBuilder
    private func statusBadge(_ entry: LocalModelEntry) -> some View {
        switch entry.status {
        case .available:
            LumoPill(text: "未下载", icon: "arrow.down.circle", tint: Color.secondary)
        case .queued:
            LumoPill(text: "排队中", icon: "clock", tint: LumoTheme.blue)
        case .downloading:
            LumoPill(text: percentText(entry), icon: "arrow.down.circle.fill", tint: LumoTheme.blue)
        case .paused:
            LumoPill(text: "已暂停", icon: "pause.circle.fill", tint: Color.orange)
        case .verifying:
            LumoPill(text: "校验中", icon: "checkmark.shield", tint: LumoTheme.violet)
        case .installed(let verified):
            LumoPill(text: verified ? "已校验" : "待校验",
                     icon: verified ? "checkmark.seal.fill" : "exclamationmark.triangle",
                     tint: verified ? Color.green : Color.orange)
        case .failed:
            LumoPill(text: "失败", icon: "xmark.octagon", tint: Color.red)
        }
    }

    private func chipRow(for spec: LocalModelSpec) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                LumoPill(text: spec.parameterCount, icon: "cube", tint: LumoTheme.blue)
                LumoPill(text: spec.quantization, icon: "dial.medium", tint: LumoTheme.violet)
                LumoPill(text: "\(spec.contextLength / 1024)K 上下文", icon: "text.alignleft", tint: LumoTheme.cyan)
                LumoPill(text: spec.humanSize, icon: "internaldrive", tint: LumoTheme.blue)
                LumoPill(text: spec.license, icon: "doc.text", tint: Color.secondary)
            }
            .padding(.vertical, 1)
        }
    }

    @ViewBuilder
    private func progressBlock(_ entry: LocalModelEntry) -> some View {
        switch entry.status {
        case .downloading, .paused, .verifying:
            VStack(alignment: .leading, spacing: 5) {
                ProgressView(value: entry.fraction)
                    .tint(entry.status == .paused ? Color.orange : LumoTheme.violet)
                HStack(spacing: 6) {
                    Text("\(LocalModelKit.formatBytes(entry.bytesDone)) / \(LocalModelKit.formatBytes(entry.totalBytes))")
                    if case .downloading = entry.status {
                        Text("·")
                        Text(LocalModelKit.formatSpeed(entry.bytesPerSecond))
                        if let eta = entry.remainingSeconds {
                            Text("· 剩余约 \(LocalModelKit.formatDuration(eta))")
                        }
                    }
                    Spacer(minLength: 0)
                    Text(percentText(entry))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(Color.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .installed(let verified):
            if !verified {
                Text("文件已存在但尚未通过 SHA-256 校验（或曾被修改）。点「校验」核对，或删除后重新下载 / 导入。")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func controls(_ entry: LocalModelEntry) -> some View {
        switch entry.status {
        case .available:
            if let spec = entry.spec {
                primaryButton("下载 · \(spec.humanSize)", icon: "arrow.down.circle") {
                    requestDownload(spec)
                }
            }
        case .queued:
            HStack(spacing: 8) {
                Label("等待前面的下载完成…", systemImage: "clock")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                secondaryButton("取消", icon: "xmark") { store.cancel(entry.id) }
            }
        case .downloading:
            HStack(spacing: 8) {
                secondaryButton("暂停", icon: "pause.fill") { store.pause(entry.id) }
                secondaryButton("取消", icon: "xmark", role: .destructive) { store.cancel(entry.id) }
            }
        case .paused:
            HStack(spacing: 8) {
                primaryButton("继续下载 · 剩 \(LocalModelKit.formatBytes(entry.remainingBytes))", icon: "play.fill") {
                    store.resume(entry.id)
                }
                secondaryButton("取消", icon: "xmark", role: .destructive) { store.cancel(entry.id) }
            }
        case .verifying:
            HStack(spacing: 8) {
                ProgressView().scaleEffect(0.8)
                Text("正在流式计算 SHA-256…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        case .installed(let verified):
            VStack(spacing: 8) {
                primaryButton("用这个模型", icon: "play.circle.fill") {
                    openEntry(entry)
                }
                if useInChat != nil {
                    secondaryButton("用于主聊天", icon: "bubble.left.and.bubble.right") {
                        useInChat?(entry)
                    }
                }
                HStack(spacing: 8) {
                    secondaryButton(verified ? "重新校验" : "校验", icon: "checkmark.shield") {
                        Task { await store.verifyInstalled(entry.id) }
                    }
                    secondaryButton("删除", icon: "trash", role: .destructive) {
                        deletePrompt = entry
                    }
                }
                if verified, let url = store.fileURL(for: entry.id) {
                    Text(url.lastPathComponent)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .failed:
            HStack(spacing: 8) {
                primaryButton(entry.bytesDone > 0 ? "继续下载" : "重试", icon: "arrow.clockwise") {
                    store.retry(entry.id)
                }
                secondaryButton("取消", icon: "xmark", role: .destructive) { store.cancel(entry.id) }
            }
        }
    }

    // MARK: 导入区

    private var importSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    LumoIconTile(symbol: "square.and.arrow.down.on.square", gradient: [LumoTheme.cyan, LumoTheme.blue], size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("导入本机 GGUF")
                            .font(.headline)
                        Text("从「文件」里选一个 .gguf；导入前先告知副本占用，不联网。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }

                if store.isImporting {
                    VStack(alignment: .leading, spacing: 5) {
                        ProgressView(value: Double(store.importBytesDone), total: Double(max(1, store.importTotalBytes)))
                            .tint(LumoTheme.violet)
                        Text("复制并计算 SHA-256：\(LocalModelKit.formatBytes(store.importBytesDone)) / \(LocalModelKit.formatBytes(store.importTotalBytes))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button {
                        notice = nil
                        showImporter = true
                    } label: {
                        Label("选择 GGUF 文件…", systemImage: "doc.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LumoTheme.violet)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(LumoPressStyle())
                }

                if let notice {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 16, tint: LumoTheme.cyan, elevated: false)
            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } header: {
            sectionHeader("导入已有模型")
        }
    }

    // MARK: 按钮

    private func primaryButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(LumoTheme.solidGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(LumoPressStyle())
    }

    private func secondaryButton(_ title: String, icon: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(role == .destructive ? Color.red : Color.accentColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(LumoPressStyle())
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(nil)
    }

    private func percentText(_ entry: LocalModelEntry) -> String {
        "\(Int((entry.fraction * 100).rounded()))%"
    }

    // MARK: 动作

    /// 下载前先展示网络流量 / 本地存储 / 内存建议 / 许可，用户确认后才真正发起请求
    private func requestDownload(_ spec: LocalModelSpec) {
        actionError = nil
        notice = nil
        let disclosure = store.disclosure(for: spec)
        downloadPrompt = DownloadPrompt(id: spec.id, spec: spec, disclosure: disclosure)
    }

    /// 文件选择器回调：先启动安全作用域访问，再做静态校验与告知
    private func handlePicked(_ url: URL) {
        actionError = nil
        notice = nil
        let file = ScopedFile(url: url)
        switch store.importDisclosure(for: url) {
        case .success(let disclosure):
            candidateFile?.release()
            candidateFile = file
            importPrompt = ImportPrompt(id: disclosure.id, name: url.lastPathComponent, file: file, disclosure: disclosure)
        case .failure(let error):
            file.release()
            actionError = error.errorDescription ?? "无法导入该文件"
        }
    }

    private func releaseCandidate() {
        candidateFile?.release()
        candidateFile = nil
    }

    private func beginImport(_ file: ScopedFile, name: String) {
        actionError = nil
        Task {
            do {
                let id = try await store.importModel(from: file.url)
                file.release()
                candidateFile = nil
                notice = "已导入：\(store.entry(for: id)?.title ?? name)"
            } catch {
                file.release()
                candidateFile = nil
                actionError = (error as? LocalModelError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func delete(_ entry: LocalModelEntry) {
        do {
            try store.delete(entry.id)
            notice = "已删除：\(entry.title)"
        } catch {
            actionError = (error as? LocalModelError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 只把已安装且文件仍在目录内的 URL 交给推理页
    private func openEntry(_ entry: LocalModelEntry) {
        guard let url = store.fileURL(for: entry.id) else {
            actionError = "文件不存在或未安装完成：\(entry.fileName)"
            return
        }
        open(url)
    }
}
