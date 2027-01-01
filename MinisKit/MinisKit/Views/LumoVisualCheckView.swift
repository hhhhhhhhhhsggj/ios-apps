import SwiftUI
import PhotosUI

/// 本机截图核对（iOS 17+），不自带 NavigationStack。截图只来自用户通过系统相册选择器选的图片：
/// ImageIO 降采样 + Vision OCR 全在本机后台完成，不上传、不写相册、不写日志、不调用模型。
@MainActor
struct LumoVisualCheckView: View {
    @ObservedObject private var engine = GGUFEngine.shared
    @ObservedObject private var mcp = MCPServer.shared
    @ObservedObject private var models = LocalModelStore.shared
    @Environment(\.verticalSizeClass) private var verticalSize

    @State private var item: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var lines: [LumoVisualCheck.Line] = []
    @State private var busy = false
    @State private var errorText: String?
    @State private var notice: String?
    @State private var selected: Int?
    @State private var target = ""
    @State private var ticket = UUID()
    @State private var checks: [LumoDeviceCheck.Item] = []

    private var match: LumoVisualCheck.Match { LumoVisualCheck.match(target: target, lines: lines) }
    private var previewHeight: CGFloat { verticalSize == .compact ? 190 : 360 }
    private var selectedLine: LumoVisualCheck.Line? { lines.first { $0.id == selected } }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                shotSection
                textSection
                targetSection
                checkSection
                Section("隐私与边界") {
                    LumoVisualHint("截图只来自你用系统相册选择器选的那一张；不上传、不写入相册、不写日志，也不把截图或识别全文发给任何模型。")
                    LumoVisualHint("这里没有跨应用控制、凭据读取、屏幕抓取或点击输入，也不执行任何命令；需要操作敏感内容时，请在来源 App 里手动完成。")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("截图核对与设备体检")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: item) { _, new in load(new) }
            .onChange(of: selected) { _, id in if let id { withAnimation { proxy.scrollTo("line-\(id)", anchor: .center) } } }
            .onAppear { if checks.isEmpty { refresh() } }
        }
    }

    /// 截图：相册选择 → 降采样 → OCR；加载态可取消，失败给可见反馈，可随时更换截图复核。
    private var shotSection: some View {
        Section {
            PhotosPicker(selection: $item, matching: .images, photoLibrary: .shared()) {
                Label(image == nil ? "选择截图" : "更换截图复核", systemImage: "photo.on.rectangle").font(.body.weight(.medium))
            }
            .disabled(busy)
            if busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在本机降采样并识别文字…").font(.subheadline).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("取消", role: .cancel) { cancel() }
                }
            }
            if let errorText { LumoVisualFeedback(symbol: "exclamationmark.triangle", text: errorText) }
            if let notice, !busy { LumoVisualFeedback(symbol: "info.circle", text: notice) }
            if let image {
                LumoVisualPreview(image: image, lines: lines, selected: $selected, matched: match.ids, maxHeight: previewHeight)
                LumoVisualHint("图上每个框对应下面列表的一行，点框即可选中那一行。")
                HStack(spacing: 12) {
                    Button("重新识别") { retry() }.disabled(busy)
                    Spacer(minLength: 8)
                    Button("清除截图", role: .destructive) { clear() }.disabled(busy)
                }
            } else if !busy {
                LumoVisualFeedback(symbol: "text.viewfinder", text: "还没有选择截图", detail: "从系统相册里挑一张截图；只在本机处理。")
            }
        } header: {
            Text("截图")
        } footer: {
            LumoVisualHint("截图只来自系统相册选择器：本机 ImageIO 降采样、Vision 识别，不上传、不写入相册、不写日志。")
        }
    }

    /// 文字与位置：每行一个条目（序号、百分比坐标、文字），与图上的框一一对应。
    private var textSection: some View {
        Section {
            if lines.isEmpty {
                LumoVisualFeedback(symbol: "list.bullet.rectangle", text: busy ? "正在识别…" : "暂无识别结果", detail: "识别完成后逐行列出文字和位置；点一行会在图上高亮对应框。")
            } else {
                ForEach(lines) { line in
                    Button { selected = selected == line.id ? nil : line.id } label: {
                        LumoVisualLineRow(line: line, selected: selected == line.id, matched: match.ids.contains(line.id))
                    }
                    .buttonStyle(.plain)
                    .id("line-\(line.id)")
                }
            }
        } header: {
            Text(lines.isEmpty ? "文字与位置" : "文字与位置（\(lines.count) 行）")
        } footer: {
            if let line = selectedLine {
                LumoVisualFeedback(symbol: "text.cursor", text: "已选：\(line.text)",
                                   detail: "\(LumoVisualCheck.percentLabel(line.box)) · 置信度 \(Int((line.confidence * 100).rounded()))%")
            } else {
                LumoVisualHint("顺序为从上到下、同一行从左到右；位置是文字框在图片里的比例百分比坐标。")
            }
        }
    }

    /// 目标文本：本机比对，判断已出现 / 未出现。
    private var targetSection: some View {
        Section {
            TextField("输入目标文本，例如验证码 1234", text: $target)
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("核对结果").font(.subheadline).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(match.text)
                    .font(.subheadline.weight(match.ids.isEmpty ? .regular : .semibold))
                    .foregroundStyle(match.ids.isEmpty ? Color.secondary : Color.primary)
                    .multilineTextAlignment(.trailing)
            }
            if let line = selectedLine { Button("用所选文字作为目标") { target = line.text } }
            if selected != nil { Button("取消所选文字") { selected = nil } }
        } header: {
            Text("目标文本")
        } footer: {
            LumoVisualHint("只在本机把目标文本和识别结果逐字比对（忽略大小写、空白与换行），不会询问模型，也不会操作其它 App。")
        }
    }

    /// 只读体检：引擎是否链接 / 运行、MCP 是否打开（不读口令）、是否存在 GGUF。
    private var checkSection: some View {
        Section {
            ForEach(checks) { check in LumoVisualCheckRow(check: check) }
            Button("重新体检") { refresh() }
        } header: {
            Text("本机设备助手体检（只读）")
        } footer: {
            LumoVisualHint("只读查看：推理引擎是否链接 / 正在运行、MCP 是否打开（不读取口令）、模型目录里有没有 GGUF。不会自动启动引擎或打开 MCP，也不写任何文件。")
        }
    }

    // MARK: - 操作

    private func load(_ new: PhotosPickerItem?) {
        guard let new else { return }
        let current = UUID()
        ticket = current; busy = true; errorText = nil; notice = nil; lines = []; selected = nil; image = nil
        Task {
            defer { if ticket == current { busy = false } }
            do {
                guard let data = try await new.loadTransferable(type: Data.self) else { throw LumoVisualCheck.Failure.unreadableImage }
                let decoded = try await Task.detached(priority: .userInitiated) { try LumoVisualCheck.downsample(data) }.value
                guard ticket == current else { return }
                image = decoded
                try await recognize(current)
            } catch is CancellationError {
            } catch { fail(error, current) }
        }
    }

    private func retry() {
        guard image != nil, !busy else { return }
        let current = UUID()
        ticket = current; busy = true; errorText = nil; notice = nil; lines = []; selected = nil
        Task {
            defer { if ticket == current { busy = false } }
            do { try await recognize(current) } catch is CancellationError {} catch { fail(error, current) }
        }
    }

    private func recognize(_ current: UUID) async throws {
        guard let image else { return }
        let found = try await LumoVisualCheck.recognize(image)
        guard ticket == current else { return }
        lines = found
        if found.isEmpty { errorText = "这张图里没有识别到文字，可换一张更清晰的截图复核。" }
    }

    private func fail(_ error: Error, _ current: UUID) {
        guard ticket == current else { return }
        if let described = error as? LocalizedError, let text = described.errorDescription { errorText = text }
        else { errorText = error.localizedDescription }
    }

    private func cancel() { ticket = UUID(); busy = false; notice = "已取消本次识别，可重新选择或重新识别截图。" }

    private func clear() { ticket = UUID(); busy = false; image = nil; lines = []; selected = nil; errorText = nil; notice = nil }

    private func refresh() { checks = LumoDeviceCheck.items(engine: engine, server: mcp, store: models) }
}

