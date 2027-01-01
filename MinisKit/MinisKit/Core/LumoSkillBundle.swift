import Foundation

// MARK: - Lumo 技能包：限值与纯文本守卫
//
// 边界（UI / 安装器 / 抓取器共用同一套判断）：
// 1. 只读文本：只接受白名单扩展名、能按 UTF-8 解码、不含 NUL 字节的文件。
//    脚本（.sh/.py/.js/.swift…）、可执行文件、图片、二进制一律跳过，并在预检里写明原因。
// 2. 不执行第三方内容：这里没有任何 Process / posix_spawn / system / eval 路径，
//    读进来的字节只会被当成纯文本存进 skills/<目录>/，不会被运行，也不会被拼成命令。
// 3. 尺寸上限：单文件 / 单技能 / 整包 / ZIP 解压总量 / ZIP 压缩比都有上限；
//    先看元数据（大小、压缩比）再决定要不要解压，避免 zip bomb 把内存吃光。
// 4. 路径安全：只接受相对路径，拒绝绝对路径、`..`、反斜杠、隐藏段、控制字符。
// 5. 目录名与显示名分开：目录名走 LumoSkillName.safeDir（唯一、可当路径用），
//    显示名来自 front matter 的 name，可以重名，不参与任何文件操作。

enum LumoSkillLimits {
    /// 单个文本文件上限
    static let maxFileBytes = 512 * 1024
    /// 单个技能目录上限（SKILL.md + 参考文档）
    static let maxSkillBytes = 4 * 1024 * 1024
    static let maxFilesPerSkill = 60
    /// 一次预检 / 安装最多处理多少个技能
    static let maxSkillsPerBundle = 80
    /// 整包文本总量上限
    static let maxBundleBytes = 24 * 1024 * 1024
    /// ZIP：条目数量、解压总量、单条目压缩比上限
    static let maxZipEntries = 4000
    static let maxZipInflatedBytes = 24 * 1024 * 1024
    static let maxZipRatio = 200
    static let maxZipFileBytes = 48 * 1024 * 1024
    /// 单个相对路径长度上限
    static let maxPathLength = 200
    /// 目录名长度上限
    static let maxNameLength = 48
    /// 读给模型的正文上限（skill_read 返回的字符数）
    static let maxReadChars = 200_000
    /// routingHint 的长度与条数上限（短提示，不发正文）
    static let maxRoutingChars = 640
    static let maxRoutingSkills = 12
    static let maxRoutingDescChars = 96
    /// 技能主文件名（统一写成这个大小写）
    static let mainFileName = "SKILL.md"
}

// MARK: - 纯文本守卫

enum LumoSkillText {
    /// 允许当参考文档保存的扩展名（小写，不含点）。
    static let allowedExtensions: Set<String> = [
        "md", "markdown", "mdx", "txt", "json", "yml", "yaml", "csv", "tsv"
    ]

    /// 绝不允许进入技能目录的扩展名（只在备注里点名，方便用户知道跳过了什么）。
    static let blockedExtensions: Set<String> = [
        "sh", "bash", "zsh", "fish", "command", "bat", "cmd", "ps1", "py", "rb", "pl", "php",
        "js", "mjs", "cjs", "ts", "swift", "c", "h", "cpp", "m", "mm", "go", "rs", "java", "kt",
        "exe", "dll", "so", "dylib", "bin", "app", "command", "workflow", "scpt", "applescript",
        "jar", "war", "wasm", "pkg", "dmg", "ipa", "mobileprovision", "plist", "xcconfig"
    ]

    static func fileExtension(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        let ext = name[name.index(after: dot)...].lowercased()
        return String(ext)
    }

