import CryptoKit
import Foundation

// MARK: - 命令文档（help / which / 自检的单一数据源）
//
// 内置解释器（ConsoleInterpreter）直接操作 App 的 Documents/work 目录，
// 不再依赖 washm WASM 的内存文件系统：主机与解释器看到的是同一批真实文件，
// 写出来的文件在「工作区」里立刻可见，反之亦然。
//
// 设计原则：
// 1. 只实现明确列出的命令；没实现的一律返回 "error: ..."，绝不假装成功。
// 2. 所有路径都必须落在 work 根目录内（含 `..`、绝对路径、符号链接逃逸）。
// 3. 不做隐式破坏：rm 拒绝删目录（除非 -r）、拒绝删根；cp/mv 拒绝覆盖已存在目标（除非 -f）。
// 4. 不接受复合 shell：`;` `&&` `||` `$(...)` 反引号 子 shell 变量展开 `<` 输入重定向 等
//    直接报错，而不是把 `a && b` 当成名命令名去瞎猜。

enum ConsoleDocs {
    struct Entry {
        let cmd: String
        let usage: String
        let note: String
    }

    struct Group {
        let title: String
        let entries: [Entry]
        var notes: [String] = []
    }

    static let groups: [Group] = [
        Group(title: "文件", entries: [
            Entry(cmd: "ls", usage: "ls [-a] [-l] [目录]", note: "列目录，目录带 / 结尾"),
            Entry(cmd: "cd", usage: "cd [目录]", note: "切换当前目录（不能超出 work/）"),
            Entry(cmd: "pwd", usage: "pwd", note: "打印当前目录"),
            Entry(cmd: "cat", usage: "cat <文件>…", note: "读文本；超长自动截断"),
            Entry(cmd: "head", usage: "head [-n 行数] <文件>", note: "前 N 行，默认 10"),
            Entry(cmd: "tail", usage: "tail [-n 行数] <文件>", note: "后 N 行，默认 10"),
            Entry(cmd: "wc", usage: "wc [-l|-w|-c] <文件>", note: "行数/词数/字节数"),
            Entry(cmd: "mkdir", usage: "mkdir <目录>…", note: "递归创建目录"),
            Entry(cmd: "touch", usage: "touch <文件>", note: "创建空文件（不截断已有内容）"),
            Entry(cmd: "rm", usage: "rm [-r] [-f] <路径>…", note: "删文件；删目录必须 -r"),
            Entry(cmd: "cp", usage: "cp [-f] <源> <目标>", note: "目标已存在需 -f"),
            Entry(cmd: "mv", usage: "mv [-f] <源> <目标>", note: "目标已存在需 -f"),
            Entry(cmd: "find", usage: "find [目录] [-name 关键词]", note: "按名字找文件"),
            Entry(cmd: "tree", usage: "tree [目录]", note: "目录树"),
            Entry(cmd: "stat", usage: "stat <路径>", note: "大小/类型/修改时间"),
            Entry(cmd: "du", usage: "du [目录]", note: "占用字节"),
            Entry(cmd: "df", usage: "df", note: "沙盒剩余空间"),
            Entry(cmd: "diff", usage: "diff <文件1> <文件2>", note: "逐行比较"),
        ], notes: [
            "echo 文本 > 文件      覆盖写入（仅 work/ 内，自动建父目录）",
            "echo 文本 >> 文件     追加写入",
            "cmd1 | cmd2          管道，支持 grep wc head tail sort uniq tr cat echo",
        ]),
        Group(title: "文本", entries: [
            Entry(cmd: "echo", usage: "echo <文本…>", note: "输出参数"),
            Entry(cmd: "grep", usage: "grep [-i] [-n] [-v] [-c] <模式> <文件>…", note: "子串匹配"),
            Entry(cmd: "sed", usage: "sed 's/旧/新/[g]' <文件>", note: "替换，不写回文件"),
            Entry(cmd: "sort", usage: "sort <文件>", note: "排序行"),
            Entry(cmd: "uniq", usage: "uniq <文件>", note: "相邻去重"),
            Entry(cmd: "tr", usage: "tr <源字符> <目标字符> <文件>", note: "字符映射"),
            Entry(cmd: "base64", usage: "base64 [-d] <文件>", note: "编解码"),
            Entry(cmd: "sha256sum", usage: "sha256sum <文件>", note: "摘要"),
            Entry(cmd: "md5", usage: "md5 <文件>", note: "摘要"),
        ]),
        Group(title: "脚本与变量", entries: [
            Entry(cmd: "sh", usage: "sh <脚本.sh>", note: "逐行执行 work/ 内的脚本"),
            Entry(cmd: "export", usage: "export K=V / export", note: "设置或列出变量，用 $K 引用"),
            Entry(cmd: "js", usage: "js <代码>", note: "JavaScriptCore 求值（显式执行）"),
            Entry(cmd: "python", usage: "python <代码> | python x.py", note: "Pyodide CPython（显式执行）"),
        ], notes: [
            "scripts/ 里已有脚本请用 script_run；sh 只跑 work/ 内文件",
        ]),
        Group(title: "其他", entries: [
            Entry(cmd: "curl", usage: "curl <url>", note: "HTTP GET"),
            Entry(cmd: "date", usage: "date", note: "当前时间"),
            Entry(cmd: "env", usage: "env", note: "环境信息"),
            Entry(cmd: "which", usage: "which <命令>", note: "命令是否内置"),
            Entry(cmd: "clear", usage: "clear", note: "清屏"),
            Entry(cmd: "selftest", usage: "selftest", note: "在临时目录跑一遍内置回归自检"),
            Entry(cmd: "help", usage: "help", note: "本帮助"),
        ]),
    ]

