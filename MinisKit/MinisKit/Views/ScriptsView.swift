import SwiftUI

/// 脚本文件夹：Documents/scripts/ 下的 .py .js .sh .html
@MainActor
struct ScriptsView: View {
    @ObservedObject private var store = ScriptStore.shared
    @State private var selected: String?
    @State private var code = ""
    @State private var output = ""
    @State private var running = false
    @State private var newName = ""
    @State private var showNew = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(store.scripts, id: \.self, selection: $selected) { n in
                    Label(n, systemImage: icon(n)).tag(n)
                }
                .onChange(of: selected) { _, n in
                    if let n = n { code = store.read(n); output = "" }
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
                            Task { await run() }
                        } label: {
                            Label(running ? "运行中…" : "运行", systemImage: "play.fill")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(running)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)

                TextEditor(text: $code)
                    .font(.system(size: 13, design: .monospaced))
                    .disabled(selected == nil)
                    .onChange(of: code) { _, c in
                        if let n = selected { store.write(n, c) }
                    }

                Divider()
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
        .navigationTitle("脚本")
        .onAppear { store.reload() }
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
        running = true
        output = await store.run(n)
        running = false
    }
}