    static func isMainFile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return name == LumoSkillLimits.mainFileName.lowercased()
    }

    static func isAllowedExtension(_ path: String) -> Bool {
        allowedExtensions.contains(fileExtension(path))
    }

    /// 是不是 UTF-8 文本：能解码、不含 NUL、没有一堆控制字符。
    static func looksLikeText(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        guard data.count <= LumoSkillLimits.maxFileBytes else { return false }
        if data.contains(0) { return false }
        guard String(data: data, encoding: .utf8) != nil else { return false }
        return true
    }

    /// 解码成字符串（去 BOM；UTF-8 失败返回 nil，不猜编码、不乱码保存）。
    static func decode(_ data: Data) -> String? {
        var d = data
        if d.count >= 3, d[d.startIndex] == 0xEF, d[d.startIndex + 1] == 0xBB, d[d.startIndex + 2] == 0xBF {
            d = d.dropFirst(3)
        }
        guard let s = String(data: d, encoding: .utf8) else { return nil }
        return s
    }

    /// 判断一个文件能不能作为技能文本保存，返回 nil 表示可以，否则返回跳过原因。
    static func rejectionReason(path: String, data: Data, allowMain: Bool) -> String? {
        let ext = fileExtension(path)
        if isMainFile(path) && allowMain {
            if data.count > LumoSkillLimits.maxFileBytes { return "超过单文件上限 \(LumoSkillLimits.maxFileBytes) 字节" }
            if decode(data) == nil { return "不是 UTF-8 文本" }
            return nil
        }
        if blockedExtensions.contains(ext) { return "脚本/可执行类型（不读取）" }
        if !allowedExtensions.contains(ext) { return ext.isEmpty ? "没有文本扩展名（不读取）" : ".\(ext) 不是允许的文本类型" }
        if data.count > LumoSkillLimits.maxFileBytes { return "超过单文件上限 \(LumoSkillLimits.maxFileBytes) 字节" }
        if data.contains(0) { return "二进制内容（含 NUL 字节）" }
        if decode(data) == nil { return "不是 UTF-8 文本" }
        return nil
    }

    /// skill_read / readBundle 里的 file 参数归一化：nil / 空 / SKILL.md（任意大小写）都算主文件。
    /// 其它值必须是安全的相对路径（去掉开头的 "./"），否则返回 nil。
    static func normalizeRequestedFile(_ raw: String?) -> String? {
        guard let raw = raw else { return LumoSkillLimits.mainFileName }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return LumoSkillLimits.mainFileName }
        guard !trimmed.contains("\\"), !trimmed.contains("\0"), !trimmed.hasPrefix("/") else { return nil }
        var rel = trimmed
        while rel.hasPrefix("./") { rel.removeFirst(2) }
        guard LumoSkillPath.isSafeRelative(rel) else { return nil }
        if isMainFile(rel), !rel.contains("/") { return LumoSkillLimits.mainFileName }
        return rel
    }
}

// MARK: - 路径安全

enum LumoSkillPath {
    /// 相对路径必须留在技能目录内：不能绝对、不能有 `..`、不能有空段/隐藏段、不能有反斜杠。
    static func isSafeRelative(_ rel: String) -> Bool {
        guard !rel.isEmpty, rel.count <= LumoSkillLimits.maxPathLength else { return false }
        guard !rel.hasPrefix("/"), !rel.contains("\\"), !rel.contains("\0") else { return false }
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        for p in parts {
            if p.isEmpty || p == "." || p == ".." { return false }
            if p.hasPrefix(".") { return false }          // 隐藏文件/目录（macOS 的 ._xxx、.DS_Store、.git）
            if p.count > 128 { return false }
            for u in p.unicodeScalars where u.value < 0x20 || u.value == 0x7F { return false }
        }
        return true
    }

    /// 包里的路径整理：统一 `/`、去掉开头的 `./`，不安全返回 nil。
    static func normalize(_ raw: String) -> String? {
        var p = raw.replacingOccurrences(of: "\r", with: "")
        while p.hasPrefix("./") { p.removeFirst(2) }
        guard isSafeRelative(p) else { return nil }
        return p
    }

    /// 解析后必须仍然在 base 目录里（双保险，防止符号链接/大小写把路径带出去）。
    static func isInside(_ url: URL, root: URL) -> Bool {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        return target.hasPrefix(prefix) && target != base
    }

    /// 已有目录名能不能用：只查路径安全（单段、不隐藏、不带分隔符/控制字符）。
    /// 故意不查命名风格——旧技能的名字再怪也照样能读、能回滚、能删，不会因为「不好看」被藏起来。
    static func isUsableDirName(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 200, raw != ".", raw != ".." else { return false }
        guard !raw.hasPrefix("."), !raw.contains("/"), !raw.contains("\\"), !raw.contains("\0") else { return false }
        for u in raw.unicodeScalars where u.value < 0x20 || u.value == 0x7F { return false }
        return true
    }
}

// MARK: - 目录名安全（与显示名分开）

