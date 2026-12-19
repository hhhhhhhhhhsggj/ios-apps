import SwiftUI

/// 脚本文件夹：Documents/scripts/ 下的 .py .js .sh .html
///
/// `.py` 走 `PythonSession` 持续会话：实时输出、随时输入、可中断；
/// 其它类型保持原来的一次性执行。
@MainActor
struct ScriptsView: View {
    @ObservedObject private var store = ScriptStore.shared
    @ObservedObject private var session = PythonSession.shared

    @State private var selected: String?
    @State private var code = ""
    @State private var output = ""          // 非 py 的输出
    @State private var running = false
    @State private var newName = ""
    @State private var showNew = false
    @State private var runArgs = ""
    @State private var runStdin = ""
    @State private var showOpts = false

    private var isPy: Bool {
        (selected ?? "").lowercased().hasSuffix(".py")
    }

    private var busy: Bool { isPy ? session.isActive : running }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(store.scripts, id: \.self, selection: $selected) { n in
                    Label(n, systemImage: icon(n)).tag(n)
                }
                .onChange(of: selected) { _, n in
                    if let n = n {
                        code = store.read(n)
                        output = ""
                        if n.lowercased().hasSuffix(".py") { session.prewarm() }
                    }
                }
                HStack(spacing: 8) {
                    TextField("新脚本名.py", text: $newName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, design: .monospaced))
                    Button {
                        let n = newName.trimmingCharacters(in: .whitespaces)
                        guard !n.isEmpty else { return }
                        let name = n.contains(".") ? n : n + ".py"
                        store.write(name, "print('hello')\n")
                        selected = name; code = store.read(name); newName = ""
                    } label: { Image(systemName: "plus.circle.fill") }
                }
                .padding(10)
            }
            .frame(width: 190)
            .background(Color(.secondarySystemBackground))

            VStack(spacing: 0) {
                HStack {
                    Text(selected ?? "选择或新建脚本")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if selected != nil {
                        Button {
                            showOpts.toggle()
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        if busy && isPy {
                            // 中断：丢弃解释器所在的 WebView
                            Button {
                                session.stop()
                            } label: {
                                Label("停止", systemImage: "stop.fill")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        } else {
                            Button {
                                Task { await run() }
                            } label: {
                                Label("运行", systemImage: "play.fill")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(running || busy)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)

                if showOpts {
                    HStack(spacing: 8) {
                        TextField("参数（空格分隔）", text: $runArgs)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                        TextField(isPy ? "预设输入（按行排队）" : "stdin 输入", text: $runStdin)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    .padding(.horizontal, 10).padding(.bottom, 6)
                }

                TextEditor(text: $code)
                    .font(.system(size: 13, design: .monospaced))
                    .disabled(selected == nil)
                    .onChange(of: code) { _, c in
                        if let n = selected { store.write(n, c) }
                    }

                Divider()
                if isPy {
                    PythonSessionOutput(session: session,
                                        placeholder: "输出会实时显示在这里")
                        .frame(height: 150)
                    PythonSessionInputBar(session: session)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemBackground))
                } else {
                    ScrollView {
                        Text(output.isEmpty ? "输出会显示在这里" : output)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(output.isEmpty ? .secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .textSelection(.enabled)
                    }
                    .frame(height: 150)
                    .background(Color(.secondarySystemBackground))
                }
            }
        }
        .navigationTitle("脚本")
        .onAppear {
            store.reload()
            if isPy { session.prewarm() }
        }
    }

    private func icon(_ n: String) -> String {
        switch (n as NSString).pathExtension.lowercased() {
        case "py": return "chevron.left.forwardslash.chevron.right"
        case "js": return "curlybraces"
        case "css": return "paintbrush"
        case "sh": return "terminal"
        default: return "globe"
        }
    }

    private func run() async {
        guard let n = selected else { return }
        let args = runArgs.split(separator: " ").map(String.init)
        if n.lowercased().hasSuffix(".py") {
            guard !session.isActive else { return }
            // 用编辑器里的最新内容（和 store 同步写回的）
            let src = code.isEmpty ? store.read(n) : code
            if !runStdin.isEmpty { session.enqueuePrefill(runStdin) }
            // argv 沿用原有约定：PythonRunner 里 sys.argv = ['main.py'] + argv
            let res = await session.run(code: src, name: n, argv: [n] + args, timeout: 0)
            if res.hasPrefix("error: ") { output = res }
            return
        }
        running = true
        output = await store.run(n, args: args, stdin: runStdin)
        running = false
    }
}
