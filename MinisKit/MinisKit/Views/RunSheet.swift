import SwiftUI

/// sheet(item:) 用的包装
struct RunTarget: Identifiable {
    let url: URL
    let rel: String
    var id: String { url.path }
}

/// 运行工作区文件。
///
/// `.py` 走 `PythonSession`（持续会话）：实时输出、随时输入、可中断长驻/死循环；
/// `.js` `.sh` 等保持原来的一次性执行。
@MainActor
struct RunSheet: View {
    let file: URL
    let relPath: String
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var session = PythonSession.shared

    @State private var output = ""          // 非 py 的输出
    @State private var args = ""
    @State private var stdin = ""
    @State private var showStdin = false
    @State private var running = false
    @State private var finished = false
    @State private var notice = ""
    @State private var started = false

    private var ext: String { file.pathExtension.lowercased() }
    private var isPy: Bool { ext == "py" }

    /// 程序里是否有 input()，有的话提示可以预排队
    private var source: String {
        (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }
    private var needsInput: Bool {
        source.contains("input(") || source.contains("sys.stdin")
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
        return running ? "运行中" : (finished ? "完成" : "待运行")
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
        return running ? .orange : (finished ? .green : .secondary.opacity(0.4))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 输出区
                if isPy {
                    PythonSessionOutput(
                        session: session,
                        placeholder: "点右下角「运行」开始。\n脚本里的 input() 会在下面等你输入，也可以先打字排队。"
                    )
                } else {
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

                if !notice.isEmpty {
                    Text(notice)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.top, 6)
                }

                // Python 输入条：随时可打字，脚本没在等输入时自动排队
                if isPy {
                    PythonSessionInputBar(
                        session: session,
                        idleHint: needsInput
                            ? "预排队：脚本到 input() 时自动喂进去"
                            : "没检测到 input()，但也可以先打字排队"
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                }

                // 参数 + 运行 / 停止
                HStack(spacing: 10) {
                    if isPy {
                        Button {
                            showStdin = true
                        } label: {
                            Image(systemName: stdin.isEmpty ? "keyboard" : "keyboard.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(stdin.isEmpty
                                                 ? Color.secondary
                                                 : Color.accentColor)
                                .frame(width: 40, height: 36)
                                .background(Color(.secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "text.append")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField(ext == "py" ? "参数，如 1+2*3" : "命令行参数",
                                  text: $args)
                            .font(.system(size: 12, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 10))

                    if busy {
                        // 中断：丢弃解释器所在的 WebView（死循环也停得掉）
                        Button {
                            session.stop()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 36)
                                .background(Color.red.opacity(0.85),
                                            in: RoundedRectangle(cornerRadius: 10))
                        }
                        .accessibilityLabel("停止")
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
                        .disabled(ext == "html" || ext == "css" || ext == "md")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .background(.bar)
            }
            .navigationTitle(file.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                        Text(statusText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if isPy {
                            Button {
                                showStdin = true
                            } label: {
                                Label("预设输入（排队）", systemImage: "keyboard")
                            }
                            Button {
                                session.clearOutput()
                            } label: {
                                Label("清空输出", systemImage: "eraser")
                            }
                            Button {
                                session.reset()
                            } label: {
                                Label("重启解释器", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                        Button {
                            UIPasteboard.general.string = isPy ? session.fullOutput : output
                        } label: {
                            Label("复制输出", systemImage: "doc.on.doc")
                        }
                        Button {
                            Task { await run() }
                        } label: {
                            Label("重新运行", systemImage: "arrow.clockwise")
                        }
                        Divider()
                        Button("完成") { dismiss() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showStdin) {
                stdinSheet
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
                } else {
                    await run()
                }
            }
        }
    }

    private var stdinSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text("按行排进 input() 的输入队列：脚本要一行给一行，给完了会在输入条等你继续打。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                TextEditor(text: $stdin)
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(6)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25))
                    }
                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("预设输入（排队）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showStdin = false }
                        .fontWeight(.medium)
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: 运行

    private func run() async {
        if isPy {
            await runPy()
            return
        }
        guard let code = try? String(contentsOf: file, encoding: .utf8) else {
            output = "无法读取 \(file.lastPathComponent)"
            return
        }
        running = true
        finished = false
        output = "运行中…"

        let argv = args.split(separator: " ").map(String.init)
        var out = ""

        switch ext {
        case "js":
            let payload: [String: Any] = ["code": code]
            let json = (try? JSONSerialization.data(withJSONObject: payload))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            out = await ToolRunner.shared.run(name: "js_eval", arguments: json)

        case "sh":
            out = await Console.shared.exec("sh \(relPath)")

        case "html", "css", "md":
            out = "这类文件请用「预览」查看效果，不是脚本。"

        default:
            out = "不支持直接运行 .\(ext) 文件"
        }

        output = out.isEmpty ? "(无输出)" : out
        running = false
        finished = true
    }

    /// Python 文件：交给持续会话跑。输出走 `session.tail`，这里只负责把预设输入排进队列。
    private func runPy() async {
        guard let code = try? String(contentsOf: file, encoding: .utf8) else {
            notice = "无法读取 \(file.lastPathComponent)"
            return
        }
        if session.isActive {
            notice = "另一个脚本还在运行（\(session.scriptName)），先点停止。"
            return
        }
        notice = ""
        if !stdin.isEmpty { session.enqueuePrefill(stdin) }
        let argv = args.split(separator: " ").map(String.init)
        let res = await session.run(code: code,
                                    name: file.lastPathComponent,
                                    argv: argv,
                                    timeout: 0)
        if res.hasPrefix("error: ") { notice = res }
    }
}
