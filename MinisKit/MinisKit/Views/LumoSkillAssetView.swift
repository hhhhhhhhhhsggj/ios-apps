import SwiftUI

// MARK: - 参考文档（只读纯文本）

@MainActor
struct LumoSkillAssetView: View {
    let skillName: String
    let file: String

    @State private var text = ""
    @State private var note = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !note.isEmpty {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !text.isEmpty {
                    Text(text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
        }
        .navigationTitle(file)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
    }

    private func load() {
        let out = SkillStore.shared.readBundle(name: skillName, file: file)
        if out.hasPrefix("error: ") {
            note = out
            text = ""
        } else {
            note = out.isEmpty ? "（这个文件是空的）" : ""
            text = out
        }
    }
}
