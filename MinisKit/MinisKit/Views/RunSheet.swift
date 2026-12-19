import SwiftUI

/// sheet(item:) 用的包装
struct RunTarget: Identifiable {
    let url: URL
    let rel: String
    var id: String { url.path }
}

/// 运行工作区文件。
///
/// 按扩展名真实接入运行时：
/// - `.py` 走 `PythonSession`（持续会话）：实时输出、随时输入、可中断；
/// - `.js` 走 JavaScriptCore（argv / stdin / readline / console），不可中断；
/// - `.sh` 走内置 bash（安全转义的位置参数 + stdin 重定向），不可中断、不能交互；
/// - `.html` / `.css` / `.md` 不是脚本：直接显示 WebKit 真实预览，而不是谎报「已运行」。
///
/// 参数与标准输入按文件（`relPath`）保存在 `ScriptRunOptionsStore`，换文件不串；
/// Python 的排队输入由 `ScriptInputBroker` 管归属，脚本结束即丢弃剩余输入。
@MainActor
struct RunSheet: View {
    let file: URL
    let relPath: String
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var session = PythonSession.shared
    @ObservedObject private var options = ScriptRunOptionsStore.shared

    @State private var output = ""          // 非 py 的输出
    @State private var running = false
    @State private var finished = false
    @State private var notice = ""
    @State private var started = false
    @State private var showOptions = false
    @State private var previewLoading = true

    private var ext: String { file.pathExtension.lowercased() }
    private var kind: ScriptRuntimeKind { ScriptRuntimeKind(fileName: file.lastPathComponent) }
    private var isPy: Bool { kind == .python }
    private var fileKey: String { "work:\(relPath)" }
    private var opts: ScriptRunOptions { options.options(for: fileKey) }
    private var fileName: String { file.lastPathComponent }

