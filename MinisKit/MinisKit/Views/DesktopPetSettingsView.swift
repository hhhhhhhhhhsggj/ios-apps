import SwiftUI

@MainActor
struct DesktopPetSettingsView: View {
    @ObservedObject private var pet = DesktopPetStore.shared
    @ObservedObject private var pip = DesktopPetPiP.shared
    @State private var showingBalance = false
    @State private var balanceText = ""
    @State private var balanceBusy = false

    var body: some View {
        Form {
            Section("桌宠") {
                Toggle("启用桌宠", isOn: bind(\.enabled))
                Toggle("点击时语音回应", isOn: bind(\.speechEnabled)).disabled(!pet.enabled)
                Toggle("偶尔主动说话", isOn: bind(\.proactiveSpeechEnabled)).disabled(!pet.enabled || !pet.speechEnabled)
                Toggle("余额按钮先播报余额", isOn: bind(\.balanceSpeechEnabled)).disabled(!pet.enabled || !pet.speechEnabled)
                Toggle("系统画中画", isOn: bind(\.pipEnabled)).disabled(!pet.enabled)
                if pet.enabled && pet.pipEnabled {
                    PetVideoAnchor().frame(height: 120)
                }
                Button(pip.active ? "关闭画中画" : "启动画中画（离开应用后显示）") {
                    if pip.active { pip.stop() } else { pip.start(character: pet.character) }
                }
                .disabled(!pet.enabled || !pet.pipEnabled)
                if !pip.errorText.isEmpty { Text(pip.errorText).font(.footnote).foregroundStyle(.orange) }
                Text("角色进入系统画中画后不可点击；强制结束 App、锁屏或系统回收进程时会消失。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("角色") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(PetCharacter.all) { character in
                            Button {
                                pet.characterID = character.id
                                pet.save()
                            } label: {
                                VStack(spacing: 6) {
                                    Image(character.imageName).resizable().scaledToFit().frame(width: 82, height: 100)
                                    Text(character.title).font(.caption)
                                }
                                .frame(width: 96, height: 136)
                                .padding(6)
                                .background(pet.characterID == character.id ? LumoTheme.violet.opacity(0.14) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(pet.characterID == character.id ? LumoTheme.violet : .clear, lineWidth: 1.5))
                            }.buttonStyle(.plain)
                        }
                    }
                }
                HStack {
                    Text("大小")
                    Slider(value: Binding(get: { pet.scale }, set: { pet.scale = $0; pet.save() }), in: 0.25...1.0)
                }
            }
            Section("互动") {
                Button("测试桌宠语音") { Speech.shared.say("你好呀，我在这儿。") }.disabled(!pet.speechEnabled)
                Button(balanceBusy ? "正在查询余额…" : "查询并在本机播报余额") { Task { await checkBalanceThenReply() } }
                    .disabled(balanceBusy || !pet.enabled)
                if !balanceText.isEmpty { Text(balanceText).font(.footnote).textSelection(.enabled) }
            }
        }
        .navigationTitle("桌宠")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func bind(_ keyPath: ReferenceWritableKeyPath<DesktopPetStore, Bool>) -> Binding<Bool> {
        Binding(get: { pet[keyPath: keyPath] }, set: { pet[keyPath: keyPath] = $0; pet.save() })
    }

    /// 只在本地查询并语音播报余额：不写入聊天草稿、不自动发送，也不把余额或会话内容交给云端模型。
    private func checkBalanceThenReply() async {
        await checkBalance()
    }

    private func checkBalance() async {
        guard let provider = AppState.shared.current, provider.kind == .openAI else {
            balanceText = "余额查询目前仅支持已配置 DeepSeek 的 OpenAI 兼容服务商。"
            return
        }
        balanceBusy = true
        defer { balanceBusy = false }
        do {
            let result = try await LLMService.shared.deepseekBalance(key: AppState.shared.apiKey(for: provider), baseURL: provider.baseURL)
            let text = result.infos.map { "\($0.currency)：可用 \($0.total)，赠送 \($0.granted)，充值 \($0.toppedUp)" }.joined(separator: "；")
            balanceText = text.isEmpty ? "服务商没有返回余额明细。" : text
            if pet.balanceSpeechEnabled && pet.speechEnabled { Speech.shared.say("当前余额。\(balanceText)") }
        } catch {
            balanceText = "余额查询失败：\(error.localizedDescription)"
        }
    }
}

private struct PetVideoAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> PetInlineView { PetInlineView() }
    func updateUIView(_ uiView: PetInlineView, context: Context) { uiView.setNeedsLayout() }
}
private final class PetInlineView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        let video = DesktopPetPiP.shared.layer
        if video.superlayer !== layer { layer.addSublayer(video) }
        video.frame = bounds
    }
}