enum LumoSkillName {
    static let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "\0"]

    static func isSafeDirName(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= LumoSkillLimits.maxNameLength else { return false }
        guard !raw.hasPrefix("."), !raw.hasPrefix("-") else { return false }
        guard !raw.contains("..") else { return false }
        guard raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else { return false }
        for ch in raw {
            if forbidden.contains(ch) { return false }
            if ch.isNewline { return false }
            for u in ch.unicodeScalars where u.value < 0x20 || u.value == 0x7F { return false }
        }
        return true
    }

    /// 把任意来源的名字洗成安全的目录名；空/只剩非法字符时返回 nil（绝不回退成 ".." 或空目录）。
    static func safeDir(_ raw: String) -> String? {
        let pre = raw.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pre.isEmpty else { return nil }
        var out = ""
        var lastDash = false
        for ch in pre {
            if forbidden.contains(ch) || ch.isNewline {
                if !lastDash && !out.isEmpty { out.append("-"); lastDash = true }
                continue
            }
            var dirty = false
            for u in ch.unicodeScalars where u.value < 0x20 || u.value == 0x7F { dirty = true }
            if dirty {
                if !lastDash && !out.isEmpty { out.append("-"); lastDash = true }
                continue
            }
            out.append(ch)
            lastDash = false
        }
        while out.hasPrefix(".") || out.hasPrefix("-") { out.removeFirst() }
        while out.contains("..") { out = out.replacingOccurrences(of: "..", with: "-") }
        while out.hasSuffix(".") || out.hasSuffix("-") { out.removeLast() }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.count > LumoSkillLimits.maxNameLength { out = String(out.prefix(LumoSkillLimits.maxNameLength)) }
        while out.hasSuffix(".") || out.hasSuffix("-") { out.removeLast() }
        guard !out.isEmpty else { return nil }
        // 兜底：洗完之后仍然不是安全目录名就不收（例如只剩一个 "-"）
        return isSafeDirName(out) ? out : nil
    }

    /// 同名冲突时追加 -2、-3…（大小写不敏感比较，APFS 默认不区分大小写）。
    static func unique(_ base: String, taken: Set<String>) -> String {
        let lower = taken.map { $0.lowercased() }
        let set = Set(lower)
        if !set.contains(base.lowercased()) { return base }
        var i = 2
        while i < 999 {
            let candidate = "\(base)-\(i)"
            if !set.contains(candidate.lowercased()) { return candidate }
            i += 1
        }
        return "\(base)-\(Int(Date().timeIntervalSince1970))"
    }
}

// MARK: - Front matter 解析（按行切，只认第二个 `---` 之前的部分）
//
// 修掉旧实现的问题：旧代码 `raw.components(separatedBy: "\n---")` 再取 parts[1]，
// 正文里只要再出现一行 `---`（Markdown 分隔线很常见）后面的正文就全丢了。

struct LumoSkillFrontMatter: Equatable, Sendable {
    var fields: [String: String]
    var body: String
    var hasFrontMatter: Bool

    var name: String? { fields["name"] }
    var description: String? { fields["description"] }
    var disableModelInvocation: Bool {
        let v = (fields["disable-model-invocation"] ?? fields["disable_model_invocation"] ?? "").lowercased()
        return v == "true" || v == "yes" || v == "1" || v == "on"
    }
}

enum LumoSkillFrontMatterParser {
    static func parse(_ raw: String) -> LumoSkillFrontMatter {
        var text = raw
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n")
        guard let first = lines.first,
              first.trimmingCharacters(in: .whitespaces) == "---" else {
            return LumoSkillFrontMatter(fields: [:], body: text.trimmingCharacters(in: .whitespacesAndNewlines), hasFrontMatter: false)
        }
        // 只找「第二个」结束行；找不到就整篇当正文，绝不吞内容。
        var close = -1
        var i = 1
        while i < lines.count {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t == "---" || t == "..." { close = i; break }
            i += 1
        }
        guard close > 0 else {
            return LumoSkillFrontMatter(fields: [:], body: text.trimmingCharacters(in: .whitespacesAndNewlines), hasFrontMatter: false)
        }
        var fields: [String: String] = [:]
        var head = Array(lines[1..<close])
        var idx = 0
        while idx < head.count {
            let line = head[idx]
            idx += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard !key.isEmpty, !key.contains(" ") else { continue }
            var value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            // 折叠/字面量块：>、>-、|、|- 后面跟缩进行
            if value == ">" || value == ">-" || value == ">+" || value == "|" || value == "|-" || value == "|+" {
                let folded = value.hasPrefix(">")
                var block: [String] = []
                while idx < head.count {
                    let nxt = head[idx]
                    if nxt.hasPrefix(" ") || nxt.hasPrefix("\t") {
                        block.append(nxt.trimmingCharacters(in: .whitespaces))
                        idx += 1
                    } else if nxt.trimmingCharacters(in: .whitespaces).isEmpty {
                        block.append("")
                        idx += 1
                    } else {
                        break
                    }
                }
                while let last = block.last, last.isEmpty { block.removeLast() }
                value = block.joined(separator: folded ? " " : "\n")
            } else {
                value = unquote(value)
            }
            fields[key] = value
        }
        let bodyLines = close + 1 < lines.count ? Array(lines[(close + 1)...]) : []
        let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return LumoSkillFrontMatter(fields: fields, body: body, hasFrontMatter: true)
    }

