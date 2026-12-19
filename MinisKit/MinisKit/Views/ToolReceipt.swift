import SwiftUI

struct ToolReceipt: View {
    let message: ChatMessage
    @State private var expanded = false
    @State private var copied = false
    @State private var selected: ToolSpec?
    @State private var limit = 6000
    private var name: String { message.toolName ?? "tool" }
    private var failed: Bool { message.text.lowercased().prefix(10).contains("error:") || message.text.hasPrefix("⚠️") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(failed ? Color.orange : Color.teal)
                    Text(ToolGuide.title(name)).font(.subheadline.weight(.medium)).lineLimit(2)
                    Spacer(minLength: 2)
                    if let ms = message.elapsedMS {
                        Text(ms < 1000 ? "\(ms) ms" : String(format: "%.1f s", Double(ms)/1000))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded {
                Divider()
                Text(name).font(.caption.monospaced()).foregroundStyle(.secondary)
                Text(String(message.text.prefix(limit))).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if message.text.count > limit { Button("显示更多") { limit += 6000 } }
                HStack {
                    Button(copied ? "已复制" : "复制结果") { UIPasteboard.general.string = message.text; copied = true }
                    Button("用法与参数") { selected = ToolRunner.specs.first(where: { $0.name == name }) }
                }.buttonStyle(.bordered).font(.caption)
            } else if failed {
                Text(String(message.text.prefix(120))).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 11)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.secondary.opacity(0.14)) }
        .sheet(item: $selected) { spec in NavigationStack { ToolInspector(spec: spec) } }
    }
}
