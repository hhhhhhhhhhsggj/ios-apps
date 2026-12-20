import Foundation
import Combine

/// dsh-ios 的最小状态：Provider 列表 + 当前对话
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var providers: [Provider] = []
    @Published var currentProviderID: UUID?
    @Published var messages: [ChatMessage] = []
    @Published var busy = false
    @Published var statusText = ""

    private let providersKey = "dsh.providers.v1"
    private let messagesKey = "dsh.messages.v1"

    var current: Provider? {
        providers.first { $0.id == currentProviderID } ?? providers.first
    }

    init() {
        load()
    }

    // MARK: 持久化

    func load() {
        if let d = UserDefaults.standard.data(forKey: providersKey),
           let list = try? JSONDecoder().decode([Provider].self, from: d),
           !list.isEmpty {
            providers = list
        } else {
            providers = [Provider()]
        }
        if currentProviderID == nil { currentProviderID = providers.first?.id }

        if let d = UserDefaults.standard.data(forKey: messagesKey),
           let m = try? JSONDecoder().decode([ChatMessage].self, from: d) {
            messages = m
        }
    }

    func saveProviders() {
        if let d = try? JSONEncoder().encode(providers) {
            UserDefaults.standard.set(d, forKey: providersKey)
        }
    }

    func saveMessages() {
        if let d = try? JSONEncoder().encode(messages) {
            UserDefaults.standard.set(d, forKey: messagesKey)
        }
    }

    // MARK: Provider

    func addProvider(_ p: Provider) {
        var copy = p
        copy.keyRef = UUID().uuidString
        if providers.contains(where: { $0.id == copy.id }) { copy.id = UUID() }
        providers.append(copy)
        if currentProviderID == nil { currentProviderID = copy.id }
        saveProviders()
    }

    func removeProvider(_ p: Provider) {
        Keychain.delete(p.keyRef)
        providers.removeAll { $0.id == p.id }
        if currentProviderID == p.id { currentProviderID = providers.first?.id }
        saveProviders()
    }

    func update(_ p: Provider) {
        if let i = providers.firstIndex(where: { $0.id == p.id }) {
            providers[i] = p
            saveProviders()
        }
    }

    func apiKey(for p: Provider) -> String {
        Keychain.get(p.keyRef) ?? ""
    }

    func setAPIKey(_ key: String, for p: Provider) {
        Keychain.set(key, for: p.keyRef)
    }

    // MARK: 消息

    func append(_ m: ChatMessage) {
        messages.append(m)
    }

    func clearMessages() {
        messages.removeAll()
        saveMessages()
    }
}