    /// 解释器实际实现的命令（help、which、自检与 switch 分支必须一致）
    static var builtinCommands: [String] {
        groups.flatMap { $0.entries.map(\.cmd) }
    }

    static func isBuiltin(_ name: String) -> Bool {
        builtinCommands.contains(name)
    }

    static func help() -> String {
        var out: [String] = ["Lumo Console — 内置解释器（直接读写 work/，与工作区实时同步）"]
        for g in groups {
            out.append("")
            out.append("—— \(g.title) ——")
            for e in g.entries {
                out.append("  " + e.usage.padding(toLength: max(34, e.usage.count + 2),
                                                withPad: " ", startingAt: 0) + e.note)
            }
            for n in g.notes { out.append("  · " + n) }
        }
        out.append("")
        out.append("不支持：复合 shell（; && || 反引号 $() 子 shell）、< 输入重定向、通配符 * 展开、后台 &。")
        out.append("以上写法会明确返回 error，而不是被当成普通命令执行。")
        return out.joined(separator: "\n")
    }
}

// MARK: - 内置解释器

@MainActor
final class ConsoleInterpreter {
    /// work 根目录（已解析符号链接）
    let root: URL
    /// 当前目录，逻辑路径（"/" 表示根，"/scripts" 表示 work/scripts）
    var cwd: String = "/"
    /// 变量（export 设置，$K 引用；仅在本次会话内有效）
    var vars: [String: String] = [:]

    private let fm = FileManager.default
    static let maxOutput = 48_000
    static let maxFindResults = 300

    init(root: URL) {
        let r = root.standardizedFileURL.resolvingSymlinksInPath()
        self.root = r
        try? fm.createDirectory(at: r, withIntermediateDirectories: true)
    }

    // MARK: 入口

    func run(_ line: String, depth: Int = 0) async -> String {
        let raw = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        if raw.contains("\u{0}") { return "error: 命令包含非法字符 NUL" }
        if depth > 8 { return "error: 脚本嵌套过深（>8 层）" }

        // 变量替换（只替换已定义变量，未定义的 $X 原样保留）
        let expanded = substituteVars(raw)

        // 变量替换之后再检查复合 shell 语法：此时 ${K} 已被替换掉，
        // 剩下的 ${ 说明用户写了没定义的花式展开，直接拒绝。
        if let bad = complexShellError(expanded) { return bad }

        // 重定向（> / >>）
        if let red = splitRedirect(expanded) {
            let out = await run(red.cmd, depth: depth + 1)
            if out.hasPrefix("error:") { return out }
            return writeRedirect(out, to: red.file, append: red.append)
        }

        // 管道
        if let stages = splitPipeline(expanded), stages.count >= 2 {
            var data = await run(stages[0], depth: depth + 1)
            if data.hasPrefix("error:") { return data }
            for stage in stages.dropFirst() {
                data = await pipeThrough(stage, data)
                if data.hasPrefix("error:") { return data }
            }
            return clip(data)
        }

        let parts = tokenize(expanded)
        guard let cmd = parts.first else { return "" }
        let args = Array(parts.dropFirst())

        var out = await dispatch(cmd, args, depth: depth)
        if out.count > Self.maxOutput {
            out = String(out.prefix(Self.maxOutput)) + "\n…（输出过长已截断，用 head/tail/grep 收窄）"
        }
        return out
    }

    // MARK: 分发

    private func dispatch(_ cmd: String, _ args: [String], depth: Int) async -> String {
        switch cmd {
        case "help": return ConsoleDocs.help()
        case "clear": return ""
        case "pwd": return cwd

        case "cd":
            let t = args.first ?? "/"
            guard let u = safeURL(t) else { return "error: cd: 路径超出工作目录（\(t)）" }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else {
                return "error: cd: 无此目录 \(t)（当前 \(cwd)）"
            }
            cwd = rel(u)
            return ""

        case "ls": return list(args)
        case "cat": return cat(args)
        case "head", "tail": return headTail(cmd, args)
        case "wc": return wc(args)
        case "mkdir": return mkdir(args)
        case "touch": return touch(args)
        case "rm": return remove(args)
        case "mv", "cp": return transfer(cmd, args)
        case "echo": return echo(args)
        case "grep": return grep(args, stdin: nil)
        case "sed": return sed(args)
        case "sort": return sortCmd(args)
        case "uniq": return uniqCmd(args)
        case "tr": return trCmd(args)
        case "base64": return base64Cmd(args)
        case "sha256sum", "md5": return hashCmd(cmd, args)
        case "find": return find(args)
        case "tree": return tree(args)
        case "stat": return stat(args)
        case "du": return du(args)
        case "df": return df()
        case "diff": return diff(args)
        case "which": return which(args)
        case "date": return dateString()
        case "env":
            return """
            cwd=\(cwd)
            root=work/
            platform=iOS
            shell=minishell-builtin (native, work/ 直连)
            """
        case "export", "set": return exportCmd(args)
        case "sh", "bash", "source", ".": return await script(args, depth: depth)
        case "js":
            let code = args.joined(separator: " ")
            guard !code.isEmpty else { return "error: 用法: js <代码>" }
            return await ToolRunner.shared.run(name: "js_eval",
                                              arguments: "{\"code\":\(jsonString(code))}")
        case "curl":
            guard let u = args.first(where: { !$0.hasPrefix("-") }) else {
                return "error: 用法: curl <url>"
            }
            return await ToolRunner.shared.run(name: "http_request",
                                              arguments: "{\"url\":\(jsonString(u))}")
        case "python", "py", "python3": return await python(args)
        case "selftest": return await selfTest()

        default:
            if isShellKeyword(cmd) {
                return "error: 不支持 shell 语法 \(cmd)（内置解释器不支持复合命令/子 shell/变量展开）"
            }
            if cmd.hasPrefix("./") || cmd.hasPrefix("/") {
                return "error: 不支持直接执行可执行文件 \(cmd)（内置解释器没有 ELF/脚本执行位）"
            }
            return "error: 不支持的命令 \(cmd)（help 查看支持列表；shell 脚本请用 script_run 或 sh <文件>）"
        }
    }