    /// 文件内容（预览 / 检测输入用）
    private var source: String {
        (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }
    private var needsInput: Bool {
        let s = source
        return s.contains("input(") || s.contains("sys.stdin")
    }

    private var busy: Bool { isPy ? session.isActive : running }

    private var statusText: String {
        if isPy {
            switch session.phase {
            case .idle:         return "待运行"
            case .booting:      return "加载中"
            case .ready:        return "就绪"
            case .running:      return "运行中"
            case .waitingInput: return "等待输入"
            case .stopped:      return "已中断"
            case .failed:       return "失败"
            }
        }
        if kind.isPreviewable { return "预览" }
        if running { return kind.supportsInterrupt ? "运行中" : "运行中（不可中断）" }
        return finished ? "完成" : "待运行"
    }

    private var statusColor: Color {
        if isPy {
            switch session.phase {
            case .running:      return .orange
            case .waitingInput: return .blue
            case .ready:        return .green
            case .booting:      return .yellow
            case .failed:       return .red
            case .stopped:      return .secondary
            case .idle:         return .secondary.opacity(0.4)
            }
        }
        if kind.isPreviewable { return .blue }
        return running ? .orange : (finished ? .green : .secondary.opacity(0.4))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                mainArea

                if !notice.isEmpty {
                    Text(notice)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.top, 6)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if isPy {
                    PythonSessionInputBar(
                        session: session,
                        idleHint: needsInput
                            ? "预排队：脚本到 input() 时自动喂进去；结束没读掉的行会被丢弃"
                            : "没检测到 input()，也可以先打字排队（只作用于本次运行）"
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                }

                bottomBar
            }
            .navigationTitle(fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 5) {
                        Circle().fill(statusColor).frame(width: 6, height: 6)
                        Text(statusText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if kind.isRunnable {
                            Button {
                                showOptions = true
                            } label: {
                                Label("运行设置（参数 / stdin）", systemImage: "slider.horizontal.3")
                            }
                        }
                        if isPy {
                            Button {
                                session.clearOutput()
                            } label: { Label("清空输出", systemImage: "eraser") }
                            Button {
                                session.reset()
                            } label: { Label("重启解释器", systemImage: "arrow.triangle.2.circlepath") }
                        }
                        if kind.isRunnable {
                            Button {
                                Task { await run() }
                            } label: { Label("重新运行", systemImage: "arrow.clockwise") }
                        }
                        if kind == .html {
                            Button {
                                BrowserBus.shared.openFile(file)
                                notice = "已在内置浏览器打开 \(fileName)"
                            } label: { Label("在内置浏览器打开", systemImage: "safari") }
                        }
                        Button {
                            UIPasteboard.general.string = isPy ? session.fullOutput : output
                        } label: { Label("复制输出", systemImage: "doc.on.doc") }
                            .disabled(isPy ? session.fullOutput.isEmpty : output.isEmpty)
                        Divider()
                        Button("完成") { dismiss() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showOptions) {
                ScriptRunOptionsSheet(fileKey: fileKey,
                                      title: "运行设置 · \(fileName)",
                                      kind: kind)
            }
            .onAppear {
                if isPy { session.prewarm() }
            }
            .task {
                guard !started else { return }
                started = true
                if isPy {
                    // 已经有脚本在跑：直接看它的实时输出，别抢解释器
                    if session.isActive { return }
                    await runPy()
                } else if kind.isRunnable {
                    await run()
                }
            }
        }
    }

    // MARK: 主区域

    @ViewBuilder
    private var mainArea: some View {
        if isPy {
            PythonSessionOutput(
                session: session,
                placeholder: "点右下角「运行」开始。\n脚本里的 input() 会在下面等你输入，也可以先打字排队。"
            )
        } else if kind.isPreviewable {
            previewArea
        } else {
            darkOutput
        }
    }

    private var previewArea: some View {
        ZStack {
            if let src = previewSource {
                WebView(source: src, loading: $previewLoading)
                if previewLoading {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("正在渲染预览…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .background(.ultraThinMaterial,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.orange)
                    Text("无法读取 \(fileName)")
                        .font(.system(size: 13, weight: .semibold))
                    Text("文件可能已被删除，或编码不是 UTF-8。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// HTML 直接打开本地文件（相对路径资源可加载）；CSS 套到示例页；Markdown 走 PreviewKit
    private var previewSource: WebView.Source? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        switch kind {
        case .html:
            return .file(file)
        case .css:
            return .html(ScriptPreviewHTML.cssDemo(css: source, name: fileName))
        case .markdown:
            return PreviewKit.source(for: relPath, text: source)
        default:
            return nil
        }
    }

    private var darkOutput: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(output.isEmpty ? "点右下角「运行」开始" : output)
                        .font(.system(size: 12, design: .monospaced))
                        .lineSpacing(3)
                        .foregroundStyle(Color(red: 0.84, green: 0.88, blue: 0.92))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 20)
                    Color.clear.frame(height: 1).id("end")
                }
            }
            .background(Color(red: 0.055, green: 0.063, blue: 0.086))
            .onChange(of: output) { _, _ in
                withAnimation { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    // MARK: 底部：参数 + 运行 / 停止

    private var bottomBar: some View {
        VStack(spacing: 6) {
            if kind.isRunnable {
                HStack(spacing: 10) {
                    Button {
                        showOptions = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 15))
                            .foregroundStyle(opts.isDefault ? Color.secondary : Color.accentColor)
                            .frame(width: 40, height: 36)
                            .background(Color(.secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("运行设置")
                    .accessibilityHint("按文件保存参数与标准输入")

                    HStack(spacing: 6) {
                        Image(systemName: "text.append")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField(kind == .python ? "参数，如 --count 3 \"hello world\""
                                                  : "命令行参数，如 a \"b c\"",
                                  text: Binding(get: { opts.argsText },
                                                set: { options.setArgsText($0, for: fileKey) }))
                            .font(.system(size: 12, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 10))

                    runButton
                }

                argLine
            } else if kind == .html {
                Button {
                    BrowserBus.shared.openFile(file)
                    notice = "已在内置浏览器打开 \(fileName)"
                } label: {
                    Label("在内置浏览器打开", systemImage: "safari")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 14)
            } else {
                Text("\(kind.label) 不是脚本，这里只做真实预览；需要运行请用 .py / .js / .sh。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.bar)
    }

    @ViewBuilder
    private var runButton: some View {
        if isPy && busy {
            // 中断：丢弃解释器所在的 WebView（死循环也停得掉）
            Button {
                session.stop()
                notice = "已中断，解释器已丢弃（下次运行会重新加载）"
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 36)
                    .background(Color.red.opacity(0.85),
                                in: RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityLabel("停止")
        } else if running {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("不可中断")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .frame(height: 36)
        } else {
            Button {
                Task { await run() }
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 36)
                    .background(Color.accentColor,
                                in: RoundedRectangle(cornerRadius: 10))
            }
            .disabled(busy)
            .accessibilityLabel("运行")
        }
    }

    /// 参数解析 + stdin 概览的一行反馈
    private var argLine: some View {
        HStack(alignment: .top, spacing: 6) {
            ScriptArgPreview(argsText: opts.argsText)
            Spacer(minLength: 0)
            if !opts.stdin.isEmpty {
                Text("stdin \(stdinLineCount) 行")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
    }

    private var stdinLineCount: Int {
        let t = opts.stdin
        if t.isEmpty { return 0 }
        var body = t.replacingOccurrences(of: "\r\n", with: "\n")
        if body.hasSuffix("\n") { body.removeLast() }
        return body.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    // MARK: 运行

    private func run() async {
        if isPy {
            await runPy()
            return
        }
        guard kind.isRunnable else {
            if kind.isPreviewable { notice = "\(kind.label) 不是脚本，只做预览" }
            return
        }
        guard let code = try? String(contentsOf: file, encoding: .utf8) else {
            output = "error: 无法读取 \(fileName)（文件可能已被删除或不是 UTF-8）"
            return
        }
        guard let argv = parsedArgs() else { return }
        notice = ""
        running = true
        finished = false
        output = kind == .javascript
            ? "运行中…（JS 同步执行，不可中断，结束后一次性返回输出）"
            : "运行中…（washm 不支持中断与交互输入）"

        let out: String
        switch kind {
        case .javascript:
            out = await ScriptStore.shared.runJS(code: code, name: fileName,
                                                 args: argv, stdin: opts.stdin)
        case .shell:
            out = await ScriptStore.shared.runShell(code: code, name: fileName,
                                                    args: argv, stdin: opts.stdin)
        default:
            out = "error: 不支持的运行类型 .\(ext)"
        }

        output = out.isEmpty ? "（无输出）" : out
        running = false
        finished = true
    }

    /// Python 文件：交给持续会话跑。输出走 `session.tail`，这里只管排队输入的归属。
    private func runPy() async {
        guard let code = try? String(contentsOf: file, encoding: .utf8) else {
            notice = "无法读取 \(fileName)"
            return
        }
        if session.isActive {
            notice = "另一个脚本还在运行（\(session.scriptName)），先点停止。"
            return
        }
        guard let argv = parsedArgs() else { return }
        notice = ""
        let dropped = ScriptInputBroker.shared.prepare(owner: fileKey, stdin: opts.stdin)
        if dropped > 0 { notice = "已丢弃上一个脚本残留的 \(dropped) 行排队输入" }
        let res = await session.run(code: code,
                                    name: fileName,
                                    argv: [fileName] + argv,
                                    timeout: 0)
        let leftover = ScriptInputBroker.shared.finish(owner: fileKey)
        if res.hasPrefix("error: ") { notice = res }
        if leftover > 0 {
            notice = (notice.isEmpty ? "" : notice + "；") + "脚本结束，丢弃了 \(leftover) 行没被读掉的排队输入"
        }
    }

    private func parsedArgs() -> [String]? {
        do {
            return try ScriptArgs.tokenize(opts.argsText)
        } catch {
            notice = "参数无法解析：\(error.localizedDescription)。改好后再运行。"
            return nil
        }
    }
}
