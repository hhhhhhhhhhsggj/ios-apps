import Foundation

/// Local commands are consumed before ordinary chat and group send, never handed to an LLM.
enum LumoQuickEffort: Equatable {
    case show, select(String), invalid
    static let levels = ["low", "medium", "high", "xhigh", "ultra"]
    static func title(_ key: String) -> String {
        if key == "ultra" { return "最大" }
        return ReasoningEffortCatalog.shortTitle(for: key)
    }
    static func parse(_ text: String) -> Self? {
        guard text.first == "/" else { return nil }
        let words = text.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
        guard let first = words.first, ["/think", "/thinking"].contains(first.lowercased()) else { return nil }
        if words.count == 1 { return .show }
        guard words.count == 2, words[1].utf8.count <= 32 else { return .invalid }
        let value = words[1].lowercased()
        guard let key = (levels + ["default", "none", "minimal"]).first(where: { $0 == value || title($0) == value }) else { return .invalid }
        return .select(key)
    }
}
