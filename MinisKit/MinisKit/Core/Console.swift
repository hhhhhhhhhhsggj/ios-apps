import Combine
import Foundation

/// 内置控制台（UI 与 console_exec 工具共用的命令入口）。
///
/// 1.1.0 起命令不再走 washm WASM 的内存文件系统，改由 `ConsoleInterpreter`
/// 在本机直接操作 App 的 Documents/work：解释器写出的文件在工作区里立刻可见，
/// 工作区改的文件解释器也立刻读到。真正需要 WASM bash 的场景（ScriptRunOptions /
/// script_run / 控制台里显式打开）继续走 BashKernel，那条路径没动。
@MainActor
final class Console: ObservableObject {
    static let shared = Console()

    @Published var lines: [ConsoleLine] = []
    @Published var cwd: String = "/" {
        didSet { if engine.cwd != cwd { engine.cwd = cwd } }
    }
    @Published var history: [String] = []

    /// 解释器会话（cwd / vars 都以它为准）
    private let engine: ConsoleInterpreter

    /// 脚本变量（转发到解释器，保持旧调用方可读写）
    var vars: [String: String] {
        get { engine.vars }
        set { engine.vars = newValue }
    }

    var root: URL { engine.root }

    init() {
        engine = ConsoleInterpreter(root: ToolRunnerWorkRoot.url)
        cwd = engine.cwd
        append(.output, "Lumo Console — 内置解释器（work/ 直连），输入 help 看命令，selftest 自检")
    }

    // MARK: 输出

    func append(_ kind: ConsoleLine.Kind, _ text: String) {
        lines.append(ConsoleLine(kind: kind, text: text))
        if lines.count > 2000 { lines.removeFirst(500) }
    }

    func clear() { lines.removeAll() }

    // MARK: 执行

    /// 执行一条命令。缺失能力统一返回 `error: ...`；不会抛异常、不会静默失败。
    func exec(_ line: String, _ depth: Int = 0) async -> String {
        let raw = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        if depth == 0, history.last != raw { history.append(raw) }
        if depth == 0, history.count > 200 { history.removeFirst(history.count - 200) }

        if raw == "clear" || raw.hasPrefix("clear ") {
            clear()
            return ""
        }

        // 解释器与 UI 的 cwd 双向同步（脚本里 cd 也会反映到标题栏）
        engine.cwd = cwd
        let out = await engine.run(line, depth: depth)
        if cwd != engine.cwd { cwd = engine.cwd }
        return out
    }
}

// MARK: - 共享根目录

enum ToolRunnerWorkRoot {
    static let url: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("work", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
}

/// 兼容旧调用：在 work/ 内创建空文件（越界路径直接拒绝）。
final class ToolRunnerWrite {
    static let shared = ToolRunnerWrite()

    func touch(_ f: String) -> String {
        let root = ToolRunnerWorkRoot.url.standardizedFileURL.resolvingSymlinksInPath()
        var comps: [String] = []
        for part in f.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if comps.isEmpty { return "error: touch: 路径超出工作目录（\(f)）" }
                comps.removeLast()
                continue
            }
            comps.append(String(part))
        }
        guard !comps.isEmpty else { return "error: touch: 缺少文件名" }
        let u = root.appendingPathComponent(comps.joined(separator: "/")).standardizedFileURL
        // 解析符号链接前缀后仍在 root 内才允许创建
        var probe = u
        var tail: [String] = []
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path), probe.path != "/" {
            tail.insert(probe.lastPathComponent, at: 0)
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        var resolved = probe.resolvingSymlinksInPath()
        for t in tail { resolved = resolved.appendingPathComponent(t) }
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let final = resolved.standardizedFileURL.path
        guard final == root.path || final.hasPrefix(base) else {
            return "error: touch: 路径超出工作目录（\(f)）"
        }
        do {
            try fm.createDirectory(at: u.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
        } catch {
            return "error: touch: \(error.localizedDescription)"
        }
        if !fm.fileExists(atPath: u.path) {
            guard fm.createFile(atPath: u.path, contents: Data()) else {
                return "error: touch: 无法创建 \(f)"
            }
        }
        return ""
    }
}