    static func unquote(_ v: String) -> String {
        guard v.count >= 2 else { return v }
        let first = v.first!, last = v.last!
        guard (first == "\"" && last == "\"") || (first == "'" && last == "'") else { return v }
        let inner = String(v.dropFirst().dropLast())
        if first == "\"" {
            return inner
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return inner.replacingOccurrences(of: "''", with: "'")
    }
}

// MARK: - 技能包模型

enum LumoSkillOrigin: Hashable, Sendable {
    case builtin
    case github(owner: String, repo: String, ref: String, path: String)
    case zip(String)
    case folder(String)
    case paste

    var label: String {
        switch self {
        case .builtin: return "内置 Emil 设计技能包（离线）"
        case .github(let owner, let repo, let ref, let path):
            let base = "github.com/\(owner)/\(repo)"
            let tail = path.isEmpty ? "" : "/\(path)"
            return "\(base)@\(ref.isEmpty ? "HEAD" : ref)\(tail)"
        case .zip(let name): return "ZIP：\(name)"
        case .folder(let name): return "文件夹：\(name)"
        case .paste: return "粘贴的 SKILL.md"
        }
    }

    var isRemote: Bool {
        if case .github = self { return true }
        return false
    }
}

struct LumoSkillAsset: Identifiable, Hashable, Sendable {
    /// 相对技能目录的路径（如 RECIPES.md、references/a.md）
    let path: String
    let bytes: Int
    let text: String
    var id: String { path }
}

struct LumoSkillSkip: Identifiable, Hashable, Sendable {
    let path: String
    let reason: String
    var id: String { path + "|" + reason }
}

struct LumoSkillCandidate: Identifiable, Hashable, Sendable {
    /// 最终目录名（已洗过、包内已去重）
    let dir: String
    /// 显示名（front matter 的 name，没有就用目录名）——可能重复，不用于路径
    let displayName: String
    let summary: String
    let mainText: String
    let assets: [LumoSkillAsset]
    let skipped: [LumoSkillSkip]
    let disableModelInvocation: Bool

    var id: String { dir }
    var fileCount: Int { 1 + assets.count }
    var totalBytes: Int { mainText.utf8.count + assets.reduce(0) { $0 + $1.bytes } }
    var assetNames: [String] { assets.map { $0.path } }
}

struct LumoSkillBundle: Identifiable, Hashable, Sendable {
    let source: String
    let origin: LumoSkillOrigin
    let licenseNote: String
    let notes: [String]
    let candidates: [LumoSkillCandidate]
    var id: String { origin.label + "|" + source }

    var totalBytes: Int { candidates.reduce(0) { $0 + $1.totalBytes } }
}

// MARK: - 组织器：把读到的文件组装成候选技能（纯内存、纯文本）

struct LumoSkillEntry: Sendable {
    /// 原始目录名（还没洗）
    let dir: String
    /// 相对该技能目录的路径 → 已读到的字节
    let files: [String: Data]
}

enum LumoSkillAssembler {

