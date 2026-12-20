import SwiftUI

struct ToolReceipt: View {
    let message: ChatMessage
    @State private var expanded = false
    @State private var copied = false
    @State private var selected: ToolSpec?
    @State private var limit = 6000
    private var name: String { message.toolName ?? "tool" }
    private var failed: Bool { ToolFailure.looksFailed(message.text) }
    /// 失败分类（含建议、重试次数）；成功为 nil
    private var failure: ToolFailure.Info? { ToolFailure.info(for: message.text, tool: name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: icon).foregroundStyle(tint)
                    Text(ToolGuide.title(name)).font(.subheadline.weight(.medium)).lineLimit(2)
                    if let f = failure {
                        Text(f.kind.label)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(tint.opacity(0.12), in: Capsule())
                            .lineLimit(1)
                    }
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
                if let f = failure { failureBox(f) }
                Text(String(message.text.prefix(limit))).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if message.text.count > limit { Button("显示更多") { limit += 6000 } }
                HStack {
                    Button(copied ? "已复制" : "复制结果") { UIPasteboard.general.string = message.text; copied = true }
                    Button("用法与参数") { selected = ToolRunner.specs.first(where: { $0.name == name }) }
                }.buttonStyle(.bordered).font(.caption)
            } else if failed {
                VStack(alignment: .leading, spacing: 3) {
                    if let f = failure {
                        Text(f.kind.label + " · " + f.advice).font(.caption).foregroundStyle(tint).lineLimit(3)
                    }
                    Text(originalHead).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 11)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.secondary.opacity(0.14)) }
        .sheet(item: $selected) { spec in NavigationStack { ToolInspector(spec: spec) } }
    }

    // MARK: 展示细节

    private var icon: String {
        if let f = failure { return f.kind.symbol }
        return failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
    }

    private var tint: Color {
        guard let f = failure else { return failed ? Color.orange : Color.teal }
        switch f.kind {
        case .cancelled: return .secondary
        case .noMatch:   return .gray
        case .other:     return .orange
        default:         return .orange
        }
    }

    /// 原始报错的第一行（分类/建议是追加在原文之后的，这里只取原文部分）
    private var originalHead: String {
        let raw = message.text.components(separatedBy: ToolFailure.marker).first ?? message.text
        let firstLine = raw.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? raw
        return String(firstLine.prefix(120))
    }

    private func failureBox(_ f: ToolFailure.Info) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: f.kind.symbol).font(.caption)
                Text(f.kind.label).font(.caption.weight(.semibold))
                Spacer(minLength: 0)
                Text(f.retries > 0 ? "重试 \(f.retries) 次 · 共 \(f.attempts) 次尝试" : "未重试")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(f.advice)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tint)
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}
