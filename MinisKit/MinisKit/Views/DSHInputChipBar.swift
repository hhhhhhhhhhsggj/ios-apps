import SwiftUI

@MainActor
struct DSHInputChipBar: View {
    @EnvironmentObject private var st: AppState
    @ObservedObject private var chips = DSHInputChipStore.shared

    private var supported: Bool {
        guard let p = st.current else { return false }
        return p.kind == .openAI
    }

    var body: some View {
        Group {
            if let chip = chips.active {
                Menu {
                    ForEach(chip.options, id: \.self) { value in
                        Button {
                            _ = st.setReasoningEffort(value, source: chip.source)
                        } label: {
                            if st.current?.reasoningEffort == ReasoningEffortCatalog.wireValue(value) ||
                                (value == "default" && st.current?.reasoningEffort == nil) {
                                Label(ReasoningEffortCatalog.title(for: value), systemImage: "checkmark")
                            } else {
                                Text(ReasoningEffortCatalog.title(for: value))
                            }
                        }
                    }
                    Divider()
                    Text(supported ? "来自插件：\(chip.pluginID) · 作用于下一条消息" : "当前模型不支持 reasoning_effort")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                        Text(chip.label)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(supported ? LumoTheme.violet : .secondary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background((supported ? LumoTheme.violet : Color.secondary).opacity(0.10), in: Capsule())
                }
                .disabled(!supported)
                .accessibilityLabel("插件思考强度：\(chip.label)")
            }
        }
        .onAppear { chips.reload() }
    }
}