    static func assemble(source: String,
                         origin: LumoSkillOrigin,
                         entries: [LumoSkillEntry],
                         notes: [String],
                         licenseNote: String = "") -> LumoSkillBundle {
        var out: [LumoSkillCandidate] = []
        var allNotes = notes
        var taken = Set<String>()
        var skippedCount = 0

        for entry in entries.sorted(by: { $0.dir.localizedCaseInsensitiveCompare($1.dir) == .orderedAscending }) {
            if out.count >= LumoSkillLimits.maxSkillsPerBundle {
                allNotes.append("超过 \(LumoSkillLimits.maxSkillsPerBundle) 个技能，后面的没有收录")
                break
            }
            // 主文件：目录根下的 SKILL.md（大小写不敏感）
            guard let mainKey = entry.files.keys.first(where: { !$0.contains("/") && LumoSkillText.isMainFile($0) }),
                  let mainData = entry.files[mainKey] else {
                allNotes.append("「\(entry.dir)」里没有 SKILL.md，跳过")
                continue
            }
            guard let mainText = LumoSkillText.decode(mainData),
                  mainData.count <= LumoSkillLimits.maxFileBytes,
                  !mainData.contains(0) else {
                allNotes.append("「\(entry.dir)」的 SKILL.md 不是 UTF-8 文本或太大，跳过")
                continue
            }
            let fm = LumoSkillFrontMatterParser.parse(mainText)
            let declared = fm.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let leaf = (entry.dir as NSString).lastPathComponent
            guard let dir = LumoSkillName.safeDir(leaf) ?? LumoSkillName.safeDir(declared) else {
                allNotes.append("「\(entry.dir)」的名字洗不出安全的目录名，跳过")
                continue
            }
            let uniqueDir = LumoSkillName.unique(dir, taken: taken)
            taken.insert(uniqueDir)

            var assets: [LumoSkillAsset] = []
            var skipped: [LumoSkillSkip] = []
            var budget = LumoSkillLimits.maxSkillBytes - mainText.utf8.count

            for key in entry.files.keys.sorted() where key != mainKey {
                let data = entry.files[key] ?? Data()
                if let why = LumoSkillText.rejectionReason(path: key, data: data, allowMain: false) {
                    skipped.append(LumoSkillSkip(path: key, reason: why))
                    continue
                }
                guard assets.count < LumoSkillLimits.maxFilesPerSkill else {
                    skipped.append(LumoSkillSkip(path: key, reason: "超过单个技能 \(LumoSkillLimits.maxFilesPerSkill) 个文件的上限"))
                    continue
                }
                guard data.count <= budget else {
                    skipped.append(LumoSkillSkip(path: key, reason: "超过单个技能 \(LumoSkillLimits.maxSkillBytes) 字节的总上限"))
                    continue
                }
                guard let text = LumoSkillText.decode(data) else {
                    skipped.append(LumoSkillSkip(path: key, reason: "不是 UTF-8 文本"))
                    continue
                }
                budget -= data.count
                assets.append(LumoSkillAsset(path: key, bytes: data.count, text: text))
            }
            skippedCount += skipped.count
            let display = declared.isEmpty ? uniqueDir : declared
            out.append(LumoSkillCandidate(dir: uniqueDir,
                                          displayName: display,
                                          summary: fm.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                          mainText: mainText,
                                          assets: assets,
                                          skipped: skipped,
                                          disableModelInvocation: fm.disableModelInvocation))
        }

        if skippedCount > 0 {
            allNotes.append("共跳过 \(skippedCount) 个文件（脚本 / 二进制 / 超限 / 隐藏文件，都不读取）")
        }
        if entries.isEmpty {
            allNotes.append("没有找到含 SKILL.md 的技能目录")
        }
        return LumoSkillBundle(source: source, origin: origin, licenseNote: licenseNote,
                               notes: allNotes, candidates: out)
    }

    /// 从路径清单里挑出技能目录：每个 SKILL.md 所在目录算一个技能。
    /// 只返回相对路径，不读内容——调用方先看清单再决定读哪些。
    static func skillDirs(in paths: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for raw in paths {
            guard let p = LumoSkillPath.normalize(raw) else { continue }
            guard LumoSkillText.isMainFile(p) else { continue }
            let dir = (p as NSString).deletingLastPathComponent
            if dir.isEmpty { out["."] = p } else { out[dir] = p }
        }
        return out
    }

    /// 判断一个路径是否落在某个技能目录里（含子目录），返回该技能目录；根目录技能用 "."。
    static func ownerDir(of path: String, dirs: [String]) -> String? {
        var best: String?
        for d in dirs {
            if d == "." {
                if best == nil { best = "." }
                continue
            }
            if path == d { best = d; continue }
            if path.hasPrefix(d + "/") {
                if best == nil || d.count > (best ?? "").count { best = d }
            }
        }
        return best
    }

    /// 从 SKILL.md 里摘出一行短说明（front matter 没有 description 时用）。
    static func fallbackSummary(body: String) -> String {
        for line in body.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") || t.hasPrefix("---") { continue }
            return String(t.prefix(120))
        }
        return ""
    }
}
