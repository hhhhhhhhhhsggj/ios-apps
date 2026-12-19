import SwiftUI
import UIKit

/// 脚本文件夹：Documents/scripts/ 下的 .py .js .sh .html .css
///
/// 运行按文件类型真实接入：
/// - `.py` 走 `PythonSession` 持续会话：实时输出、随时输入、可中断；
/// - `.js` 走 JavaScriptCore（注入 argv / stdin / readline / console），不可中断；
/// - `.sh` 走内置 bash（位置参数 + stdin 重定向），不可中断、不能交互；
/// - `.html` / `.css` 不是脚本，用「预览」真实渲染（CSS 套在示例页上看效果）。
///
/// 参数与标准输入按脚本名分别保存（`ScriptRunOptionsStore`），
/// 排队输入由 `ScriptInputBroker` 记录归属，脚本结束即清，不会串到下一个脚本。
@MainActor
struct ScriptsView: View {
    @ObservedObject private var store = ScriptStore.shared
    @ObservedObject private var session = PythonSession.shared
    @ObservedObject private var options = ScriptRunOptionsStore.shared

    @State private var selected: String?
    @State private var code = ""
    @State private var output = ""          // 非 py 的输出
    @State private var notice = ""          // 提示 / 参数错误 / 残留输入提示
    @State private var running = false      // js / sh 正在跑
    @State private var newName = ""
    @State private var showNew = false
    @State private var showOptions = false
    @State private var showPreview = false
    @State private var previewSource: WebView.Source = .html("")

    private var name: String { selected ?? "" }
    private var fileKey: String { "script:\(name)" }
    private var kind: ScriptRuntimeKind { ScriptRuntimeKind(fileName: name) }
    private var isPy: Bool { kind == .python }
    private var opts: ScriptRunOptions { options.options(for: fileKey) }

    /// py：会话在跑；js / sh：本地 running 标记
    private var busy: Bool { isPy ? session.isActive : running }
    private var canInterrupt: Bool { busy && kind.supportsInterrupt }

    var body: some View {
        HStack(spacing: 0) {
            sidebar

            VStack(spacing: 0) {
                header
                Divider()
                TextEditor(text: $code)
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .disabled(selected == nil)
                    .onChange(of: code) { _, c in
                        if let n = selected, store.read(n) != c { store.write(n, c) }
                    }
                Divider()
                outputArea
            }
        }
        .navigationTitle("脚本")
        .onAppear {
            store.reload()
            if isPy { session.prewarm() }
        }
        .sheet(isPresented: $showOptions) {
            ScriptRunOptionsSheet(fileKey: fileKey,
                                  title: "运行设置 · \(name)",
                                  kind: kind)
        }
        .sheet(isPresented: $showPreview) {
            PreviewSheet(source: previewSource, title: name)
        }
    }