    private func isShellKeyword(_ c: String) -> Bool {
        ["if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done",
         "case", "esac", "function", "eval", "exec", "sudo", "nohup", "time", "until"]
            .contains(c)
    }

    // MARK: 复合 shell / 重定向 / 管道 解析

    /// 把引号内的内容抹成空格，得到与原文等长的“运算符可见”字符数组（引号未闭合返回 nil）
    private func mask(_ s: String) -> [Character]? {
        var out: [Character] = []
        var quote: Character?
        for ch in s {
            if let q = quote {
                if ch == q { quote = nil }
                out.append(" ")
            } else if ch == "'" || ch == "\"" {
                quote = ch
                out.append(" ")
            } else {
                out.append(ch)
            }
        }
        return quote == nil ? out : nil
    }

    private let bannedOperators = [";", "&&", "||", "|&", "&", "`", "$(", "${", "<", ">|",
                                   "(", ")", "{", "}", "\n", "\r"]

    private func complexShellError(_ line: String) -> String? {
        guard let mChars = mask(line) else { return "error: 引号未闭合" }
        let m = String(mChars)
        for op in bannedOperators where m.contains(op) {
            let hint = op == "<" ? "（不支持输入重定向，用管道代替：cat 文件 | grep x）" : ""
            return "error: 不支持 shell 语法 \(op)\(hint)；内置解释器只执行单条命令，可用：help"
        }
        // 只允许一个 > / >>（>> 算一个），且没有 2> 之类的 fd 重定向
        if m.contains(">>>") || m.contains("2>") || m.contains("&>") {
            return "error: 不支持的重定向写法（只支持 > 与 >>）"
        }
        var count = 0
        var last: Character = " "
        for ch in mChars {
            if ch == ">" && last != ">" { count += 1 }
            last = ch
        }
        if count > 1 { return "error: 一次只支持一个 > / >> 重定向" }
        return nil
    }

    private struct Redirect { let cmd: String; let file: String; let append: Bool }

    private func splitRedirect(_ line: String) -> Redirect? {
        guard let m = mask(line), let idx = m.lastIndex(of: ">") else { return nil }
        let l = Array(line)
        var append = false
        var cut = idx
        if cut > 0, m[cut - 1] == ">" { append = true; cut = idx - 1 }
        let lhs = String(l[0..<cut]).trimmingCharacters(in: .whitespaces)
        let rhs = String(l[(idx + 1)...]).trimmingCharacters(in: .whitespaces)
        return Redirect(cmd: lhs, file: rhs, append: append)
    }

    private func splitPipeline(_ line: String) -> [String]? {
        guard let m = mask(line), m.contains("|") else { return nil }
        let l = Array(line)
        var parts: [String] = []
        var cur = ""
        for (i, ch) in m.enumerated() {
            if ch == "|" {
                parts.append(cur.trimmingCharacters(in: .whitespaces))
                cur = ""
            } else {
                cur.append(l[i])
            }
        }
        parts.append(cur.trimmingCharacters(in: .whitespaces))
        let clean = parts.filter { !$0.isEmpty }
        return clean.count >= 2 ? clean : nil
    }

    private func writeRedirect(_ out: String, to file: String, append: Bool) -> String {
        guard !file.isEmpty else { return "error: 重定向缺少目标文件" }
        guard let u = safeURL(file) else {
            return "error: 重定向: 目标超出工作目录（\(file)）"
        }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
            return "error: 重定向: \(file) 是目录"
        }
        do {
            try fm.createDirectory(at: u.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            let text = (append && (try? String(contentsOf: u, encoding: .utf8)) != nil)
                ? ((try String(contentsOf: u, encoding: .utf8)) + out + "\n")
                : (out + "\n")
            try text.write(to: u, atomically: true, encoding: .utf8)
            return ""
        } catch {
            return "error: 写入 \(file) 失败: \(error.localizedDescription)"
        }
    }

    // MARK: 分词

