import SwiftUI
import UIKit
import ImageIO
import Foundation

// MARK: - 电脑工作台 · 文件预览内容视图
//
// 只负责「内容 + 底部紧凑操作栏」：
//   · 调用方给出 work/ 下不含 work/ 前缀的真实相对路径（rel）
//   · 全程用 ToolPath("work/" + rel) 解析，并二次校验解析结果仍在 work/ 内、
//     路径上没有任何符号链接，防止越界读取
//   · 文件读取 / 解码 / 编码嗅探都在后台任务里完成，主线程不做磁盘 I/O
//   · HTML / SVG 这类可能执行脚本的文件绝不自动加载，必须点「确认加载预览」
//   · 文本类只读取前缀（默认 200 KB），Markdown 300 KB，超过会截断并给出提示
//   · 不造任何假内容：空文件、二进制、过大、解码失败都是真实状态说明
//
// 外壳（窗口、浮动、最小化）由父容器处理；本视图自适应 260...800 宽、155...800 高。

@MainActor
struct DeskPreview: View {

    let rel: String
    let onEdit: () -> Void
    let onMention: () -> Void
    let onClose: () -> Void

    @State private var state: DeskPreviewState = .loading
    @State private var token: Int = 0
    @State private var webLoading: Bool = false

    init(rel: String,
         onEdit: @escaping () -> Void,
         onMention: @escaping () -> Void,
         onClose: @escaping () -> Void) {
        self.rel = rel
        self.onEdit = onEdit
        self.onMention = onMention
        self.onClose = onClose
    }

    // MARK: 主体

