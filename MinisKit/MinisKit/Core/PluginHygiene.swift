import Foundation

// MARK: - 插件文件体检（只读判断，不动文件）

/// 空草稿 / 坏文件分类。只做判断：删不删由用户点，这里绝不碰文件。
enum DraftKind: String, Codable {
    /// 0 字节或只有空白
    case emptyFile
    /// 不是合法 JSON
    case brokenJSON
    /// 能解析但没有 tools（字段缺失或空数组）——典型的「写了一半的草稿」
    case noTools
    /// 有工具但 script 全是空的，调用只会返回「没有返回值」
    case emptyScripts
    /// 用到默认名「未命名插件」或完全没有 name，工具本身完整
    case unnamed

    var title: String {
        switch self {
        case .emptyFile: return "空文件"
        case .brokenJSON: return "JSON 坏了"
        case .noTools: return "没有工具"
        case .emptyScripts: return "脚本全空"
        case .unnamed: return "没有名字"
        }
    }

    /// 是否属于完全不能用的（空 / 坏 / 无工具）
    var isDead: Bool {
        switch self {
        case .emptyFile, .brokenJSON, .noTools: return true
        case .emptyScripts, .unnamed: return false
        }
    }
}

struct DraftCandidate: Identifiable, Hashable {
    var id: String { fileName }
    var fileName: String
    var kind: DraftKind
    var reason: String
    var sizeBytes: Int
    var declaredName: String = ""
    var declaredVersion: String = ""
    /// 该文件命中的全部问题（不止主分类）
    var problems: [String] = []

    var title: String {
        let n = declaredName.isEmpty ? fileName : declaredName
        return n
    }
}

enum PluginHygiene {

    /// 放在 plugins 目录里但不是插件的东西（PluginWatcher 会往这里写 lumo.config.json）
    static let configFileNames: Set<String> = ["lumo.config.json"]

    static let defaultPluginName = "未命名插件"

    /// 配置 / 隐藏文件 / 下划线开头的说明文件：不按插件读，也不算草稿
    static func isConfigFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        if configFileNames.contains(lower) { return true }
        if lower.hasPrefix(".") { return true }
        if lower.hasPrefix("_") { return true }
        if lower.hasPrefix("lumo.") { return true }
        return false
    }

    static func isPluginFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".json") && !isConfigFile(name)
    }

    /// 返回 nil 表示这不是空草稿（正常插件）；否则给出分类和不删理由的说明。
    static func classify(fileName: String, data: Data) -> DraftCandidate? {
        let size = data.count
        let text = String(data: data, encoding: .utf8) ?? ""
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if size == 0 || trimmed.isEmpty {
            return DraftCandidate(fileName: fileName, kind: .emptyFile,
                                  reason: size == 0 ? "文件是空的（0 字节），不会有任何工具"
                                                    : "文件里只有空白字符",
                                  sizeBytes: size, declaredName: "", declaredVersion: "",
                                  problems: ["空文件"])
        }

        let any: Any
        do {
            any = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return DraftCandidate(fileName: fileName, kind: .brokenJSON,
                                  reason: "JSON 解析失败：\(shortError(error))",
                                  sizeBytes: size, declaredName: "", declaredVersion: "",
                                  problems: ["JSON 解析失败"])
        }

        guard let obj = any as? [String: Any] else {
            return DraftCandidate(fileName: fileName, kind: .brokenJSON,
                                  reason: "顶层不是 JSON 对象（插件必须是 { … }）",
                                  sizeBytes: size, declaredName: "", declaredVersion: "",
                                  problems: ["顶层不是对象"])
        }

        var problems: [String] = []
        let rawName = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let version = (obj["version"] as? String) ?? ""
        let rawTools = obj["tools"]

        var toolDicts: [[String: Any]] = []
        if let arr = rawTools as? [Any] {
            for e in arr {
                if let d = e as? [String: Any] { toolDicts.append(d) } else { problems.append("tools 里有不是对象的条目") }
            }
            if arr.isEmpty { problems.append("tools 是空数组") }
        } else if rawTools == nil {
            problems.append("没有 tools 字段")
        } else {
            problems.append("tools 不是数组")
        }

        if toolDicts.isEmpty {
            if rawName.isEmpty || rawName == defaultPluginName { problems.append("也没有 name（显示为「\(defaultPluginName)」）") }
            return DraftCandidate(fileName: fileName, kind: .noTools,
                                  reason: problems.joined(separator: "；"),
                                  sizeBytes: size, declaredName: rawName, declaredVersion: version,
                                  problems: problems)
        }

        var emptyScriptNames: [String] = []
        var missingNameTools = 0
        for t in toolDicts {
            let script = (t["script"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = ((t["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { missingNameTools += 1 }
            if script.isEmpty { emptyScriptNames.append(name.isEmpty ? "(无 name)" : name) }
        }
        if missingNameTools > 0 { problems.append("\(missingNameTools) 个工具没有 name") }
        if emptyScriptNames.count == toolDicts.count {
            problems.append("所有工具的 script 都是空的（调用只会返回「插件没有返回值」）")
        } else if !emptyScriptNames.isEmpty {
            problems.append("\(emptyScriptNames.count) 个工具的 script 是空的：" + emptyScriptNames.prefix(3).joined(separator: "、"))
        }
        if rawName.isEmpty {
            problems.append("没有 name（显示为「\(defaultPluginName)」）")
        } else if rawName == defaultPluginName {
            problems.append("name 是默认的「\(defaultPluginName)」，没改成自己的名字")
        }

        if emptyScriptNames.count == toolDicts.count {
            return DraftCandidate(fileName: fileName, kind: .emptyScripts,
                                  reason: problems.joined(separator: "；"),
                                  sizeBytes: size, declaredName: rawName, declaredVersion: version,
                                  problems: problems)
        }
        // 没名字 / 默认名 / 有工具没 name：工具不完整，算草稿里的一档（不致命，标出来让人自己改或删）
        if rawName.isEmpty || rawName == defaultPluginName || missingNameTools > 0 {
            return DraftCandidate(fileName: fileName, kind: .unnamed,
                                  reason: problems.joined(separator: "；"),
                                  sizeBytes: size, declaredName: rawName, declaredVersion: version,
                                  problems: problems)
        }
        return nil
    }

    private static func shortError(_ error: Error) -> String {
        let ns = error as NSError
        if ns.code == 3840 {
            // JSON 文本本身坏了：把 NSError 里的 userInfo 收窄成一句人话，不整段贴 JSON
            if let raw = ns.userInfo["NSDebugDescription"] as? String {
                return raw.replacingOccurrences(of: "JSON text did not start with array or object and option to allow fragments not set. ", with: "")
                    .replacingOccurrences(of: "around line ", with: "第 ")
            }
            return "JSON 语法错误（第 \(ns.userInfo["NSJSONSerializationErrorIndex"] ?? "?") 个字符附近）"
        }
        return ns.localizedDescription
    }
}
