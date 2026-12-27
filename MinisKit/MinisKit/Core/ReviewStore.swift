import Foundation
import Combine

@MainActor
final class ReviewStore: ObservableObject {
    static let shared = ReviewStore()
    @Published private(set) var configs: [String: ReviewConfig] = [:]
    private let url: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("review-configs.json")

    private init() {
        if let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode([String: ReviewConfig].self, from: data) {
            configs = value
        }
    }

    func config(for conversationID: UUID) -> ReviewConfig {
        configs[conversationID.uuidString] ?? ReviewConfig()
    }

    /// 会话被删除时清掉它的审阅配置
    func drop(_ conversationID: UUID) {
        guard configs.removeValue(forKey: conversationID.uuidString) != nil else { return }
        guard let data = try? JSONEncoder().encode(configs) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func set(_ config: ReviewConfig, for conversationID: UUID) {
        configs[conversationID.uuidString] = config
        guard let data = try? JSONEncoder().encode(configs) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
