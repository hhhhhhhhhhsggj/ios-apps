import SwiftUI

/// Python 持续会话的实时输出区：只画尾部（有上限），自动滚到底。
/// RunSheet / ScriptsView / REPL 共用。
@MainActor
struct PythonSessionOutput: View {
    @ObservedObject var session: PythonSession
    var placeholder: String

    init(session: PythonSession = .shared, placeholder: String = "输出会实时显示在这里") {
        self.session = session
        self.placeholder = placeholder
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if session.truncated {
                        Text("输出太长，只保留了尾部（「复制输出」能拿到更多）")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange.opacity(0.9))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.top, 10)
                    }
                    Text(session.tail.isEmpty ? placeholder : session.tail)
                        .font(.system(size: 12, design: .monospaced))
                        .lineSpacing(3)
                        .foregroundStyle(session.tail.isEmpty
                                         ? Color(white: 0.55)
                                         : Color(red: 0.84, green: 0.88, blue: 0.92))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
                        .padding(.bottom, 16)
                    Color.clear.frame(height: 1).id("py-session-end")
                }
            }
            .background(Color(red: 0.055, green: 0.063, blue: 0.086))
            .onChange(of: session.tail) { _, _ in
                withAnimation { proxy.scrollTo("py-session-end", anchor: .bottom) }
            }
        }
    }
}

/// Python 持续会话的输入条：状态 + 预排队提示 + 随时可打字的输入行。
///
/// - 脚本正停在 `input()` 上：回车就喂给它；
/// - 脚本还没要输入（正在算、甚至还没运行）：一样可以打字，先排队（`session.queued`）；
/// - `EOF` = 终端 Ctrl-D，让 `input()` 抛 `EOFError` / `readline()` 返回空串。
@MainActor
struct PythonSessionInputBar: View {
    @ObservedObject var session: PythonSession
    var idleHint: String
    @State private var text = ""
    @FocusState private var focused: Bool

    init(session: PythonSession = .shared,
         idleHint: String = "预排队：脚本到 input() 时自动喂进去") {
        self.session = session
        self.idleHint = idleHint
    }

    private var waiting: Bool { session.phase == .waitingInput }

    private var statusColor: Color {
        switch session.phase {
        case .running:      return .orange
        case .waitingInput: return .blue
        case .ready:        return .green
        case .booting:      return .yellow
        case .failed:       return .red
        case .stopped, .idle: return .secondary
        }
    }

    private var statusText: String {
        var s = session.phase.text
        if session.isActive, !session.scriptName.isEmpty { s += " · " + session.scriptName }
        return s
    }

    private var placeholder: String {
        if waiting {
            return session.prompt.isEmpty ? "输入一行，回车发送给程序" : "回答「\(session.prompt)」"
        }
        return idleHint
    }

    private var queueLabel: String {
        var parts: [String] = []
        if !session.queued.isEmpty { parts.append("排队 \(session.queued.count) 行") }
        if session.queuedEOF { parts.append("EOF 待生效") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 6, height: 6)
                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !session.queued.isEmpty || session.queuedEOF {
                    Text(queueLabel)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                    Button("清空") { session.clearQueue() }
                        .font(.system(size: 10))
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 2)

            HStack(spacing: 8) {
                Image(systemName: waiting ? "keyboard.fill" : "tray.and.arrow.down")
                    .font(.system(size: 12))
                    .foregroundStyle(waiting ? Color.accentColor : Color.secondary)
                TextField(placeholder, text: $text)
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit { send() }
                Button {
                    send()
                } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 26)
                }
                .buttonStyle(.plain)
                .foregroundStyle(text.isEmpty ? Color.secondary : Color.accentColor)
                .disabled(text.isEmpty)

                if session.isActive {
                    Button {
                        session.sendEOF()
                    } label: {
                        Text("EOF")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func send() {
        let line = text
        text = ""
        session.send(line)
    }
}
