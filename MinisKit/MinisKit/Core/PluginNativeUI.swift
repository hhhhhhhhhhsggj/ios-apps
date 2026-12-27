import Foundation

/// 插件不能注入 SwiftUI/HTML；只从已启用的 JSON 声明中生成经过类型白名单的原生功能。
@MainActor
enum PluginNativeUI {
    static let maxItems = 12
    static let maxPayload = 1200

    static func items(kind: LumoPluginUIKind? = nil,
                      plugins: [Plugin]? = nil) -> [(plugin: String, item: LumoPluginUIItem)] {
        (plugins ?? PluginStore.shared.plugins).filter(\.enabled).flatMap { plugin in
            Array(plugin.lumoUI.prefix(maxItems)).compactMap { item in
                guard kind == nil || item.kind == kind,
                      valid(item) else { return nil }
                return (plugin.name, item)
            }
        }
    }

    static func valid(_ item: LumoPluginUIItem) -> Bool {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = item.payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 32, payload.count <= maxPayload else { return false }
        guard !title.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
              !payload.unicodeScalars.contains(where: { $0.value == 0 || ($0.value < 0x20 && $0.value != 10 && $0.value != 9) }) else { return false }
        return true
    }
}
