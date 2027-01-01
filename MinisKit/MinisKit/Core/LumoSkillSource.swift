import Foundation

// MARK: - Lumo 技能来源：GitHub 公开仓库 / 目录、ZIP、本地文件夹、内置 Emil 包
//
// 边界：
// 1. 只走 https，只访问 api.github.com / raw.githubusercontent.com；
//    网络会话统一来自 LumoNetworkPolicy.session(scope: "web")（跟随 App 的网络路由设置）。
// 2. 只下文本文件（SKILL.md 与白名单扩展名），先看清单里的大小再下载，单文件 / 整包都有上限。
// 3. 不 clone 仓库、不跑 git / npx / 任何命令，不写 ~/.claude 之类的系统目录；
//    下载的字节只能是文本 → 候选技能 → 用户勾选 → 写进 App 自己的 skills/。
// 4. ZIP 解压一律复用 Sideload/ZipReader.swift：先看条目元数据（大小、压缩比、压缩方式），
//    只解压确实是某个技能目录里的文本文件，避免 zip bomb 与无谓的解压。
// 5. 符号链接（git mode 120000 / 文件夹里的 symlink）与子模块（160000）一律跳过。

enum LumoSkillSourceError: LocalizedError {
    case badURL(String)
    case unsupported(String)
    case network(String)
    case http(Int, String)
    case tooLarge(String)
    case zip(String)
    case empty(String)
    case missingResource(String)

    var errorDescription: String? {
        switch self {
        case .badURL(let s): return "链接看不懂：\(s)"
        case .unsupported(let s): return s
        case .network(let s): return "网络请求失败：\(s)"
        case .http(let code, let what):
            switch code {
            case 403, 429: return "GitHub 限流了（HTTP \(code)，未登录的 API 每小时 60 次）。等一会儿再试，或把仓库打包成 ZIP 用「选择 ZIP」。\(what)"
            case 404: return "仓库或目录不存在（HTTP 404），确认它是公开仓库：\(what)"
            default: return "HTTP \(code)：\(what)"
            }
        case .tooLarge(let s): return s
        case .zip(let s): return "ZIP 解不开：\(s)"
        case .empty(let s): return s
        case .missingResource(let s): return s
        }
    }
}

struct LumoGitHubRef: Equatable, Hashable, Sendable {
    let owner: String
    let repo: String
    /// "" 表示用仓库默认分支
    let ref: String
    /// "" 表示仓库根；可以指向 skills 目录之类的子目录
    let path: String
}

enum LumoGitHubURL {
    static let hosts: Set<String> = ["github.com", "www.github.com"]

    /// 只认 https://github.com/<owner>/<repo>[/tree/<ref>[/<子目录>]]
    /// 分支名带 `/` 的情况这里按「第一段是 ref、其余是子目录」处理；遇到这种仓库请改用 ZIP。
    static func parse(_ raw: String) -> LumoGitHubRef? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.contains("://") == false { s = "https://" + s }
        guard let comps = URLComponents(string: s),
              let scheme = comps.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = comps.host?.lowercased(), hosts.contains(host) else { return nil }
        let parts = comps.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else { return nil }
        let owner = parts[0]
        var repo = parts[1]
        if repo.lowercased().hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        guard isSafeAtom(owner), isSafeAtom(repo) else { return nil }
        if parts.count >= 4, parts[2] == "tree" || parts[2] == "blob" {
            let ref = parts[3]
            guard isSafeAtom(ref) else { return nil }
            let path = parts.count > 4 ? parts[4...].joined(separator: "/") : ""
            return LumoGitHubRef(owner: owner, repo: repo, ref: ref, path: path)
        }
        return LumoGitHubRef(owner: owner, repo: repo, ref: "", path: "")
    }

    /// 只允许字母数字与 . _ -，且不能是 . / ..
    static func isSafeAtom(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 100, s != ".", s != "..", !s.contains("..") else { return false }
        for u in s.unicodeScalars {
            let ok = (u.value >= 48 && u.value <= 57) || (u.value >= 65 && u.value <= 90)
                || (u.value >= 97 && u.value <= 122) || u == "-" || u == "_" || u == "."
            if !ok { return false }
        }
        return true
    }
}

