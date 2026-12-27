import SwiftUI

@MainActor
struct DesktopPetView: View {
    @ObservedObject private var pet = DesktopPetStore.shared
    @ObservedObject private var state = AppState.shared
    @State private var dragStart: CGPoint?
    @State private var lastTap = Date.distantPast

    var body: some View {
        GeometryReader { geo in
            if pet.enabled {
                let width = min(geo.size.width * pet.scale, 210)
                Image(pet.character.imageName)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: width)
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
                    .position(x: geo.size.width * pet.centerX, y: geo.size.height * pet.centerY)
                    .gesture(DragGesture(minimumDistance: 5)
                        .onChanged { value in
                            if dragStart == nil { dragStart = CGPoint(x: geo.size.width * pet.centerX, y: geo.size.height * pet.centerY) }
                            guard let origin = dragStart else { return }
                            pet.centerX = min(0.92, max(0.08, (origin.x + value.translation.width) / geo.size.width))
                            pet.centerY = min(0.90, max(0.10, (origin.y + value.translation.height) / geo.size.height))
                        }
                        .onEnded { _ in dragStart = nil; pet.save() })
                    .onTapGesture { tapReply() }
                    .contextMenu {
                        Button("换一个角色", systemImage: "person.crop.circle") { nextCharacter() }
                        Button("说句话", systemImage: "speaker.wave.2") { speak("你好，我在这儿。") }
                        Button(pet.enabled ? "关闭桌宠" : "开启桌宠", systemImage: "power") { pet.enabled.toggle(); pet.save() }
                    }
                    .accessibilityLabel("\(pet.character.title) 桌宠，拖动可移动，点击会语音回应")
                    .accessibilityAddTraits(.isButton)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .allowsHitTesting(pet.enabled)
        .onChange(of: state.messages.count) { _, _ in
            guard pet.enabled, pet.speechEnabled, !state.busy,
                  let reply = state.messages.last(where: { $0.role == .assistant && $0.localOrigin == nil }),
                  !reply.text.isEmpty else { return }
            Speech.shared.say(String(reply.text.prefix(240)))
        }
    }

    /// 点击只做本地语音反应：不写草稿、不自动发送、不把余额或聊天内容交给云端。
    private func tapReply() {
        guard pet.speechEnabled else { return }
        speak(["我在呢，摸摸头。",
               "有什么想聊的？我一直都在。",
               "今天也要记得喝水和休息。",
               "要不要给我换一套打扮？"].randomElement() ?? "我在呢。")
    }

    private func speak(_ text: String) {
        guard pet.speechEnabled else { return }
        pet.responseText = text
        Speech.shared.say(text)
    }

    private func nextCharacter() {
        let all = PetCharacter.all
        let index = all.firstIndex(where: { $0.id == pet.characterID }) ?? 0
        pet.characterID = all[(index + 1) % all.count].id
        pet.save()
    }
}
