import SwiftUI

/// Python 交互式终端：逐行输入，变量一直保留。
/// 走 `PythonSession` 持续会话，所以输出是实时的、卡住可以停、input() 也能回答。
@MainActor
struct PythonREPLView: View {
    @ObservedObject private var session = PythonSession.shared
    @State private var lines: [(in: String, out: String)] = []
    @State private var input = ""
    @FocusState private var focused: Bool

    private var waiting: Bool { session.phase == .waitingInput }
    private var busy: Bool { session.isActive }

    private var promptPlaceholder: String {
        if waiting {
            return session.prompt.isEmpty ? "输入一行回答 input()" : "回答「\(session.prompt)」"
        }
        return "输入 Python"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if lines.isEmpty && !busy {
                            Text("输入一行 Python，回车执行。变量会一直保留（解释器常驻）。\n试试：a = 1 + 2  然后  a * 10")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Color(white: 0.72))
                        }
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(">>> " + item.in)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Color(red: 0.45, green: 0.85, blue: 0.5))
                                if !item.out.isEmpty {
                                    Text(item.out)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                        }

                        // 正在跑的这一行：输出实时刷出来
                        if busy {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.phase == .booting
                                     ? "正在加载 CPython…"
                                     : "⏳ " + session.phase.text
                                        + (session.prompt.isEmpty ? "" : "：\(session.prompt)"))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Color.orange.opacity(0.9))
                                if !session.tail.isEmpty {
                                    Text(session.tail)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                        }

                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(12)
                }
                .background(Color(red: 0.055, green: 0.063, blue: 0.086))
                .onChange(of: lines.count) { _, _ in
                    withAnimation { proxy.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: session.tail) { _, _ in
                    proxy.scrollTo("end", anchor: .bottom)
                }
                .onChange(of: session.phase) { _, _ in
                    withAnimation { proxy.scrollTo("end", anchor: .bottom) }
                }
            }

            HStack(spacing: 8) {
                Text(waiting ? ":" : ">>>")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(waiting
                                     ? Color.blue
                                     : Color(red: 0.45, green: 0.85, blue: 0.5))
                TextField("", text: $input,
                          prompt: Text(promptPlaceholder).foregroundStyle(Color(white: 0.55)))
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.white)
                    .tint(Color(red: 0.45, green: 0.85, blue: 0.5))
                    .focused($focused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { submit() }
                if busy {
                    if waiting {
                        Button("发送") { submit() }
                            .font(.system(size: 12))
                    }
                    Button {
                        session.sendEOF()
                    } label: {
                        Text("EOF")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    Button {
                        session.stop()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.red)
                    }
                    .accessibilityLabel("停止")
                } else {
                    Button("运行") { submit() }
                        .font(.system(size: 12))
                        .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(10)
            .background(Color(red: 0.09, green: 0.10, blue: 0.13))
        }
        .preferredColorScheme(.dark)
        .navigationTitle("Python 终端")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { session.prewarm() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        lines.removeAll()
                    } label: {
                        Label("清空记录", systemImage: "eraser")
                    }
                    Button {
                        lines.removeAll()
                        session.reset()
                    } label: {
                        Label("重启解释器", systemImage: "arrow.triangle.2.circlepath")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private func submit() {
        // 脚本停在 input() 上：这一行是喂给它的输入，不是新代码
        if waiting {
            let line = input
            input = ""
            session.send(line)
            return
        }
        guard !busy else { return }
        let raw = input
        input = ""
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        lines.append((raw, ""))
        Task {
            let out = await session.run(code: raw, name: "<repl>", echoResult: true)
            if let i = lines.indices.last {
                lines[i].out = out.trimmingCharacters(in: .newlines)
            }
        }
    }
}
