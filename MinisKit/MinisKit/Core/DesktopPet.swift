import Foundation
import Combine
import CoreGraphics

struct PetCharacter: Identifiable, Equatable {
    let id: String
    let title: String
    let imageName: String
    let voice: String

    static let all: [PetCharacter] = [
        .init(id: "lilac", title: "星月紫", imageName: "pets/lilac", voice: "少女"),
        .init(id: "frost", title: "白霜", imageName: "pets/frost", voice: "少女"),
        .init(id: "maple", title: "枫糖", imageName: "pets/maple", voice: "少女"),
        .init(id: "azure", title: "天青", imageName: "pets/azure", voice: "少女"),
        .init(id: "noir", title: "夜猫", imageName: "pets/noir", voice: "少女"),
        .init(id: "cobalt", title: "钴蓝", imageName: "pets/cobalt", voice: "少女"),
        .init(id: "mist", title: "薄雾", imageName: "pets/mist", voice: "少女")
    ]
}

@MainActor
final class DesktopPetStore: ObservableObject {
    static let shared = DesktopPetStore()
    @Published var enabled = false
    @Published var pipEnabled = false
    @Published var speechEnabled = true
    @Published var proactiveSpeechEnabled = false
    @Published var balanceSpeechEnabled = true
    @Published var characterID = "lilac"
    @Published var scale = 0.76
    @Published var centerX = 0.80
    @Published var centerY = 0.62
    @Published var responseText = ""
    private var proactiveTask: Task<Void, Never>?

    private init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: "pet.enabled")
        pipEnabled = d.bool(forKey: "pet.pipEnabled")
        speechEnabled = d.object(forKey: "pet.speechEnabled") as? Bool ?? true
        proactiveSpeechEnabled = d.bool(forKey: "pet.proactiveSpeechEnabled")
        balanceSpeechEnabled = d.object(forKey: "pet.balanceSpeechEnabled") as? Bool ?? true
        characterID = d.string(forKey: "pet.characterID") ?? "lilac"
        scale = d.double(forKey: "pet.scale") == 0 ? 0.76 : d.double(forKey: "pet.scale")
        centerX = d.double(forKey: "pet.centerX") == 0 ? 0.80 : d.double(forKey: "pet.centerX")
        centerY = d.double(forKey: "pet.centerY") == 0 ? 0.62 : d.double(forKey: "pet.centerY")
    }

    var character: PetCharacter { PetCharacter.all.first(where: { $0.id == characterID }) ?? PetCharacter.all[0] }

    func startProactiveSpeech() {
        stopProactiveSpeech()
        guard enabled, proactiveSpeechEnabled, speechEnabled else { return }
        proactiveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let seconds = UInt64.random(in: 1200...2400)
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                guard let self, !Task.isCancelled, self.enabled, self.proactiveSpeechEnabled, self.speechEnabled else { continue }
                Speech.shared.say(["记得喝水休息一下。", "我在这里陪着你。", "要不要给我换一套打扮？"].randomElement() ?? "我在这里。")
            }
        }
    }

    func stopProactiveSpeech() {
        proactiveTask?.cancel()
        proactiveTask = nil
    }

    func save() {
        let d = UserDefaults.standard
        d.set(enabled, forKey: "pet.enabled")
        d.set(pipEnabled, forKey: "pet.pipEnabled")
        d.set(speechEnabled, forKey: "pet.speechEnabled")
        d.set(proactiveSpeechEnabled, forKey: "pet.proactiveSpeechEnabled")
        d.set(balanceSpeechEnabled, forKey: "pet.balanceSpeechEnabled")
        d.set(characterID, forKey: "pet.characterID")
        d.set(scale, forKey: "pet.scale")
        d.set(centerX, forKey: "pet.centerX")
        d.set(centerY, forKey: "pet.centerY")
    }
}