    // MARK: 左侧列表

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(store.scripts, id: \.self, selection: $selected) { n in
                Label(n, systemImage: icon(n)).tag(n)
            }
            .onChange(of: selected) { _, n in
                output = ""
                notice = ""
                if let n = n {
                    code = store.read(n)
                    if ScriptRuntimeKind(fileName: n) == .python { session.prewarm() }
                }
            }
            HStack(spacing: 8) {
                TextField("新脚本名.py", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button {
                    createScript()
                } label: { Image(systemName: "plus.circle.fill") }
                .accessibilityLabel("新建脚本")
            }
            .padding(10)
        }
        .frame(width: 190)
        .background(Color(.secondarySystemBackground))
    }

    // MARK: 右侧头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(selected ?? "选择或新建脚本")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    if selected != nil {
                        Text(kind.runtimeName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if selected != nil {
                    Button {
                        showOptions = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 34, height: 32)
                            .background(Color(.secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 9))
                    }
                    .accessibilityLabel("运行设置")
                    .accessibilityHint("按文件保存命令行参数与标准输入")

                    if kind.isPreviewable {
                        Button {
                            openPreview()
                        } label: {
                            Label("预览", systemImage: "eye.fill")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    if canInterrupt {
                        Button {
                            session.stop()
                            notice = "已中断，解释器已丢弃（下次运行会重新加载）"
                        } label: {
                            Label("停止", systemImage: "stop.fill")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else if busy {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(kind.supportsInterrupt ? "运行中" : "运行中（不可中断）")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if kind.isRunnable {
                        Button {
                            Task { await run() }
                        } label: {
                            Label("运行", systemImage: "play.fill")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy)
                    }
                }
            }
            if selected != nil && kind.isRunnable {
                optionsSummary
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var optionsSummary: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "text.append")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                ScriptArgPreview(argsText: opts.argsText)
            }
            if !opts.stdin.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text("stdin：\(stdinLineCount) 行（仅本次运行，脚本结束即丢弃）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            if !notice.isEmpty {
                Text(notice)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var stdinLineCount: Int {
        let t = opts.stdin
        if t.isEmpty { return 0 }
        var body = t.replacingOccurrences(of: "\r\n", with: "\n")
        if body.hasSuffix("\n") { body.removeLast() }
        return body.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    // MARK: 输出区

    @ViewBuilder
    private var outputArea: some View {
        if isPy {
            PythonSessionOutput(session: session,
                                placeholder: "输出会实时显示在这里。\n脚本里的 input() 可以在下面的输入条里随时回答，也可以先在「运行设置」排好。")
                .frame(height: 160)
            PythonSessionInputBar(session: session,
                                  idleHint: "输入会喂给当前脚本；脚本结束没读掉的行会被丢弃")
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground))
        } else if kind.isPreviewable {
            VStack(spacing: 10) {
                Image(systemName: kind == .css ? "paintbrush.fill" : "globe")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                Text("\(kind.label) 不是脚本，不能运行")
                    .font(.system(size: 13, weight: .semibold))
                Text(kind == .css
                     ? "点「预览」把这份样式套到示例页上看真实渲染效果。"
                     : "点「预览」用 WebKit 打开这个页面（相对路径的 css / js 会一起加载）。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                Button {
                    openPreview()
                } label: {
                    Label("打开预览", systemImage: "eye.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: 160)
            .background(Color(.secondarySystemBackground))
        } else if kind == .unknown && selected != nil {
            Text("不支持的文件类型，既不运行也不能预览。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: 160)
                .background(Color(.secondarySystemBackground))
        } else {
            ScrollView {
                Text(output.isEmpty ? outputPlaceholder : output)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(output.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .textSelection(.enabled)
            }
            .frame(height: 160)
            .background(Color(.secondarySystemBackground))
            .overlay(alignment: .topTrailing) {
                if !output.isEmpty {
                    Button {
                        UIPasteboard.general.string = output
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                            .padding(7)
                    }
                    .accessibilityLabel("复制输出")
                }
            }
        }
    }

    private var outputPlaceholder: String {
        "输出会显示在这里。点右上角「运行」执行 \(name)。"
    }

    // MARK: 操作

    private func createScript() {
        let raw = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let n = raw.contains(".") ? raw : raw + ".py"
        let seed: String
        switch ScriptRuntimeKind(fileName: n) {
        case .python: seed = "print('hello')\n"
        case .javascript: seed = "console.log('hello', argv);\n"
        case .shell: seed = "echo \"hello $*\"\n"
        case .html: seed = "<!doctype html>\n<html><body><h1>hello</h1></body></html>\n"
        case .css: seed = "body { font-family: -apple-system; padding: 24px; }\n"
        default: seed = ""
        }
        store.write(n, seed)
        selected = n
        code = store.read(n)
        newName = ""
        notice = ""
        output = ""
    }

    private func openPreview() {
        guard let src = store.previewSource(for: name) else {
            notice = "无法预览 \(name)：文件不存在或类型不支持"
            return
        }
        previewSource = src
        showPreview = true
    }

    private func run() async {
        guard let n = selected else { return }
        notice = ""
        guard FileManager.default.fileExists(atPath: store.url(n).path) else {
            output = ""
            notice = "找不到脚本文件 \(n)"
            return
        }

        // 参数解析：解析不了就直接报，不带着半截参数去跑
        let args: [String]
        do {
            args = try ScriptArgs.tokenize(opts.argsText)
        } catch {
            output = ""
            notice = "参数无法解析：\(error.localizedDescription)。改好后再运行。"
            return
        }

        let k = ScriptRuntimeKind(fileName: n)
        switch k {
        case .python:
            guard !session.isActive else {
                notice = "已有脚本在运行（\(session.scriptName)），先停止它。"
                return
            }
            let key = "script:\(n)"
            let dropped = ScriptInputBroker.shared.prepare(owner: key, stdin: opts.stdin)
            if dropped > 0 { notice = "已丢弃上一个脚本残留的 \(dropped) 行排队输入" }
            output = ""
            let src = code.isEmpty ? store.read(n) : code
            let res = await session.run(code: src, name: n, argv: [n] + args, timeout: 0)
            let leftover = ScriptInputBroker.shared.finish(owner: key)
            if res.hasPrefix("error: ") { notice = res }
            if leftover > 0 {
                notice = (notice.isEmpty ? "" : notice + "；") + "脚本结束，丢弃了 \(leftover) 行没被读掉的排队输入"
            }

        case .javascript:
            running = true
            output = "运行中…（JS 不可中断，结束后一次性返回输出）"
            let src = code.isEmpty ? store.read(n) : code
            let out = await store.runJS(code: src, name: n, args: args, stdin: opts.stdin)
            running = false
            output = out

        case .shell:
            running = true
            output = "运行中…（sh 不可中断、不能交互输入）"
            let src = code.isEmpty ? store.read(n) : code
            let out = await store.runShell(code: src, name: n, args: args, stdin: opts.stdin)
            running = false
            output = out

        case .html, .css, .markdown:
            notice = "\(k.label) 不是脚本，请用「预览」查看"
        case .unknown:
            notice = "不支持的文件类型：.\((n as NSString).pathExtension)"
        }
    }

    private func icon(_ n: String) -> String {
        switch (n as NSString).pathExtension.lowercased() {
        case "py": return "chevron.left.forwardslash.chevron.right"
        case "js", "mjs": return "curlybraces"
        case "css": return "paintbrush"
        case "sh", "bash": return "terminal"
        default: return "globe"
        }
    }
}