enum LumoSkillFetcher {
    static let userAgent = "LumoSkillImporter/1.0 (iOS; read-only text import)"
    static let builtinResource = "EmilSkills"

    static func webSession() -> URLSession {
        LumoNetworkPolicy.session(scope: "web")
    }

    // MARK: HTTP 小工具

    private static func encodePath(_ path: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return path.split(separator: "/", omittingEmptySubsequences: false).map { seg in
            String(seg).addingPercentEncoding(withAllowedCharacters: allowed) ?? String(seg)
        }.joined(separator: "/")
    }

    private static func get(_ url: URL, accept: String, maxBytes: Int) async throws -> Data {
        guard url.scheme?.lowercased() == "https" else {
            throw LumoSkillSourceError.badURL("只允许 https")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 25
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await webSession().data(for: req)
        } catch {
            throw LumoSkillSourceError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw LumoSkillSourceError.network("没有收到 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LumoSkillSourceError.http(http.statusCode, url.absoluteString)
        }
        guard data.count <= maxBytes else {
            throw LumoSkillSourceError.tooLarge("\(url.lastPathComponent) 超过 \(maxBytes) 字节上限，没有读完")
        }
        return data
    }

    // MARK: GitHub

    static func defaultBranch(owner: String, repo: String) async throws -> String {
        let url = URL(string: "https://api.github.com/repos/\(encodePath(owner))/\(encodePath(repo))")!
        let data = try await get(url, accept: "application/vnd.github+json", maxBytes: 1_000_000)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let branch = obj["default_branch"] as? String else {
            throw LumoSkillSourceError.empty("读不到仓库的默认分支")
        }
        return branch
    }

    struct TreeBlob {
        let path: String
        let size: Int
        let mode: String
    }

    static func tree(owner: String, repo: String, ref: String) async throws -> (blobs: [TreeBlob], truncated: Bool) {
        let url = URL(string: "https://api.github.com/repos/\(encodePath(owner))/\(encodePath(repo))/git/trees/\(encodePath(ref))?recursive=1")!
        let data = try await get(url, accept: "application/vnd.github+json", maxBytes: 16 * 1024 * 1024)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["tree"] as? [[String: Any]] else {
            throw LumoSkillSourceError.empty("读不到仓库的目录树")
        }
        var blobs: [TreeBlob] = []
        for item in arr {
            guard (item["type"] as? String) == "blob" else { continue }
            guard let p = item["path"] as? String else { continue }
            let size = (item["size"] as? NSNumber)?.intValue ?? 0
            let mode = (item["mode"] as? String) ?? ""
            blobs.append(TreeBlob(path: p, size: size, mode: mode))
        }
        return (blobs, (obj["truncated"] as? Bool) ?? false)
    }

    static func rawFile(owner: String, repo: String, ref: String, path: String, maxBytes: Int) async throws -> Data {
        let url = URL(string: "https://raw.githubusercontent.com/\(encodePath(owner))/\(encodePath(repo))/\(encodePath(ref))/\(encodePath(path))")!
        return try await get(url, accept: "text/plain", maxBytes: maxBytes)
    }

    /// 预检一个 GitHub 仓库 / 子目录：只下载技能目录里的文本文件，不执行任何东西。
    static func githubBundle(_ r: LumoGitHubRef) async throws -> LumoSkillBundle {
        var notes: [String] = []
        let ref = r.ref.isEmpty ? try await defaultBranch(owner: r.owner, repo: r.repo) : r.ref
        let t = try await tree(owner: r.owner, repo: r.repo, ref: ref)
        guard !t.truncated else {
            throw LumoSkillSourceError.unsupported("这个仓库太大，GitHub 的目录树被截断了。请改用「选择 ZIP」导入仓库压缩包。")
        }

        let prefix = r.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var licenseNote = ""

        // 1) 清单：只留下安全路径、确实是 blob 的条目
        var entries: [String: TreeBlob] = [:]      // 规范化路径 → blob
        var skippedCount = 0
        for b in t.blobs {
            if b.mode == "120000" || b.mode == "160000" {
                skippedCount += 1               // 符号链接 / 子模块：不跟
                continue
            }
            guard let p = LumoSkillPath.normalize(b.path) else {
                skippedCount += 1
                continue
            }
            if !prefix.isEmpty {
                if p == prefix || p.hasPrefix(prefix + "/") == false { continue }
            }
            entries[p] = b
        }
        // LICENSE 只在仓库根找，用来在预检里写一句许可说明（只读，不安装）
        if prefix.isEmpty || prefix == "." {
            for cand in ["LICENSE", "LICENSE.md", "LICENSE.txt", "COPYING"] {
                if let b = entries[cand], b.size > 0, b.size <= 64 * 1024,
                   let data = try? await rawFile(owner: r.owner, repo: r.repo, ref: ref, path: cand, maxBytes: 64 * 1024),
                   let text = LumoSkillText.decode(data) {
                    let upper = text.uppercased()
                    licenseNote = upper.contains("MIT LICENSE") || upper.contains("PERMISSION IS HEREBY GRANTED")
                        ? "仓库含 \(cand)：MIT 许可（只读确认，不安装）"
                        : "仓库含 \(cand)：许可见原文（只读确认，不安装）"
                    break
                }
            }
        }

        // 2) 技能目录
        let dirs = LumoSkillAssembler.skillDirs(in: Array(entries.keys))
        guard !dirs.isEmpty else {
            throw LumoSkillSourceError.empty("这个位置（\(r.owner)/\(r.repo)\(prefix.isEmpty ? "" : "/" + prefix)）没找到任何含 SKILL.md 的技能目录")
        }

        // 3) 只下载技能目录里的文本文件（先看清单里的大小）
        var out: [LumoSkillEntry] = []
        var inflatedTotal = 0
        var tooBig = 0
        var nonText = 0
        for (dir, _) in dirs.sorted(by: { $0.key < $1.key }).prefix(LumoSkillLimits.maxSkillsPerBundle) {
            var files: [String: Data] = [:]
            var fileCount = 0
            var skillBytes = 0
            for key in entries.keys.sorted() {
                guard let owner = LumoSkillAssembler.ownerDir(of: key, dirs: Array(dirs.keys)), owner == dir else { continue }
                let blob = entries[key]!
                if blob.size > LumoSkillLimits.maxFileBytes { tooBig += 1; continue }
                let rel = dir == "." ? key : String(key.dropFirst(dir.count + 1))
                let isMain = !rel.contains("/") && LumoSkillText.isMainFile(rel)
                if !isMain && !LumoSkillText.isAllowedExtension(rel) { nonText += 1; continue }
                guard fileCount < LumoSkillLimits.maxFilesPerSkill + 1 else { continue }
                guard skillBytes + blob.size <= LumoSkillLimits.maxSkillBytes else { tooBig += 1; continue }
                guard inflatedTotal + blob.size <= LumoSkillLimits.maxBundleBytes else { continue }
                do {
                    let data = try await rawFile(owner: r.owner, repo: r.repo, ref: ref, path: key, maxBytes: LumoSkillLimits.maxFileBytes)
                    guard LumoSkillText.looksLikeText(data) else { nonText += 1; continue }
                    files[rel] = data
                    fileCount += 1
                    skillBytes += data.count
                    inflatedTotal += data.count
                } catch {
                    notes.append("\(key) 没下下来：\(error.localizedDescription)")
                }
            }
            out.append(LumoSkillEntry(dir: dir == "." ? (r.path.isEmpty ? "\(r.repo)" : prefix) : dir, files: files))
        }
        if tooBig > 0 { notes.append("\(tooBig) 个文件超过大小上限，未读取") }
        if nonText > 0 { notes.append("\(nonText) 个非文本文件（脚本 / 二进制 / 图片）已跳过") }
        if skippedCount > 0 { notes.append("\(skippedCount) 个不安全路径或符号链接已跳过") }

        let origin = LumoSkillOrigin.github(owner: r.owner, repo: r.repo, ref: ref, path: prefix)
        return LumoSkillAssembler.assemble(source: "github.com/\(r.owner)/\(r.repo)\(prefix.isEmpty ? "" : "/" + prefix)",
                                           origin: origin,
                                           entries: out,
                                           notes: notes,
                                           licenseNote: licenseNote)
    }

    // MARK: ZIP（复用 Sideload/ZipReader）

    /// 从一个 ZIP 的字节里预检技能。只解压「技能目录里的文本文件」，其它一律不解压。
    static func zipBundle(data: Data, name: String, origin: LumoSkillOrigin) throws -> LumoSkillBundle {
        guard data.count <= LumoSkillLimits.maxZipFileBytes else {
            throw LumoSkillSourceError.tooLarge("ZIP 超过 \(LumoSkillLimits.maxZipFileBytes / 1024 / 1024) MB，不处理")
        }
        let reader: ZipReader
        do {
            reader = try ZipReader(data: data)
        } catch {
            throw LumoSkillSourceError.zip(error.localizedDescription)
        }
        let all = reader.entries
        guard all.count <= LumoSkillLimits.maxZipEntries else {
            throw LumoSkillSourceError.zip("条目太多（\(all.count) 个，上限 \(LumoSkillLimits.maxZipEntries)），疑似压缩炸弹")
        }

        var notes: [String] = []
        // 1) 只看元数据：哪些条目能当候选（目录项、隐藏文件、异常压缩比、超大文件都排除）
        var candidates: [String: ZipEntry] = [:]     // 规范化路径 → 条目
        var suspect = 0
        var tooBig = 0
        var skipped = 0
        for e in all {
            if e.name.hasSuffix("/") { continue }
            guard let p = LumoSkillPath.normalize(e.name) else { skipped += 1; continue }
            if p.hasPrefix("__MACOSX/") { skipped += 1; continue }
            if e.method != 0 && e.method != 8 { skipped += 1; continue }
            if e.uncompressedSize > LumoSkillLimits.maxFileBytes { tooBig += 1; continue }
            if e.uncompressedSize > 64 * 1024 {
                let ratio = e.uncompressedSize / max(e.compressedSize, 1)
                if ratio > LumoSkillLimits.maxZipRatio { suspect += 1; continue }
            }
            candidates[p] = e
        }
        if suspect > 0 { notes.append("\(suspect) 个条目的压缩比异常（疑似 zip bomb），没有解压") }
        if tooBig > 0 { notes.append("\(tooBig) 个条目超过单文件上限，没有解压") }

        let dirs = LumoSkillAssembler.skillDirs(in: Array(candidates.keys))
        guard !dirs.isEmpty else {
            throw LumoSkillSourceError.empty("这个 ZIP 里没找到任何含 SKILL.md 的技能目录")
        }

        // 2) 只解压必要文件，且解压总量受控
        var out: [LumoSkillEntry] = []
        var inflated = 0
        var nonText = 0
        for (dir, _) in dirs.sorted(by: { $0.key < $1.key }).prefix(LumoSkillLimits.maxSkillsPerBundle) {
            var files: [String: Data] = [:]
            var skillBytes = 0
            for key in candidates.keys.sorted() {
                guard LumoSkillAssembler.ownerDir(of: key, dirs: Array(dirs.keys)) == dir else { continue }
                guard let e = candidates[key] else { continue }
                let rel = dir == "." ? key : String(key.dropFirst(dir.count + 1))
                let isMain = !rel.contains("/") && LumoSkillText.isMainFile(rel)
                if !isMain && !LumoSkillText.isAllowedExtension(rel) { nonText += 1; continue }
                guard files.count < LumoSkillLimits.maxFilesPerSkill + 1 else { continue }
                guard skillBytes + e.uncompressedSize <= LumoSkillLimits.maxSkillBytes else { continue }
                guard inflated + e.uncompressedSize <= LumoSkillLimits.maxZipInflatedBytes else {
                    notes.append("解压总量到上限了，剩下的文件没有读")
                    break
                }
                do {
                    let d = try reader.data(for: e.name)
                    guard d.count <= LumoSkillLimits.maxFileBytes else { tooBig += 1; continue }
                    guard LumoSkillText.looksLikeText(d) else { nonText += 1; continue }
                    files[rel] = d
                    skillBytes += d.count
                    inflated += d.count
                } catch {
                    notes.append("\(key) 解压失败：\(error.localizedDescription)")
                }
            }
            out.append(LumoSkillEntry(dir: dir, files: files))
        }
        if nonText > 0 { notes.append("\(nonText) 个非文本文件（脚本 / 二进制 / 图片）已跳过") }
        if skipped > 0 { notes.append("\(skipped) 个不安全路径或不支持的条目已跳过") }

        // LICENSE：只读确认许可，不安装（只看浅层路径，最多 3 段）
        var licenseNote = ""
        let licenseNames: Set<String> = ["license", "license.md", "license.txt", "copying"]
        for key in candidates.keys.sorted() {
            let parts = key.split(separator: "/")
            guard parts.count >= 1, parts.count <= 3,
                  let last = parts.last, licenseNames.contains(String(last).lowercased()) else { continue }
            guard let e = candidates[key], let d = try? reader.data(for: e.name),
                  let text = LumoSkillText.decode(d) else { continue }
            let upper = text.uppercased()
            licenseNote = upper.contains("MIT LICENSE") || upper.contains("PERMISSION IS HEREBY GRANTED")
                ? "包内含 \(key)：MIT 许可（只读确认，不安装）"
                : "包内含 \(key)：许可见原文（只读确认，不安装）"
            break
        }

        return LumoSkillAssembler.assemble(source: name, origin: origin, entries: out, notes: notes, licenseNote: licenseNote)
    }

    /// 用户从「文件」里选的 ZIP（系统已复制副本，直接读）
    static func zipBundle(url: URL) throws -> LumoSkillBundle {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
        if values?.isSymbolicLink == true { throw LumoSkillSourceError.badURL("这是符号链接，不读取") }
        if let size = values?.fileSize, size > LumoSkillLimits.maxZipFileBytes {
            throw LumoSkillSourceError.tooLarge("ZIP 超过 \(LumoSkillLimits.maxZipFileBytes / 1024 / 1024) MB，不处理")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw LumoSkillSourceError.zip("读不到文件：\(error.localizedDescription)")
        }
        let name = url.lastPathComponent
        return try zipBundle(data: data, name: name, origin: .zip(name))
    }

    // MARK: 本地文件夹（用户自己选的目录，只读文本）

    static func folderBundle(url: URL) throws -> LumoSkillBundle {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let base = url.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: base.path, isDirectory: &isDir), isDir.boolValue else {
            throw LumoSkillSourceError.badURL("不是文件夹")
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let en = fm.enumerator(at: base, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            throw LumoSkillSourceError.empty("读不到这个文件夹")
        }
        var notes: [String] = []
        var map: [String: URL] = [:]
        var sizes: [String: Int] = [:]
        var symlinks = 0
        var tooBig = 0
        var nonText = 0
        for case let u as URL in en {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isSymbolicLink == true { symlinks += 1; en.skipDescendants(); continue }
            guard v?.isRegularFile == true else { continue }
            let rel = RevisionFiles.relativePath(of: u, under: base)
            guard let p = LumoSkillPath.normalize(rel) else { continue }
            if p.hasPrefix("__MACOSX/") { continue }
            let size = v?.fileSize ?? 0
            if size > LumoSkillLimits.maxFileBytes { tooBig += 1; continue }
            let isMain = LumoSkillText.isMainFile(p)
            if !isMain && !LumoSkillText.isAllowedExtension(p) { nonText += 1; continue }
            map[p] = u
            sizes[p] = size
        }
        let dirs = LumoSkillAssembler.skillDirs(in: Array(map.keys))
        guard !dirs.isEmpty else {
            throw LumoSkillSourceError.empty("这个文件夹里没找到任何含 SKILL.md 的技能目录（可以先选它上一级，或直接选技能目录）")
        }
        var out: [LumoSkillEntry] = []
        var total = 0
        for (dir, _) in dirs.sorted(by: { $0.key < $1.key }).prefix(LumoSkillLimits.maxSkillsPerBundle) {
            var files: [String: Data] = [:]
            var skillBytes = 0
            for key in map.keys.sorted() {
                guard LumoSkillAssembler.ownerDir(of: key, dirs: Array(dirs.keys)) == dir else { continue }
                guard let u = map[key] else { continue }
                let rel = dir == "." ? key : String(key.dropFirst(dir.count + 1))
                let isMain = !rel.contains("/") && LumoSkillText.isMainFile(rel)
                if !isMain && !LumoSkillText.isAllowedExtension(rel) { continue }
                guard files.count < LumoSkillLimits.maxFilesPerSkill + 1 else { continue }
                let declared = sizes[key] ?? 0
                guard skillBytes + declared <= LumoSkillLimits.maxSkillBytes else { tooBig += 1; continue }
                guard total + declared <= LumoSkillLimits.maxBundleBytes else { continue }
                guard let d = try? Data(contentsOf: u), d.count <= LumoSkillLimits.maxFileBytes,
                      LumoSkillText.looksLikeText(d) else { nonText += 1; continue }
                files[rel] = d
                skillBytes += d.count
                total += d.count
            }
            out.append(LumoSkillEntry(dir: dir, files: files))
        }
        if symlinks > 0 { notes.append("\(symlinks) 个符号链接已跳过") }
        if tooBig > 0 { notes.append("\(tooBig) 个文件超过大小上限，未读取") }
        if nonText > 0 { notes.append("\(nonText) 个非文本文件已跳过") }
        let name = base.lastPathComponent
        return LumoSkillAssembler.assemble(source: "文件夹：\(name)", origin: .folder(name),
                                           entries: out, notes: notes, licenseNote: "")
    }

    // MARK: 内置 Emil 设计技能包（离线，不联网）

    /// 读取 App 包里的 EmilSkills.zip（包结构：skills/<name>/SKILL.md 及同级参考文档）。
    static func builtinBundle() throws -> LumoSkillBundle {
        guard let url = Bundle.main.url(forResource: builtinResource, withExtension: "zip") else {
            throw LumoSkillSourceError.missingResource("这个构建里没有内置的 \(builtinResource).zip，可以改用 GitHub 链接或「选择 ZIP」")
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw LumoSkillSourceError.missingResource("读不到内置的 \(builtinResource).zip")
        }
        return try zipBundle(data: data, name: "\(builtinResource).zip", origin: .builtin)
    }

    /// 从粘贴的 SKILL.md 文本出一个候选（不落盘，走预检）
    static func pasteBundle(text: String, name: String) -> LumoSkillBundle {
        let raw = Locale(identifier: "en_US_POSIX")   // 占位，避免误用本地化数字格式
        _ = raw
        let fm = LumoSkillFrontMatterParser.parse(text)
        let display = (fm.name ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = LumoSkillName.safeDir(display) ?? LumoSkillName.safeDir(name) ?? "pasted-skill"
        let file = fm.hasFrontMatter ? "SKILL.md" : text
        let data = Data((file + (fm.hasFrontMatter ? "" : "\n")).utf8)
        _ = data
        // 交给组织器统一判断（大小、UTF-8、命名）
        let normalizedMain = fm.hasFrontMatter ? text : "---\nname: \(dir)\n---\n\n\(text)"
        let entry = LumoSkillEntry(dir: dir, files: ["SKILL.md": Data(normalizedMain.utf8)])
        return LumoSkillAssembler.assemble(source: "粘贴文本", origin: .paste, entries: [entry],
                                           notes: ["粘贴内容按纯文本处理，不会执行其中任何命令"], licenseNote: "")
    }
}