    private func tokenize(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quote: Character?
        var has = false
        for ch in s {
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch); has = true }
            } else if ch == "\"" || ch == "'" {
                quote = ch; has = true
            } else if ch == " " || ch == "\t" {
                if has { out.append(cur); cur = ""; has = false }
            } else {
                cur.append(ch); has = true
            }
        }
        if has { out.append(cur) }
        return out
    }

    private func substituteVars(_ s: String) -> String {
        guard s.contains("$") else { return s }
        var r = s
        for (k, v) in vars.sorted(by: { $0.key.count > $1.key.count }) where !k.isEmpty {
            r = r.replacingOccurrences(of: "${\(k)}", with: v)
            r = r.replacingOccurrences(of: "$\(k)", with: v)
        }
        return r
    }

    // MARK: 路径沙箱

    /// 逻辑路径 → 真实 URL；任何越界（`..` 上跳、绝对路径、符号链接跑出 work/）返回 nil
    func safeURL(_ p: String) -> URL? {
        guard !p.contains("\u{0}") else { return nil }
        var comps: [String] = p.hasPrefix("/")
            ? []
            : cwd.split(separator: "/").map(String.init)
        for part in p.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..":
                if comps.isEmpty { return nil }
                comps.removeLast()
            default:
                comps.append(String(part))
            }
        }
        let candidate = comps.isEmpty
            ? root
            : root.appendingPathComponent(comps.joined(separator: "/"), isDirectory: false)
        let std = candidate.standardizedFileURL
        guard inside(std) else { return nil }
        return std
    }

    /// 真实路径（解析符号链接）是否仍在 root 内；解析不存在的尾部父目录
    private func inside(_ u: URL) -> Bool {
        let std = u.standardizedFileURL
        var probe = std
        var tail: [String] = []
        while !fm.fileExists(atPath: probe.path), probe.path != "/" {
            tail.insert(probe.lastPathComponent, at: 0)
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        var resolved = probe.resolvingSymlinksInPath()
        for t in tail { resolved = resolved.appendingPathComponent(t) }
        let finalPath = resolved.standardizedFileURL.path
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return finalPath == root.path || finalPath.hasPrefix(base)
    }

    private func rel(_ u: URL) -> String {
        let r = u.standardizedFileURL.path
        let b = root.path
        guard r.hasPrefix(b) else { return "/" }
        let s = String(r.dropFirst(b.count))
        return s.isEmpty ? "/" : s
    }

    private func readText(_ u: URL) -> String? {
        if let d = try? Data(contentsOf: u) {
            if let s = String(data: d, encoding: .utf8) { return s }
            return String(data: d, encoding: .isoLatin1)
        }
        return nil
    }

    private func clip(_ s: String) -> String {
        s.count > Self.maxOutput
            ? String(s.prefix(Self.maxOutput)) + "\n…（输出过长已截断）"
            : s
    }

    // MARK: 文件命令

    private func list(_ args: [String]) -> String {
        var showAll = false
        var long = false
        var target: String?
        for a in args {
            if a.hasPrefix("-") {
                for ch in a.dropFirst() {
                    switch ch {
                    case "a": showAll = true
                    case "l": long = true
                    case "1": break
                    default: return "error: ls: 不支持的选项 -\(ch)"
                    }
                }
            } else if target == nil {
                target = a
            } else {
                return "error: ls: 一次只列一个目录"
            }
        }
        let p = target ?? "."
        guard let u = safeURL(p) else { return "error: ls: 路径超出工作目录（\(p)）" }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else {
            return "error: ls: 无此路径 \(p)"
        }
        if !isDir.boolValue {
            return long ? "\(fileSize(u))\t\(u.lastPathComponent)" : u.lastPathComponent
        }
        guard let items = try? fm.contentsOfDirectory(
            at: u, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: showAll ? [] : [.skipsHiddenFiles]) else {
            return "error: ls: 无法读取目录 \(p)"
        }
        if items.isEmpty { return "(空)" }
        let sorted = items.sorted { $0.lastPathComponent < $1.lastPathComponent }
        if long {
            return sorted.map { i -> String in
                let v = try? i.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                let dir = v?.isDirectory ?? false
                return "\(dir ? "d" : "-")\t\(dir ? "-" : String(v?.fileSize ?? 0))\t\(i.lastPathComponent)\(dir ? "/" : "")"
            }.joined(separator: "\n")
        }
        let names = sorted.map { i -> String in
            let dir = (try? i.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return i.lastPathComponent + (dir ? "/" : "")
        }
        return clip(names.joined(separator: "  "))
    }

    private func fileSize(_ u: URL) -> String {
        let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        return (v?.isDirectory ?? false) ? "-" : String(v?.fileSize ?? 0)
    }

    private func cat(_ args: [String]) -> String {
        guard !args.isEmpty else { return "error: 用法: cat <文件>…" }
        var out: [String] = []
        for f in args {
            guard let u = safeURL(f) else { return "error: cat: 路径超出工作目录（\(f)）" }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else {
                return "error: cat: 无此文件 \(f)"
            }
            if isDir.boolValue { return "error: cat: \(f) 是目录" }
            guard let s = readText(u) else { return "error: cat: 无法读取 \(f)" }
            out.append(s)
        }
        return clip(out.joined(separator: "\n"))
    }

    private func headTail(_ cmd: String, _ args: [String]) -> String {
        var n = 10
        var file: String?
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "-n", i + 1 < args.count, let v = Int(args[i + 1]) {
                n = max(0, v); i += 2; continue
            }
            if a.hasPrefix("-"), let v = Int(a.dropFirst()) {
                n = max(0, v); i += 1; continue
            }
            if file == nil { file = a } else { return "error: \(cmd): 一次只读一个文件" }
            i += 1
        }
        guard let f = file else { return "error: 用法: \(cmd) [-n 行数] <文件>" }
        guard let u = safeURL(f) else { return "error: \(cmd): 路径超出工作目录（\(f)）" }
        guard let s = readText(u) else { return "error: \(cmd): 无此文件 \(f)" }
        var arr = s.components(separatedBy: "\n")
        if arr.last == "" { arr.removeLast() }
        let picked = cmd == "head" ? Array(arr.prefix(n)) : Array(arr.suffix(n))
        return clip(picked.joined(separator: "\n"))
    }

    private func wc(_ args: [String]) -> String {
        var mode = ""
        var file: String?
        for a in args {
            if a.hasPrefix("-") { mode = String(a.dropFirst()) } else { file = a }
        }
        guard let f = file else { return "error: 用法: wc [-l|-w|-c] <文件>" }
        guard let u = safeURL(f) else { return "error: wc: 路径超出工作目录（\(f)）" }
        guard let s = readText(u) else { return "error: wc: 无此文件 \(f)" }
        let lines = s.utf8.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        let words = s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).count
        switch mode {
        case "l": return "\(lines) \(f)"
        case "w": return "\(words) \(f)"
        case "c": return "\(s.utf8.count) \(f)"
        default: return "\(lines) 行  \(words) 词  \(s.utf8.count) 字节  \(f)"
        }
    }

    private func mkdir(_ args: [String]) -> String {
        let dirs = args.filter { $0 != "-p" }
        guard !dirs.isEmpty else { return "error: 用法: mkdir <目录>…" }
        for d in dirs {
            guard let u = safeURL(d) else { return "error: mkdir: 路径超出工作目录（\(d)）" }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: u.path, isDirectory: &isDir), !isDir.boolValue {
                return "error: mkdir: \(d) 已存在且不是目录"
            }
            do { try fm.createDirectory(at: u, withIntermediateDirectories: true) }
            catch { return "error: mkdir: \(d): \(error.localizedDescription)" }
        }
        return ""
    }

    private func touch(_ args: [String]) -> String {
        guard let f = args.first(where: { !$0.hasPrefix("-") }) else {
            return "error: 用法: touch <文件>"
        }
        guard let u = safeURL(f) else { return "error: touch: 路径超出工作目录（\(f)）" }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: u.path, isDirectory: &isDir) {
            if isDir.boolValue { return "error: touch: \(f) 是目录" }
            return ""   // 已存在：不改内容
        }
        do {
            try fm.createDirectory(at: u.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            guard fm.createFile(atPath: u.path, contents: Data()) else {
                return "error: touch: 无法创建 \(f)"
            }
            return ""
        } catch {
            return "error: touch: \(f): \(error.localizedDescription)"
        }
    }

    private func remove(_ args: [String]) -> String {
        var recursive = false
        var force = false
        var targets: [String] = []
        for a in args {
            if a.hasPrefix("-") {
                for ch in a.dropFirst() {
                    switch ch {
                    case "r", "R": recursive = true
                    case "f": force = true
                    default: return "error: rm: 不支持的选项 -\(ch)"
                    }
                }
            } else {
                targets.append(a)
            }
        }
        guard !targets.isEmpty else { return "error: 用法: rm [-r] [-f] <路径>…" }
        for t in targets {
            guard let u = safeURL(t) else { return "error: rm: 路径超出工作目录（\(t)）" }
            if u.path == root.path { return "error: rm: 拒绝删除工作根目录" }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else {
                if force { continue }
                return "error: rm: 无此路径 \(t)"
            }
            if isDir.boolValue && !recursive {
                return "error: rm: \(t) 是目录（删目录请显式加 -r）"
            }
            if isDir.boolValue && u.lastPathComponent == "scripts" {
                return "error: rm: 拒绝删除共享脚本目录 scripts/"
            }
            do { try fm.removeItem(at: u) }
            catch { return "error: rm: \(t): \(error.localizedDescription)" }
        }
        return ""
    }

    private func transfer(_ cmd: String, _ args: [String]) -> String {
        var overwrite = false
        var rest: [String] = []
        for a in args {
            if a.hasPrefix("-") {
                for ch in a.dropFirst() {
                    switch ch {
                    case "f": overwrite = true
                    case "r", "R": return "error: \(cmd): 不支持递归复制/移动目录（-r）"
                    default: return "error: \(cmd): 不支持的选项 -\(ch)"
                    }
                }
            } else { rest.append(a) }
        }
        guard rest.count == 2 else { return "error: 用法: \(cmd) [-f] <源> <目标>" }
        guard let s = safeURL(rest[0]) else { return "error: \(cmd): 源路径超出工作目录（\(rest[0])）" }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: s.path, isDirectory: &isDir) else {
            return "error: \(cmd): 无此路径 \(rest[0])"
        }
        if isDir.boolValue { return "error: \(cmd): 不支持对目录操作（\(rest[0])）" }
        guard var d = safeURL(rest[1]) else { return "error: \(cmd): 目标超出工作目录（\(rest[1])）" }
        var dDir: ObjCBool = false
        if fm.fileExists(atPath: d.path, isDirectory: &dDir), dDir.boolValue {
            d = d.appendingPathComponent(s.lastPathComponent)
        }
        if d.path == root.path { return "error: \(cmd): 拒绝覆盖工作根目录" }
        if fm.fileExists(atPath: d.path) {
            if !overwrite {
                return "error: \(cmd): 目标已存在 \(rel(d))（需覆盖请显式加 -f）"
            }
            guard !isProtected(d) else { return "error: \(cmd): 拒绝覆盖受保护路径 \(rel(d))" }
            try? fm.removeItem(at: d)
        }
        do {
            try fm.createDirectory(at: d.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            if cmd == "mv" { try fm.moveItem(at: s, to: d) } else { try fm.copyItem(at: s, to: d) }
            return ""
        } catch {
            return "error: \(cmd): \(error.localizedDescription)"
        }
    }

    private func isProtected(_ u: URL) -> Bool {
        let r = rel(u)
        return r == "/" || r.hasPrefix("/scripts/") || r == "/scripts"
    }

    private func echo(_ args: [String]) -> String {
        var parts = args
        var noNewline = false
        if let f = parts.first, f == "-n" { noNewline = true; parts.removeFirst() }
        _ = noNewline
        return parts.joined(separator: " ")
    }

    private func grep(_ args: [String], stdin: String?) -> String {
        var ignoreCase = false
        var numbers = false
        var invert = false
        var countOnly = false
        var rest: [String] = []
        for a in args {
            if a.hasPrefix("-"), a.count > 1, !a.hasPrefix("--") {
                for ch in a.dropFirst() {
                    switch ch {
                    case "i": ignoreCase = true
                    case "n": numbers = true
                    case "v": invert = true
                    case "c": countOnly = true
                    default: return "error: grep: 不支持的选项 -\(ch)"
                    }
                }
            } else { rest.append(a) }
        }
        guard let pat = rest.first else {
            return "error: 用法: grep [-i] [-n] [-v] [-c] <模式> <文件>…"
        }
        let files = Array(rest.dropFirst())
        var sources: [(String, String)] = []
        if files.isEmpty {
            guard let s = stdin else { return "error: grep: 缺少文件" }
            sources = [("(stdin)", s)]
        } else {
            for f in files {
                guard let u = safeURL(f) else { return "error: grep: 路径超出工作目录（\(f)）" }
                guard let s = readText(u) else { return "error: grep: 无此文件 \(f)" }
                sources.append((f, s))
            }
        }
        var hits: [String] = []
        var total = 0
        for (name, body) in sources {
            let lines = body.components(separatedBy: "\n")
            for (i, l) in lines.enumerated() {
                let m = ignoreCase
                    ? l.lowercased().contains(pat.lowercased())
                    : l.contains(pat)
                let keep = invert ? !m : m
                if !keep { continue }
                total += 1
                var line = l
                if numbers { line = "\(i + 1):" + line }
                if sources.count > 1 { line = name + ":" + line }
                if hits.count < 500 { hits.append(line) }
            }
        }
        if countOnly { return String(total) }
        return hits.isEmpty ? "(无匹配)" : clip(hits.joined(separator: "\n"))
    }

    private func sed(_ args: [String]) -> String {
        guard args.count >= 2 else { return "error: 用法: sed 's/旧/新/[g]' <文件>" }
        let expr = args[0]
        guard let u = safeURL(args[1]) else { return "error: sed: 路径超出工作目录（\(args[1])）" }
        guard let s = readText(u) else { return "error: sed: 无此文件 \(args[1])" }
        return clip(applySed(expr, s))
    }

    private func applySed(_ expr: String, _ text: String) -> String {
        guard expr.count > 3, expr.hasPrefix("s") else { return text }
        let body = expr.dropFirst(1)
        let sep = body.first ?? "/"
        let parts = String(body.dropFirst()).components(separatedBy: String(sep))
        guard parts.count >= 2 else { return text }
        let old = parts[0], new = parts[1]
        let global = parts.count > 2 && parts[2].contains("g")
        guard !old.isEmpty else { return text }
        if global { return text.replacingOccurrences(of: old, with: new) }
        return text.components(separatedBy: "\n").map { line -> String in
            guard let r = line.range(of: old) else { return line }
            return line.replacingCharacters(in: r, with: new)
        }.joined(separator: "\n")
    }

    private func sortCmd(_ args: [String]) -> String {
        var reverse = false
        var file: String?
        for a in args {
            if a == "-r" { reverse = true }
            else if a.hasPrefix("-") { return "error: sort: 不支持的选项 \(a)" }
            else { file = a }
        }
        guard let f = file else { return "error: 用法: sort [-r] <文件>" }
        guard let u = safeURL(f) else { return "error: sort: 路径超出工作目录（\(f)）" }
        guard let s = readText(u) else { return "error: sort: 无此文件 \(f)" }
        let ls = s.components(separatedBy: "\n").sorted()
        return clip((reverse ? ls.reversed() : ls).joined(separator: "\n"))
    }

    private func uniqCmd(_ args: [String]) -> String {
        guard let f = args.first(where: { !$0.hasPrefix("-") }) else {
            return "error: 用法: uniq <文件>"
        }
        guard let u = safeURL(f) else { return "error: uniq: 路径超出工作目录（\(f)）" }
        guard let s = readText(u) else { return "error: uniq: 无此文件 \(f)" }
        var out: [String] = []
        for l in s.components(separatedBy: "\n") where out.last != l { out.append(l) }
        return clip(out.joined(separator: "\n"))
    }

    private func trCmd(_ args: [String]) -> String {
        guard args.count >= 3 else { return "error: 用法: tr <源字符> <目标字符> <文件>" }
        guard let u = safeURL(args[2]) else { return "error: tr: 路径超出工作目录（\(args[2])）" }
        guard let s = readText(u) else { return "error: tr: 无此文件 \(args[2])" }
        return clip(applyTr(args[0], args[1], s))
    }

    private func applyTr(_ from: String, _ to: String, _ s: String) -> String {
        let src = Array(from), dst = Array(to)
        var map: [Character: Character] = [:]
        for (i, c) in src.enumerated() where i < dst.count { map[c] = dst[i] }
        return String(s.map { map[$0] ?? $0 })
    }

    private func base64Cmd(_ args: [String]) -> String {
        let decode = args.contains("-d")
        guard let f = args.last, !args.last!.hasPrefix("-") else {
            return "error: 用法: base64 [-d] <文件>"
        }
        guard let u = safeURL(f) else { return "error: base64: 路径超出工作目录（\(f)）" }
        guard let s = readText(u) else { return "error: base64: 无此文件 \(f)" }
        if decode {
            let d = Data(base64Encoded: s.trimmingCharacters(in: .whitespacesAndNewlines))
            return d.flatMap { String(data: $0, encoding: .utf8) } ?? "(二进制或解码失败)"
        }
        return Data(s.utf8).base64EncodedString()
    }

    private func hashCmd(_ cmd: String, _ args: [String]) -> String {
        guard let f = args.first else { return "error: 用法: \(cmd) <文件>" }
        guard let u = safeURL(f) else { return "error: \(cmd): 路径超出工作目录（\(f)）" }
        guard let d = try? Data(contentsOf: u) else { return "error: \(cmd): 无此文件 \(f)" }
        return hashHex(d, algo: cmd) + "  \(f)"
    }

    private func hashHex(_ d: Data, algo: String) -> String {
        let b: [UInt8] = algo == "md5"
            ? Array(Insecure.MD5.hash(data: d))
            : Array(SHA256.hash(data: d))
        return b.map { String(format: "%02x", $0) }.joined()
    }

    private func find(_ args: [String]) -> String {
        var base = "."
        var pattern: String?
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "-name", i + 1 < args.count {
                pattern = args[i + 1]; i += 2; continue
            }
            if a.hasPrefix("-") { return "error: find: 不支持的选项 \(a)（仅支持 -name 模式）" }
            if i == 0 { base = a } else { return "error: find: 多余参数 \(a)" }
            i += 1
        }
        guard let u = safeURL(base) else { return "error: find: 路径超出工作目录（\(base)）" }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else {
            return "error: find: 无此路径 \(base)"
        }
        let needle = pattern ?? ""
        let wildcard = needle.contains("*") || needle.contains("?")
        var out: [String] = []
        func match(_ name: String) -> Bool {
            if needle.isEmpty { return true }
            return wildcard ? globMatch(needle, name) : name.contains(needle)
        }
        if !isDir.boolValue {
            return match(u.lastPathComponent) ? rel(u) : "(无匹配)"
        }
        if let en = fm.enumerator(at: u, includingPropertiesForKeys: [.isDirectoryKey],
                                  options: [.skipsHiddenFiles]) {
            for case let item as URL in en {
                if out.count >= Self.maxFindResults {
                    out.append("…（结果超过 \(Self.maxFindResults) 条已截断）")
                    break
                }
                if match(item.lastPathComponent) { out.append(rel(item)) }
            }
        }
        if match(u.lastPathComponent), rel(u) != "/" { out.insert(rel(u), at: 0) }
        return out.isEmpty ? "(无匹配)" : out.joined(separator: "\n")
    }

    private func globMatch(_ pattern: String, _ name: String) -> Bool {
        let p = Array(pattern), n = Array(name)
        var dp = Array(repeating: Array(repeating: false, count: n.count + 1), count: p.count + 1)
        dp[0][0] = true
        for i in 1...max(p.count, 1) where i <= p.count {
            if p[i - 1] == "*" { dp[i][0] = dp[i - 1][0] }
        }
        if !p.isEmpty {
            for i in 1...p.count {
                for j in 1...max(n.count, 1) where j <= n.count {
                    if p[i - 1] == "*" {
                        dp[i][j] = dp[i - 1][j] || dp[i][j - 1]
                    } else if p[i - 1] == "?" || p[i - 1] == n[j - 1] {
                        dp[i][j] = dp[i - 1][j - 1]
                    }
                }
            }
        }
        return dp[p.count][n.count]
    }

    private func tree(_ args: [String]) -> String {
        let p = args.first ?? "."
        guard let u = safeURL(p) else { return "error: tree: 路径超出工作目录（\(p)）" }
        var out: [String] = [rel(u) + "/"]
        var visited = 0
        func walk(_ x: URL, _ prefix: String) {
            guard visited < 300,
                  let items = try? fm.contentsOfDirectory(
                    at: x, includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]) else { return }
            let sorted = items.sorted { $0.lastPathComponent < $1.lastPathComponent }
            for (i, it) in sorted.enumerated() {
                if visited >= 300 { out.append(prefix + "…（截断）"); return }
                visited += 1
                let last = i == sorted.count - 1
                let isDir = (try? it.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                out.append(prefix + (last ? "└── " : "├── ") + it.lastPathComponent + (isDir ? "/" : ""))
                if isDir { walk(it, prefix + (last ? "    " : "│   ")) }
            }
        }
        walk(u, "")
        return clip(out.joined(separator: "\n"))
    }

    private func stat(_ args: [String]) -> String {
        guard let f = args.first else { return "error: 用法: stat <路径>" }
        guard let u = safeURL(f) else { return "error: stat: 路径超出工作目录（\(f)）" }
        guard let a = try? fm.attributesOfItem(atPath: u.path) else {
            return "error: stat: 无此路径 \(f)"
        }
        let f2 = DateFormatter()
        f2.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return """
        File: \(f)
        Size: \(a[.size] as? Int ?? 0)
        Type: \(a[.type] as? String ?? "?")
        Modified: \(f2.string(from: a[.modificationDate] as? Date ?? Date()))
        """
    }

    private func du(_ args: [String]) -> String {
        let p = args.first ?? "."
        guard let u = safeURL(p) else { return "error: du: 路径超出工作目录（\(p)）" }
        var total = 0
        if let en = fm.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in en {
                total += (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            }
        }
        if let s = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += s }
        return "\(total) B\t\(p)"
    }

    private func df() -> String {
        let v = try? root.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        let free = Double(v?.volumeAvailableCapacityForImportantUsage ?? 0) / 1_048_576
        let total = Double(v?.volumeTotalCapacity ?? 0) / 1_048_576
        return String(format: "可用 %.1f MB  总计 %.0f MB  (沙盒)", free, total)
    }

    private func diff(_ args: [String]) -> String {
        guard args.count >= 2 else { return "error: 用法: diff <文件1> <文件2>" }
        guard let ua = safeURL(args[0]), let ub = safeURL(args[1]) else {
            return "error: diff: 路径超出工作目录"
        }
        guard let a = readText(ua), let b = readText(ub) else {
            return "error: diff: 无法读取 \(args[0]) 或 \(args[1])"
        }
        let la = a.components(separatedBy: "\n"), lb = b.components(separatedBy: "\n")
        var out: [String] = []
        for i in 0..<max(la.count, lb.count) {
            let x = i < la.count ? la[i] : nil
            let y = i < lb.count ? lb[i] : nil
            if x == y { continue }
            if let x = x { out.append("- \(x)") }
            if let y = y { out.append("+ \(y)") }
            if out.count > 400 { out.append("…（截断）"); break }
        }
        return out.isEmpty ? "(无差异)" : out.joined(separator: "\n")
    }

    private func which(_ args: [String]) -> String {
        guard let c = args.first else { return "error: 用法: which <命令>" }
        return ConsoleDocs.isBuiltin(c) ? "\(c): builtin (minishell, work/ 直连)" : "\(c): 未找到（内置解释器不支持）"
    }

    private func dateString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }

    private func exportCmd(_ args: [String]) -> String {
        if args.isEmpty {
            return vars.isEmpty ? "(无变量)" : vars.sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        }
        let joined = args.joined(separator: " ")
        if let eq = joined.firstIndex(of: "=") {
            let k = String(joined[..<eq]).trimmingCharacters(in: .whitespaces)
            let v = String(joined[joined.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !k.isEmpty else { return "error: 用法: export K=V" }
            vars[k] = v
            return ""
        }
        if args.count == 1 { return vars[args[0]] ?? "" }
        return "error: 用法: export K=V 或 export"
    }

    private func python(_ args: [String]) async -> String {
        var code = ""
        var scriptFile: String?
        if let first = args.first {
            if first == "-f" || first == "--file" {
                scriptFile = args.dropFirst().first
            } else if first.hasSuffix(".py") {
                scriptFile = first
            } else if first.hasPrefix("-") {
                return "error: usage: python <代码> | python x.py | python -f x.py"
            } else {
                code = args.joined(separator: " ")
            }
        }
        if let f = scriptFile {
            guard let u = safeURL(f) else { return "error: python: 路径超出工作目录（\(f)）" }
            guard let content = readText(u) else {
                return "error: python: 无法读取 \(f)（当前目录 \(cwd)）"
            }
            code = content
        }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "error: usage: python <代码> | python x.py | python -f x.py"
        }
        return await PythonRunner.shared.run(code)
    }

    /// 逐行执行 work/ 内的脚本（只允许内置命令；复杂 shell 语法会明确报错）
    private func script(_ args: [String], depth: Int) async -> String {
        guard let f = args.first else { return "error: 用法: sh <脚本.sh>" }
        guard let u = safeURL(f) else { return "error: sh: 路径超出工作目录（\(f)）" }
        guard let src = readText(u) else { return "error: sh: 无此文件 \(f)" }
        if depth > 8 { return "error: 脚本嵌套过深" }
        var out: [String] = []
        for rawLine in src.components(separatedBy: .newlines) {
            var t = rawLine.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") { continue }
            // 变量赋值 NAME=value
            if !t.hasPrefix("export "), let eq = t.firstIndex(of: "="),
               !t[..<eq].contains(" "), !t[..<eq].contains("\t") {
                let k = String(t[..<eq])
                let v = String(t[t.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if !k.isEmpty, k.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                    vars[k] = v
                    continue
                }
            }
            if let hash = t.range(of: " #") {
                t = String(t[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            let r = await run(t, depth: depth + 1)
            if r.hasPrefix("error:") {
                out.append("error: \(f): \(r)")
                break
            }
            if !r.isEmpty { out.append(r) }
        }
        return out.isEmpty ? "" : clip(out.joined(separator: "\n"))
    }

    // MARK: 管道下游

    private func pipeThrough(_ stage: String, _ input: String) async -> String {
        let p = tokenize(stage)
        guard let name = p.first else { return input }
        let a = Array(p.dropFirst())
        let lines = input.components(separatedBy: "\n")
        switch name {
        case "grep": return grep(a, stdin: input)
        case "wc":
            if a.first == "-l" { return String(lines.count) }
            if a.first == "-c" { return String(input.utf8.count) }
            return String(lines.count)
        case "head": return headOf(lines, a, fromHead: true)
        case "tail": return headOf(lines, a, fromHead: false)
        case "sort": return lines.sorted().joined(separator: "\n")
        case "uniq":
            var o: [String] = []
            for l in lines where o.last != l { o.append(l) }
            return o.joined(separator: "\n")
        case "tr":
            guard a.count >= 2 else { return "error: 用法: tr <源> <目标>（配合管道）" }
            return applyTr(a[0], a[1], input)
        case "cat": return input
        case "echo":
            let extra = a.joined(separator: " ")
            return extra.isEmpty ? input : (extra + "\n" + input)
        default:
            if ConsoleDocs.isBuiltin(name) {
                return "error: 管道不支持 \(name)（可用 grep wc head tail sort uniq tr cat echo）"
            }
            return "error: 管道不支持未知命令 \(name)"
        }
    }

    private func headOf(_ lines: [String], _ a: [String], fromHead: Bool) -> String {
        var n = 10
        if let f = a.first, let v = Int(f.hasPrefix("-") ? String(f.dropFirst()) : f) {
            n = max(0, v)
        }
        return (fromHead ? Array(lines.prefix(n)) : Array(lines.suffix(n))).joined(separator: "\n")
    }

    private func jsonString(_ s: String) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data()
        let arr = String(data: d, encoding: .utf8) ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }
}
