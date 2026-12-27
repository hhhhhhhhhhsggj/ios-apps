import Foundation
import Combine

@MainActor
final class GroupSessionStore: ObservableObject {
    static let shared = GroupSessionStore()
    @Published private(set) var configs: [String: GroupConfig] = [:]
    @Published private(set) var turns: [String: [GroupTurn]] = [:]
    private let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("group-sessions.json")

    private struct Archive: Codable {
        var configs: [String: GroupConfig]
        var turns: [String: [GroupTurn]]
    }

    private init() {
        guard let data = try? Data(contentsOf: url),
              let archive = try? JSONDecoder().decode(Archive.self, from: data) else { return }
        configs = archive.configs
        turns = archive.turns.mapValues { Array($0.suffix(200)) }
    }

    func config(for id: UUID) -> GroupConfig { configs[id.uuidString] ?? GroupConfig() }

    func save(_ config: GroupConfig, for id: UUID) {
        configs[id.uuidString] = config
        persist()
    }

    func append(_ turn: GroupTurn, to id: UUID) {
        var list = turns[id.uuidString] ?? []
        list.append(turn)
        turns[id.uuidString] = Array(list.suffix(200))
        persist()
    }

    func reset(_ id: UUID) {
        turns[id.uuidString] = []
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(Archive(configs: configs, turns: turns)) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