// MARK: - 预览：图片 + 文字框（随容器尺寸与旋转重排）

private struct LumoVisualPreview: View {
    let image: UIImage
    let lines: [LumoVisualCheck.Line]
    @Binding var selected: Int?
    let matched: Set<Int>
    let maxHeight: CGFloat

    var body: some View {
        GeometryReader { geo in
            let frame = LumoVisualCheck.fittedRect(image: image.size, in: geo.size)
            ZStack(alignment: .topLeading) {
                Image(uiImage: image).resizable().interpolation(.medium)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                ForEach(lines) { line in
                    let rect = LumoVisualCheck.pixels(line.box, in: frame.size)
                    let active = selected == line.id, hit = matched.contains(line.id)
                    Button { selected = active ? nil : line.id } label: {
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(active ? Color.accentColor : (hit ? Color.orange : Color.secondary.opacity(0.6)), lineWidth: active ? 2.5 : 1)
                            .background(RoundedRectangle(cornerRadius: 3)
                                .fill(active ? Color.accentColor.opacity(0.2) : (hit ? Color.orange.opacity(0.15) : Color.clear)))
                            .frame(width: max(rect.width, 12), height: max(rect.height, 12))
                    }
                    .buttonStyle(.plain)
                    .offset(x: frame.minX + rect.minX, y: frame.minY + rect.minY)
                    .accessibilityLabel(line.text)
                }
            }
        }
        .aspectRatio(max(image.size.width, 1) / max(image.size.height, 1), contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: maxHeight)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3), lineWidth: 0.5) }
    }
}
private struct LumoVisualLineRow: View {
    let line: LumoVisualCheck.Line
    let selected: Bool
    let matched: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(line.id + 1)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .frame(minWidth: 22, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(line.text).font(.body).foregroundStyle(.primary).lineLimit(3)
                Text("\(LumoVisualCheck.percentLabel(line.box)) · 置信度 \(Int((line.confidence * 100).rounded()))%")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            if matched { Text("命中").font(.caption2.weight(.semibold)).foregroundStyle(.primary) }
            if selected { Image(systemName: "checkmark.circle.fill").font(.footnote).foregroundStyle(.primary) }
        }
        .padding(.vertical, 2).contentShape(Rectangle())
    }
}
private struct LumoVisualCheckRow: View {
    let check: LumoDeviceCheck.Item

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: check.ok ? "checkmark.circle" : "circle.dashed").font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary).frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(check.title).font(.subheadline).foregroundStyle(.primary)
                    Spacer(minLength: 6)
                    Text(check.value).font(.footnote.monospaced()).foregroundStyle(.primary).multilineTextAlignment(.trailing)
                }
                Text(check.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 灰色说明文字。
struct LumoVisualHint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
    }
}

/// 一行反馈：图标 + 主文字（primary）+ 可选灰色说明；用于未选、取消、无结果、失败等状态。
struct LumoVisualFeedback: View {
    let symbol: String
    let text: String
    var detail: String? = nil
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(text).font(.subheadline).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
