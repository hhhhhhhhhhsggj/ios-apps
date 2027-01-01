import SwiftUI

// MARK: - 本会话可用的技能（按会话启用 / 停用）

@MainActor
struct LumoSkillSessionSection: View {
    let conversation: UUID
    @ObservedObject private var store = SkillStore.shared

    private var availableCount: Int { store.available(in: conversation).count }

    var body: some View {
        Section {
            if store.skills.isEmpty {
                Text("还没有技能")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(store.skills) { s in
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: binding(for: s)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(stateLine(s))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if store.hasOverride(s.name, in: conversation) {
                        Button("跟随全局（清掉本会话设置）") {
                            store.followGlobal(s.name, in: conversation)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("本会话可用（\(availableCount) / \(store.skills.count)）")
        } footer: {
            Text("只影响这个会话：关掉的技能在这个会话里读不到（skill_read / readBundle 会被拒绝），别的会话不受影响，磁盘上的文件也原样保留。\n关掉后可以随时再打开，或点「跟随全局」回到全局开关。写着 disable-model-invocation 的技能不会被模型自动挑，但用户点名时仍可以用。")
        }
    }

    private func binding(for s: Skill) -> Binding<Bool> {
        Binding(get: { store.isEnabled(s.name, in: conversation) },
                set: { store.setEnabled(s.name, in: conversation, $0) })
    }

    private func stateLine(_ s: Skill) -> String {
        var bits: [String] = ["目录：\(s.name)"]
        bits.append(store.activation.isGloballyEnabled(s.name) ? "全局：开" : "全局：关")
        if let o = store.activation.override(s.name, in: conversation) {
            bits.append(o ? "本会话：单独开" : "本会话：单独关")
        } else {
            bits.append("本会话：跟随全局")
        }
        if s.disableModelInvocation { bits.append("仅手动调用") }
        return bits.joined(separator: " · ")
    }
}
