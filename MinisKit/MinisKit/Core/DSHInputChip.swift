import Foundation
import Combine

/// DSH 插件通过 package.json 的 dsh.lumo.inputChip 静态声明思考档位。
/// 只读解析，不执行插件 JS，不向插件开放 Swift bridge。
struct DSHInputChip: Identifiable, Equatable, Sendable {
    let id: String
    let pluginID: String
    let label: String
    let note: String
    let options: [String]
    let defaultValue: String
    let source: String
}

enum DSHInputChipParser {
    static let slot = "conversation.input.left"
    static let target = "reasoning_effort"

    static func parse(pluginID: String, package: [String: Any]) -> DSHInputChip? {
        guard let dsh = package["dsh"] as? [String: Any],
              let lumo = dsh["lumo"] as? [String: Any],
              let raw = lumo["inputChip"] as? [String: Any],
              (raw["slot"] as? String) == slot,
              (raw["target"] as? String) == target else { return nil }
        let id = cleanText(raw["id"] as? String, max: 32) ?? "thinking-effort"
        let label = cleanText((raw["label"] as? [String: Any])?["zh"] as? String, max: 8) ?? "思考"
        let note = cleanText(raw["note"] as? String, max: 60) ?? "来自 DSH 插件"
        let words = ReasoningEffortCatalog.sanitizeWords((raw["options"] as? [String]) ?? [])
        guard words.contains(ReasoningEffortCatalog.defaultWord), words.count >= 2 else { return nil }
        let selected = ReasoningEffortCatalog.normalize(raw["default"] as? String)
        return DSHInputChip(id: id, pluginID: pluginID, label: label, note: note,
                            options: words, defaultValue: words.contains(selected) ? selected : ReasoningEffortCatalog.defaultWord,
                            source: "dsh.chip:\(pluginID)")
    }

    private static func cleanText(_ raw: String?, max: Int) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= max,
              !value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        return value
    }
}

@MainActor
final class DSHInputChipStore: ObservableObject {
    static let shared = DSHInputChipStore()
    @Published private(set) var active: DSHInputChip?
    @Published private(set) var rejected: [String] = []

    private init() { reload() }

    func reload() {
        active = nil
        rejected = []
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dsh/plugins", isDirectory: true)
        let disabledURL = root.deletingLastPathComponent().appendingPathComponent("disabled.json")
        let disabled = (try? Data(contentsOf: disabledURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] }
            .map(Set.init) ?? []
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for dir in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard !disabled.contains(dir.lastPathComponent) else { continue }
            let packageRoot: URL
            let directPkg = dir.appendingPathComponent("package.json")
            let pkgURL: URL
            if FileManager.default.fileExists(atPath: directPkg.path) {
                packageRoot = dir
                pkgURL = directPkg
            } else {
                let nested = dir.appendingPathComponent("package", isDirectory: true)
                let nestedPkg = nested.appendingPathComponent("package.json")
                guard FileManager.default.fileExists(atPath: nestedPkg.path) else { continue }
                packageRoot = nested
                pkgURL = nestedPkg
            }
            guard let data = try? Data(contentsOf: pkgURL),
                  let pkg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  packageRoot.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path + "/") || packageRoot.standardizedFileURL == dir.standardizedFileURL else { continue }
            let pluginID = (pkg["name"] as? String) ?? dir.lastPathComponent
            guard let chip = DSHInputChipParser.parse(pluginID: pluginID, package: pkg) else { continue }
            if active == nil { active = chip } else { rejected.append(pluginID) }
        }
    }
}