    var body: some View {
        GeometryReader { geo in
            let w = max(0, geo.size.width)
            let h = max(0, geo.size.height)
            let compact = h < 236
            VStack(spacing: 0) {
                header(meta: currentMeta, loading: isLoading, compact: compact)
                hairline
                content(width: w)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                hairline
                actionBar(width: w)
            }
            .frame(width: w, height: h, alignment: .top)
            .background(DeskPreviewPalette.background)
        }
        .background(DeskPreviewPalette.background)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(DeskPreviewPalette.hairline, lineWidth: 0.6)
        }
        .task(id: taskKey) {
            await loadCurrent()
        }
        .onChange(of: rel) { _, _ in
            webLoading = false
            state = .loading
        }
    }

    private var taskKey: String { "\(rel)#\(token)" }

    /// 后台读取 + 校验 + 分类，全部在 detached 任务里完成，避免主线程 I/O
    private func loadCurrent() async {
        let target = rel
        let result = await Task.detached(priority: .userInitiated) {
            DeskPreviewIO.load(rel: target)
        }.value
        guard !Task.isCancelled else { return }
        state = result
    }

    // MARK: 元信息

    private var derivedMeta: DeskPreviewMeta {
        let parts = rel.split(separator: "/")
        let name = parts.last.map(String.init) ?? rel
        let safeName = name.isEmpty ? "未命名" : name
        return DeskPreviewMeta(rel: rel,
                               name: safeName,
                               ext: (safeName as NSString).pathExtension.lowercased(),
                               size: 0,
                               modified: nil)
    }

    private var currentMeta: DeskPreviewMeta {
        switch state {
        case .ready(let result):            return result.meta
        case .failed(let meta, _):          return meta ?? derivedMeta
        case .loading:                      return derivedMeta
        }
    }

    private var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    // MARK: 顶部信息栏

    private func header(meta: DeskPreviewMeta, loading: Bool, compact: Bool) -> some View {
        HStack(spacing: 9) {
            iconBadge(meta: meta, side: compact ? 26 : 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(meta.name)
                    .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
                    .foregroundStyle(DeskPreviewPalette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !compact {
                    Text(subtitle(meta: meta, loading: loading))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(DeskPreviewPalette.subtext)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 6)
            trailingBadge(meta: meta, loading: loading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 6 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeskPreviewPalette.header)
        .accessibilityElement(children: .combine)
    }

    private func subtitle(meta: DeskPreviewMeta, loading: Bool) -> String {
        var parts: [String] = [WorkspaceFiles.kindLabel(meta.ext)]
        if loading {
            parts.append("读取中…")
        } else {
            if meta.size > 0 { parts.append(WorkspaceFiles.sizeText(meta.size)) }
            if let date = meta.modified { parts.append(WorkspaceFiles.timeText(date)) }
        }
        return parts.joined(separator: " · ")
    }

    private func iconBadge(meta: DeskPreviewMeta, side: CGFloat) -> some View {
        let raw = WorkspaceFiles.colors(for: meta.ext)
        let colors = raw.isEmpty ? [Color.gray] : raw
        return ZStack {
            RoundedRectangle(cornerRadius: side * 0.30, style: .continuous)
                .fill(LinearGradient(colors: colors,
                                     startPoint: .topLeading,
                                     endPoint: .bottomTrailing))
            Image(systemName: WorkspaceFiles.symbol(for: meta.ext))
                .font(.system(size: side * 0.46, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: side, height: side)
        .overlay {
            RoundedRectangle(cornerRadius: side * 0.30, style: .continuous)
                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5)
        }
    }

    @ViewBuilder
    private func trailingBadge(meta: DeskPreviewMeta, loading: Bool) -> some View {
        if loading {
            ProgressView()
                .controlSize(.mini)
        } else if meta.size > 0 {
            Text(WorkspaceFiles.sizeText(meta.size))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(DeskPreviewPalette.subtext)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(DeskPreviewPalette.chip, in: Capsule())
        } else if !meta.ext.isEmpty {
            Text(meta.ext.uppercased())
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(DeskPreviewPalette.subtext)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(DeskPreviewPalette.chip, in: Capsule())
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(DeskPreviewPalette.hairline)
            .frame(height: 0.6)
    }

    // MARK: 内容区

    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        switch state {
        case .loading:
            loadingBody

        case .failed(let meta, let message):
            DeskPreviewMessageView(symbol: "exclamationmark.triangle.fill",
                                   tint: DeskPreviewPalette.warn,
                                   title: "无法预览",
                                   message: message,
                                   footnote: "work/" + (meta?.rel ?? rel))

        case .ready(let result):
            VStack(spacing: 0) {
                if let notice = result.notice {
                    noticeBar(notice)
                }
                bodyView(result.body, width: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var loadingBody: some View {
        VStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("正在读取文件…")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(DeskPreviewPalette.subtext)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func noticeBar(_ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 9.5, weight: .semibold))
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(DeskPreviewPalette.warn)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeskPreviewPalette.warn.opacity(0.11))
        .overlay(alignment: .bottom) {
            Rectangle().fill(DeskPreviewPalette.hairline).frame(height: 0.6)
        }
    }

    @ViewBuilder
    private func bodyView(_ body: DeskPreviewBody, width: CGFloat) -> some View {
        switch body {
        case .markdown(let text):
            markdownBody(text, width: width)

        case .plain(let text):
            plainBody(text)

        case .code(let lang, let text, let mayExecute):
            DeskPreviewCodeView(lang: lang, code: text, mayExecute: mayExecute)

        case .image(let box):
            imageBody(box)

        case .pdf(let url):
            webBody(url)

        case .web(let url):
            webBody(url)

        case .gate(let gate):
            DeskPreviewGateView(gate: gate,
                                onConfirm: { confirmGate(gate) })

        case .info(let symbol, let title, let message, let warn):
            DeskPreviewMessageView(symbol: symbol,
                                   tint: warn ? DeskPreviewPalette.warn : DeskPreviewPalette.subtext,
                                   title: title,
                                   message: message,
                                   footnote: nil)
        }
    }

    // MARK: Markdown（复用 MarkdownView）

    private func markdownBody(_ text: String, width: CGFloat) -> some View {
        ScrollView {
            MarkdownView(text: text, fontSize: width < 360 ? 14 : 15)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(DeskPreviewPalette.card)
    }

    // MARK: 纯文本

    private func plainBody(_ text: String) -> some View {
        ScrollView {
            Text(text)
                .font(.system(size: 13.5))
                .foregroundStyle(DeskPreviewPalette.text)
                .lineSpacing(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
        .background(DeskPreviewPalette.card)
    }

    // MARK: 图片（可双击 / 捏合缩放）

    private func imageBody(_ box: DeskPreviewImageBox) -> some View {
        ZStack(alignment: .bottomTrailing) {
            DeskPreviewPalette.canvas
            DeskPreviewZoomableImage(image: box.image)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if box.pixel.width > 0, box.pixel.height > 0 {
                Text(pixelLabel(box.pixel))
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DeskPreviewPalette.subtext)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(DeskPreviewPalette.badge, in: Capsule())
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private func pixelLabel(_ size: CGSize) -> String {
        "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    // MARK: PDF / 已确认加载的网页（复用 WebView）

    private func webBody(_ url: URL) -> some View {
        ZStack {
            DeskPreviewPalette.canvas
            WebView(source: .file(url), loading: $webLoading)
                .id(token)
            if webLoading {
                ProgressView()
                    .controlSize(.small)
                    .padding(10)
                    .background(DeskPreviewPalette.badge, in: Circle())
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    /// 用户在确认页点了「确认加载预览」之后，才把 HTML / SVG 交给 WebView
    private func confirmGate(_ gate: DeskPreviewGate) {
        guard case .ready(let result) = state else { return }
        state = .ready(DeskPreviewResult(meta: result.meta,
                                         body: .web(gate.url),
                                         notice: result.notice))
    }

    // MARK: 底部紧凑操作栏

    private func actionBar(width: CGFloat) -> some View {
        Group {
            if width >= 300 {
                HStack(spacing: 5) {
                    barButton(title: "引用",
                              symbol: "quote.bubble.fill",
                              tint: .white,
                              filled: true,
                              a11y: "引用此文件到对话",
                              action: onMention)
                    barButton(title: "编辑",
                              symbol: "square.and.pencil",
                              tint: LumoTheme.blue,
                              filled: false,
                              a11y: "编辑此文件",
                              action: onEdit)
                    barButton(title: "刷新",
                              symbol: "arrow.clockwise",
                              tint: LumoTheme.violet,
                              filled: false,
                              a11y: "重新读取并刷新预览",
                              action: { refreshTapped() })
                    barButton(title: "关闭",
                              symbol: "xmark",
                              tint: DeskPreviewPalette.neutral,
                              filled: false,
                              a11y: "关闭预览，回到文件列表",
                              action: onClose)
                }
                .padding(.horizontal, 10)
            } else {
                HStack(spacing: 6) {
                    iconButton(symbol: "quote.bubble.fill",
                               tint: .white,
                               filled: true,
                               a11y: "引用此文件到对话",
                               action: onMention)
                    iconButton(symbol: "square.and.pencil",
                               tint: LumoTheme.blue,
                               filled: false,
                               a11y: "编辑此文件",
                               action: onEdit)
                    iconButton(symbol: "arrow.clockwise",
                               tint: LumoTheme.violet,
                               filled: false,
                               a11y: "重新读取并刷新预览",
                               action: { refreshTapped() })
                    iconButton(symbol: "xmark",
                               tint: DeskPreviewPalette.neutral,
                               filled: false,
                               a11y: "关闭预览，回到文件列表",
                               action: onClose)
                }
                .padding(.horizontal, 10)
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(DeskPreviewPalette.bar)
    }

    /// 刷新：清掉网页加载态、回到加载中，并让 `.task` 重新跑一遍（HTML 会再次要求确认）
    private func refreshTapped() {
        webLoading = false
        state = .loading
        token &+= 1
    }

    private func barButton(title: String,
                           symbol: String,
                           tint: Color,
                           filled: Bool,
                           a11y: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .bold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(filled ? Color.white : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background { barBackground(tint: tint, filled: filled) }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(DeskPreviewPressStyle())
        .accessibilityLabel(a11y)
    }

    private func iconButton(symbol: String,
                            tint: Color,
                            filled: Bool,
                            a11y: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(filled ? Color.white : tint)
                .frame(width: 44, height: 30)
                .background { barBackground(tint: tint, filled: filled) }
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(DeskPreviewPressStyle())
        .accessibilityLabel(a11y)
    }

    @ViewBuilder
    private func barBackground(tint: Color, filled: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        if filled {
            shape.fill(LumoTheme.solidGradient)
        } else {
            shape
                .fill(tint.opacity(0.13))
                .overlay { shape.strokeBorder(tint.opacity(0.24), lineWidth: 0.6) }
        }
    }
}

// MARK: - 配色

private enum DeskPreviewPalette {
    static let background = Color(lumoLight: Color(red: 0.957, green: 0.965, blue: 0.984),
                                  lumoDark: Color(red: 0.071, green: 0.078, blue: 0.098))
    static let header = Color(lumoLight: Color(red: 0.988, green: 0.992, blue: 1.000),
                              lumoDark: Color(red: 0.098, green: 0.106, blue: 0.129))
    static let bar = Color(lumoLight: Color(red: 0.980, green: 0.986, blue: 0.998),
                           lumoDark: Color(red: 0.086, green: 0.094, blue: 0.116))
    static let card = Color(lumoLight: .white,
                            lumoDark: Color(red: 0.110, green: 0.118, blue: 0.145))
    static let canvas = Color(lumoLight: Color(red: 0.972, green: 0.978, blue: 0.992),
                              lumoDark: Color(red: 0.055, green: 0.062, blue: 0.082))
    static let chip = Color(lumoLight: Color(red: 0.922, green: 0.933, blue: 0.956),
                            lumoDark: Color(white: 1.0, opacity: 0.08))
    static let badge = Color(lumoLight: Color(white: 0.950),
                             lumoDark: Color(white: 1.0, opacity: 0.12))
    static let hairline = Color(lumoLight: Color(white: 0.870),
                                lumoDark: Color(white: 1.0, opacity: 0.10))
    static let text = Color(lumoLight: Color(white: 0.090),
                            lumoDark: Color(white: 0.940))
    static let subtext = Color(lumoLight: Color(white: 0.420),
                               lumoDark: Color(white: 0.660))
    static let gutter = Color(lumoLight: Color(white: 0.620),
                              lumoDark: Color(white: 0.400))
    static let neutral = Color(lumoLight: Color(white: 0.400),
                               lumoDark: Color(white: 0.740))
    static let warn = Color(lumoLight: Color(red: 0.850, green: 0.520, blue: 0.050),
                            lumoDark: Color(red: 0.980, green: 0.720, blue: 0.280))
}

// MARK: - 数据模型

private struct DeskPreviewMeta: Sendable {
    let rel: String
    let name: String
    let ext: String
    let size: Int
    let modified: Date?

    var kindLabel: String { WorkspaceFiles.kindLabel(ext) }
}

private struct DeskPreviewImageBox: @unchecked Sendable {
    let image: UIImage
    let pixel: CGSize
}

private struct DeskPreviewGate: Sendable {
    let url: URL
    let title: String
    let note: String
    let source: String?
    let sourceTruncated: Bool
    let sourceLang: String
}

private enum DeskPreviewBody {
    case markdown(String)
    case plain(String)
    case code(lang: String, text: String, mayExecute: Bool)
    case image(DeskPreviewImageBox)
    case pdf(URL)
    case web(URL)
    case gate(DeskPreviewGate)
    case info(symbol: String, title: String, message: String, warn: Bool)
}

private struct DeskPreviewResult: @unchecked Sendable {
    let meta: DeskPreviewMeta
    let body: DeskPreviewBody
    let notice: String?
}

private enum DeskPreviewState: @unchecked Sendable {
    case loading
    case ready(DeskPreviewResult)
    case failed(DeskPreviewMeta?, String)
}

// MARK: - 读取与分类（全部在后台任务里执行）

private enum DeskPreviewIO {

    static let textByteLimit = 200 * 1024
    static let markdownByteLimit = 300 * 1024
    static let sourceByteLimit = 96 * 1024
    static let maxLines = 4000
    static let maxImageBytes = 60 * 1024 * 1024
    static let maxPDFBytes = 120 * 1024 * 1024
    static let maxImagePixel = 4096

    static let markdownExts: Set<String> = ["md", "markdown", "mdown", "mkd"]

    /// 这些类型里可能夹带脚本，绝不自动加载
    static let htmlExts: Set<String> = ["html", "htm", "xhtml", "xht", "shtml"]
    static let svgExts: Set<String> = ["svg"]
    static let pdfExts: Set<String> = ["pdf"]
    static let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp",
                                         "heic", "heif", "bmp", "ico", "tif", "tiff"]
    static let plainExts: Set<String> = ["txt", "text", "log", "csv", "tsv", "out", "nfo"]

    static let codeLangs: [String: String] = [
        "json": "JSON", "jsonc": "JSONC", "css": "CSS", "scss": "SCSS", "less": "LESS",
        "js": "JavaScript", "mjs": "JavaScript", "cjs": "JavaScript", "jsx": "JSX",
        "ts": "TypeScript", "tsx": "TSX", "swift": "Swift",
        "py": "Python", "pyw": "Python", "pyi": "Python",
        "sh": "Shell", "bash": "Bash", "zsh": "Zsh", "fish": "Fish",
        "yml": "YAML", "yaml": "YAML", "xml": "XML", "plist": "plist",
        "toml": "TOML", "ini": "INI", "conf": "Config", "cfg": "Config",
        "sql": "SQL", "graphql": "GraphQL", "proto": "Proto",
        "c": "C", "h": "C", "cpp": "C++", "cc": "C++", "cxx": "C++", "hpp": "C++",
        "m": "ObjC", "mm": "ObjC++", "java": "Java", "kt": "Kotlin", "kts": "Kotlin",
        "go": "Go", "rs": "Rust", "rb": "Ruby", "php": "PHP", "lua": "Lua",
        "r": "R", "dart": "Dart", "vue": "Vue", "svelte": "Svelte", "cs": "C#",
        "bat": "Batch", "cmd": "Batch", "ps1": "PowerShell", "vim": "VimL"
    ]

    /// 无扩展名但有固定含义的文件名
    static let filenameLangs: [String: String] = [
        "makefile": "Makefile", "dockerfile": "Dockerfile",
        "gemfile": "Ruby", "podfile": "Ruby", "rakefile": "Ruby",
        ".gitignore": "GitIgnore", ".env": "Env", ".npmrc": "npmrc"
    ]

    /// 写成源码看的脚本：只读不跑，界面上标「仅源码 · 未执行」
    static let scriptExts: Set<String> = ["js", "mjs", "cjs", "jsx", "ts", "tsx",
                                          "py", "pyw", "sh", "bash", "zsh", "fish",
                                          "rb", "php", "lua", "pl", "bat", "cmd", "ps1"]

    /// 明确是二进制、不做文本嗅探
    static let binaryExts: Set<String> = [
        "ipa", "zip", "gz", "tgz", "bz2", "xz", "tar", "7z", "rar", "dmg", "iso",
        "mp3", "m4a", "wav", "aac", "flac", "ogg", "mp4", "mov", "m4v", "avi", "mkv",
        "ttf", "otf", "woff", "woff2", "eot",
        "sqlite", "sqlite3", "db", "realm", "wasm", "dylib", "so", "a", "o", "class", "jar",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "epub",
        "psd", "sketch", "fig", "svgz", "bin", "dat", "p12", "mobileprovision"
    ]

    // MARK: 路径安全

    /// 用 ToolPath 解析 work/ 下的相对路径，并二次确认结果仍在 work/ 内、路径上没有符号链接
    static func safeURL(rel: String) -> URL? {
        guard !rel.isEmpty, rel.count <= 1024 else { return nil }
        guard !rel.hasPrefix("/"), !rel.contains("\\"), !rel.contains("\u{0}") else { return nil }
        guard !rel.unicodeScalars.contains(where: { $0.value < 32 }) else { return nil }

        let parts = rel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { return nil }
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }

        guard let toolURL = ToolPath("work/" + rel).url else { return nil }

        let fm = FileManager.default
        let root = ToolRunnerWorkRoot.url.standardizedFileURL.resolvingSymlinksInPath()
        var probe = root
        for part in parts {
            probe = probe.appendingPathComponent(part)
            if (try? fm.destinationOfSymbolicLink(atPath: probe.path)) != nil { return nil }
        }
        let resolved = toolURL.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard resolved.path.hasPrefix(rootPath) else { return nil }
        return resolved
    }

    // MARK: 主流程

    static func load(rel: String) -> DeskPreviewState {
        let clean = rel
        let name = clean.split(separator: "/").last.map(String.init) ?? clean
        let ext = (name as NSString).pathExtension.lowercased()
        let fallback = DeskPreviewMeta(rel: clean,
                                       name: name.isEmpty ? "未命名" : name,
                                       ext: ext, size: 0, modified: nil)

        guard let url = safeURL(rel: clean) else {
            return .failed(fallback, "路径无效或越出 work/ 目录，已拒绝预览。")
        }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return .failed(fallback, "文件不存在，可能已被移动或删除。")
        }
        if isDir.boolValue {
            return .failed(fallback, "这是文件夹，不是可以预览的文件。")
        }

        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey,
                                         .isRegularFileKey, .isSymbolicLinkKey]
        let vals = try? url.resourceValues(forKeys: keys)
        if vals?.isSymbolicLink == true {
            return .failed(fallback, "目标是符号链接，已拒绝预览。")
        }
        if vals?.isRegularFile == false {
            return .failed(fallback, "不是常规文件，无法预览。")
        }

        let size = vals?.fileSize ?? 0
        let meta = DeskPreviewMeta(rel: clean, name: fallback.name, ext: ext,
                                   size: size, modified: vals?.contentModificationDate)

        // 1. HTML / XHTML / SVG：可能执行脚本，只给确认页，不自动加载
        if htmlExts.contains(ext) || svgExts.contains(ext) {
            let isSvg = svgExts.contains(ext)
            let src = readText(url: url, limit: sourceByteLimit, totalSize: size)
            let gate = DeskPreviewGate(
                url: url,
                title: isSvg ? "加载 SVG 图像预览？" : "加载 HTML 网页预览？",
                note: isSvg
                    ? "SVG 可以内嵌脚本与外部资源，不会自动渲染。确认后才会在独立预览里加载，也可以先只看源码。"
                    : "网页可能执行脚本、请求网络并加载同目录资源，不会自动运行。确认后才会在独立预览里加载，也可以先只看源码。",
                source: src.binary ? nil : src.text,
                sourceTruncated: src.truncated,
                sourceLang: isSvg ? "xml" : "html")
            return .ready(DeskPreviewResult(meta: meta, body: .gate(gate), notice: nil))
        }

        // 2. PDF：给 WebView 原生渲染
        if pdfExts.contains(ext) {
            if size > maxPDFBytes {
                return .ready(DeskPreviewResult(
                    meta: meta,
                    body: .info(symbol: "doc.richtext.fill",
                                title: "PDF 过大",
                                message: "文件大小 \(WorkspaceFiles.sizeText(size))，超过 120 MB，已跳过预览以避免卡顿。",
                                warn: true),
                    notice: nil))
            }
            return .ready(DeskPreviewResult(meta: meta, body: .pdf(url), notice: nil))
        }

        // 3. 图片：后台解码 + 缩放成预览图
        if imageExts.contains(ext) {
            if size > maxImageBytes {
                return .ready(DeskPreviewResult(
                    meta: meta,
                    body: .info(symbol: "photo",
                                title: "图片过大",
                                message: "文件大小 \(WorkspaceFiles.sizeText(size))，超过 60 MB，已跳过预览以节省内存。",
                                warn: true),
                    notice: nil))
            }
            if let box = decodeImage(url: url, ext: ext) {
                return .ready(DeskPreviewResult(meta: meta, body: .image(box), notice: nil))
            }
            return .ready(DeskPreviewResult(
                meta: meta,
                body: .info(symbol: "exclamationmark.triangle",
                            title: "无法解码图片",
                            message: "格式可能不受支持，或文件已损坏。",
                            warn: true),
                notice: nil))
        }

        // 4. 文本 / 代码 / Markdown
        let isMarkdown = markdownExts.contains(ext)
        let isPlain = plainExts.contains(ext)
        let codeLang = codeLangs[ext] ?? filenameLangs[name.lowercased()]

        if !isMarkdown && !isPlain && codeLang == nil && binaryExts.contains(ext) {
            return .ready(DeskPreviewResult(
                meta: meta,
                body: .info(symbol: "shippingbox.fill",
                            title: "暂不支持预览",
                            message: "\(meta.kindLabel) 属于二进制内容，无法在这里显示。可以点「引用」把路径发到对话，或交给其他工具处理。",
                            warn: false),
                notice: nil))
        }

        let limit = isMarkdown ? markdownByteLimit : textByteLimit
        let read = readText(url: url, limit: limit, totalSize: size)

        if read.binary {
            return .ready(DeskPreviewResult(
                meta: meta,
                body: .info(symbol: "shippingbox.fill",
                            title: "暂不支持预览",
                            message: "内容看起来是二进制数据，无法按文本显示。可以点「引用」把路径发到对话，或交给其他工具处理。",
                            warn: false),
                notice: nil))
        }

        guard let text = read.text else {
            return .ready(DeskPreviewResult(
                meta: meta,
                body: .info(symbol: "exclamationmark.triangle",
                            title: "无法读取文本",
                            message: "读取失败，或内容不是 UTF-8 / GB18030 编码的文本。",
                            warn: true),
                notice: nil))
        }

        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .ready(DeskPreviewResult(
                meta: meta,
                body: .info(symbol: "doc",
                            title: "空文件",
                            message: "这个文件里还没有内容。",
                            warn: false),
                notice: nil))
        }

        let notice: String? = read.truncated
            ? "文件较大（\(WorkspaceFiles.sizeText(max(size, 1)))），只显示前面部分；完整内容请点「编辑」。"
            : nil

        if isMarkdown {
            return .ready(DeskPreviewResult(meta: meta, body: .markdown(text), notice: notice))
        }
        if isPlain {
            return .ready(DeskPreviewResult(meta: meta, body: .plain(text), notice: notice))
        }
        if ext == "json" || ext == "jsonc" {
            let pretty = PreviewKit.formatJSON(text) ?? text
            return .ready(DeskPreviewResult(meta: meta,
                                            body: .code(lang: "JSON", text: pretty, mayExecute: false),
                                            notice: notice))
        }
        if let lang = codeLang {
            return .ready(DeskPreviewResult(meta: meta,
                                            body: .code(lang: lang,
                                                        text: text,
                                                        mayExecute: scriptExts.contains(ext)),
                                            notice: notice))
        }
        // 未收录的扩展名：按纯文本显示
        return .ready(DeskPreviewResult(meta: meta, body: .plain(text), notice: notice))
    }

    // MARK: 文本读取

    private struct ReadResult {
        let text: String?
        let truncated: Bool
        let binary: Bool
    }

    private static func readText(url: URL, limit: Int, totalSize: Int) -> ReadResult {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ReadResult(text: nil, truncated: false, binary: false)
        }
        defer { try? handle.close() }

        let data: Data
        do {
            data = try handle.read(upToCount: max(1, limit)) ?? Data()
        } catch {
            return ReadResult(text: nil, truncated: false, binary: false)
        }

        let cutByBytes = totalSize > data.count
        if data.isEmpty {
            return ReadResult(text: "", truncated: false, binary: false)
        }
        if !hasUTF16BOM(data) && looksBinary(data) {
            return ReadResult(text: nil, truncated: cutByBytes, binary: true)
        }
        guard var text = decode(data, truncated: cutByBytes) else {
            return ReadResult(text: nil, truncated: cutByBytes, binary: false)
        }

        var truncated = cutByBytes
        let rows = text.components(separatedBy: "\n")
        if rows.count > maxLines {
            text = rows.prefix(maxLines).joined(separator: "\n")
            truncated = true
        }
        return ReadResult(text: text, truncated: truncated, binary: false)
    }

    private static func hasUTF16BOM(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        let a = data[data.startIndex]
        let b = data[data.startIndex + 1]
        return (a == 0xFF && b == 0xFE) || (a == 0xFE && b == 0xFF)
    }

    private static func looksBinary(_ data: Data) -> Bool {
        let sample = data.prefix(8192)
        guard !sample.isEmpty else { return false }
        if sample.contains(0) { return true }
        var control = 0
        for byte in sample where byte < 9 || (byte > 13 && byte < 32) {
            control += 1
        }
        return Double(control) / Double(sample.count) > 0.10
    }

    private static func decode(_ data: Data, truncated: Bool) -> String? {
        if hasUTF16BOM(data), let s = String(data: data, encoding: .utf16) {
            var x = s
            while x.hasSuffix("\u{FFFD}") { x.removeLast() }
            return x
        }
        if !truncated {
            if let s = String(data: data, encoding: .utf8) { return s }
            return decodeGB18030(data)
        }
        // 被截断：先按 UTF-8 宽容解码，末尾被切断的半个字符会变成替换符
        let lenient = String(decoding: data, as: UTF8.self)
        let bad = lenient.reduce(0) { $0 + ($1 == "\u{FFFD}" ? 1 : 0) }
        if bad == 0 { return lenient }
        if bad <= 2 {
            var s = lenient
            while s.hasSuffix("\u{FFFD}") { s.removeLast() }
            return s
        }
        // 大量替换符 → 多半不是 UTF-8，去掉可能的半个字符后按 GB18030 试一次
        if data.count > 8, let gb = decodeGB18030(Data(data.dropLast(4))) { return gb }
        var s = lenient
        while s.hasSuffix("\u{FFFD}") { s.removeLast() }
        return s
    }

    private static func decodeGB18030(_ data: Data) -> String? {
        let raw = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String(data: data, encoding: String.Encoding(rawValue: raw))
    }

    // MARK: 图片解码

    private static func decodeImage(url: URL, ext: String) -> DeskPreviewImageBox? {
        // 动图保留原始帧（ImageIO 缩略图只取第一帧）
        if ext == "gif" {
            if let img = UIImage(contentsOfFile: url.path) {
                let pixel = CGSize(width: img.size.width * img.scale,
                                   height: img.size.height * img.scale)
                return DeskPreviewImageBox(image: img, pixel: pixel)
            }
            return nil
        }

        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            var pixel = CGSize.zero
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
                let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
                if pw > 0, ph > 0 { pixel = CGSize(width: pw, height: ph) }
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxImagePixel
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                let img = UIImage(cgImage: cg)
                if pixel == .zero {
                    pixel = CGSize(width: cg.width, height: cg.height)
                }
                return DeskPreviewImageBox(image: img, pixel: pixel)
            }
        }

        if let img = UIImage(contentsOfFile: url.path) {
            let pixel = CGSize(width: img.size.width * img.scale,
                               height: img.size.height * img.scale)
            return DeskPreviewImageBox(image: img, pixel: pixel)
        }
        return nil
    }
}

// MARK: - 等宽代码 / 源码视图

private struct DeskPreviewCodeView: View {
    let lang: String
    let code: String
    let mayExecute: Bool

    private let numbered: String
    private let lineCount: Int
    private let selectable: Bool

    @State private var copied = false

    init(lang: String, code: String, mayExecute: Bool) {
        self.lang = lang
        self.mayExecute = mayExecute
        let normalized = code.replacingOccurrences(of: "\t", with: "    ")
        self.code = normalized
        let rows = normalized.components(separatedBy: "\n")
        self.lineCount = rows.count
        self.numbered = rows.indices.map { String($0 + 1) }.joined(separator: "\n")
        self.selectable = normalized.utf16.count <= 90_000
    }

    private var monoFont: Font {
        .system(size: 12, weight: .regular, design: .monospaced)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ScrollView([.vertical, .horizontal], showsIndicators: true) {
                HStack(alignment: .top, spacing: 0) {
                    gutter
                    codeBody
                }
                .padding(.vertical, 10)
            }
            .background(DeskPreviewPalette.canvas)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DeskPreviewPalette.canvas)
    }

    // MARK: 顶部小条

    private var toolbar: some View {
        ZStack(alignment: .trailing) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    langChip
                    lineText
                    if mayExecute { inertChip }
                }
                HStack(spacing: 6) {
                    langChip
                    lineText
                }
                langChip
            }
            .padding(.trailing, 62)
            .frame(maxWidth: .infinity, alignment: .leading)

            copyButton
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(DeskPreviewPalette.bar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DeskPreviewPalette.hairline).frame(height: 0.6)
        }
    }

    private var langChip: some View {
        Text(lang.isEmpty ? "文本" : lang)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(DeskPreviewPalette.subtext)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(DeskPreviewPalette.chip, in: Capsule())
    }

    private var lineText: some View {
        Text("\(lineCount) 行")
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(DeskPreviewPalette.subtext)
            .lineLimit(1)
    }

    private var inertChip: some View {
        HStack(spacing: 3) {
            Image(systemName: "lock.fill")
                .font(.system(size: 8, weight: .bold))
            Text("仅源码 · 未执行")
                .font(.system(size: 9.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(DeskPreviewPalette.subtext)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(DeskPreviewPalette.chip, in: Capsule())
    }

    private var copyButton: some View {
        Button(action: copy) {
            HStack(spacing: 3) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9.5, weight: .bold))
                Text(copied ? "已复制" : "复制")
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(copied ? Color.green : DeskPreviewPalette.subtext)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(DeskPreviewPalette.chip, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "已复制内容" : "复制内容")
    }

    private func copy() {
        UIPasteboard.general.string = code
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            copied = false
        }
    }

    // MARK: 行号 + 代码

    private var gutter: some View {
        Text(numbered)
            .font(monoFont)
            .lineSpacing(3)
            .foregroundStyle(DeskPreviewPalette.gutter)
            .multilineTextAlignment(.trailing)
            .fixedSize()
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(DeskPreviewPalette.hairline)
                    .frame(width: 0.6)
            }
    }

    private var styledCodeText: some View {
        Text(code)
            .font(monoFont)
            .lineSpacing(3)
            .foregroundStyle(DeskPreviewPalette.text)
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var codeBody: some View {
        if selectable {
            styledCodeText
                .textSelection(.enabled)
                .padding(.leading, 10)
                .padding(.trailing, 20)
        } else {
            styledCodeText
                .padding(.leading, 10)
                .padding(.trailing, 20)
        }
    }
}

// MARK: - HTML / SVG 加载确认页

private struct DeskPreviewGateView: View {
    let gate: DeskPreviewGate
    let onConfirm: () -> Void

    @State private var showSource = false

    var body: some View {
        Group {
            if showSource, let src = gate.source {
                sourceMode(src)
            } else {
                ScrollView {
                    card.frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(DeskPreviewPalette.warn.opacity(0.14))
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(DeskPreviewPalette.warn)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    Text(gate.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DeskPreviewPalette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("未加载 · 等待确认")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(DeskPreviewPalette.warn)
                }
                Spacer(minLength: 0)
            }

            Text(gate.note)
                .font(.system(size: 11.5))
                .foregroundStyle(DeskPreviewPalette.subtext)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            Button(action: onConfirm) {
                HStack(spacing: 6) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("确认加载预览")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(LumoTheme.solidGradient,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(DeskPreviewPressStyle())
            .accessibilityLabel("确认加载预览，允许执行脚本并加载资源")

            if gate.source != nil {
                Button {
                    showSource = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("只看源码（不执行）")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(DeskPreviewPalette.text)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(DeskPreviewPalette.chip,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(DeskPreviewPressStyle())
                .accessibilityLabel("只查看源码，不加载页面")
            }

            if gate.source != nil && gate.sourceTruncated {
                Text("源码较大，只读取了前面一部分用于查看。")
                    .font(.system(size: 10))
                    .foregroundStyle(DeskPreviewPalette.subtext)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(DeskPreviewPalette.card,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(DeskPreviewPalette.hairline, lineWidth: 0.6)
        }
        .padding(14)
        .frame(maxWidth: 440)
    }

    private func sourceMode(_ src: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "eye")
                    .font(.system(size: 10, weight: .semibold))
                Text("源码模式 · 不会执行脚本")
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    showSource = false
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9, weight: .bold))
                        Text("返回")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(LumoTheme.violet)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(DeskPreviewPalette.chip, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回加载确认")
            }
            .foregroundStyle(DeskPreviewPalette.subtext)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(DeskPreviewPalette.bar)
            .overlay(alignment: .bottom) {
                Rectangle().fill(DeskPreviewPalette.hairline).frame(height: 0.6)
            }

            DeskPreviewCodeView(lang: gate.sourceLang, code: src, mayExecute: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - 状态说明（空文件 / 二进制 / 过大 / 失败）

private struct DeskPreviewMessageView: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    let footnote: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 9) {
                ZStack {
                    Circle().fill(tint.opacity(0.14))
                    Image(systemName: symbol)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 46, height: 46)

                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(DeskPreviewPalette.text)
                    .multilineTextAlignment(.center)

                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DeskPreviewPalette.subtext)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                if let footnote, !footnote.isEmpty {
                    Text(footnote)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(DeskPreviewPalette.subtext)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(DeskPreviewPalette.chip, in: Capsule())
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 可缩放图片（UIScrollView：捏合缩放 + 双击放大/还原）

private struct DeskPreviewZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> DeskPreviewZoomScrollView {
        let view = DeskPreviewZoomScrollView()
        view.setImage(image)
        return view
    }

    func updateUIView(_ uiView: DeskPreviewZoomScrollView, context: Context) {
        uiView.setImage(image)
    }
}

private final class DeskPreviewZoomScrollView: UIScrollView, UIScrollViewDelegate {

    let imageView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        bouncesZoom = true
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self,
                                               action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        imageView.addGestureRecognizer(doubleTap)
    }

    func setImage(_ image: UIImage) {
        guard imageView.image !== image else { return }
        imageView.image = image
        if zoomScale != minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: false)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bw = bounds.width
        let bh = bounds.height
        guard bw > 1, bh > 1,
              let image = imageView.image,
              image.size.width > 0, image.size.height > 0 else { return }

        if abs(zoomScale - minimumZoomScale) < 0.01 {
            let scale = min(bw / image.size.width, bh / image.size.height)
            let size = CGSize(width: max(1, image.size.width * scale),
                              height: max(1, image.size.height * scale))
            if imageView.frame.size != size || imageView.frame.origin != .zero {
                imageView.frame = CGRect(origin: .zero, size: size)
            }
            if contentSize != size {
                contentSize = size
            }
        }
        centerImage()
    }

    private func centerImage() {
        let bw = bounds.width
        let bh = bounds.height
        let cw = contentSize.width
        let ch = contentSize.height
        let offsetX = max((bw - cw) * 0.5, 0)
        let offsetY = max((bh - ch) * 0.5, 0)
        imageView.center = CGPoint(x: cw * 0.5 + offsetX, y: ch * 0.5 + offsetY)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let target = max(minimumZoomScale + 0.5, maximumZoomScale * 0.5)
        let w = bounds.width / target
        let h = bounds.height / target
        let point = gesture.location(in: imageView)
        let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
            .intersection(imageView.bounds)
        guard !rect.isNull, rect.width > 1, rect.height > 1 else { return }
        zoom(to: rect, animated: true)
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImage()
    }
}

// MARK: - 按钮按压反馈

private struct DeskPreviewPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.84 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
