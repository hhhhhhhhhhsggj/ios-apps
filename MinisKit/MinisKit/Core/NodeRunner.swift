import Foundation
import NodeMobile

/// node_start 全进程只能成功启动一次（NodeMobile 不支持二次初始化）
@MainActor
enum NodeGate {
    static var claimed = false
    static func claim() -> Bool {
        if claimed { return false }
        claimed = true
        return true
    }
}

/// Node.js 运行时（NodeMobile）：在 App 内跑 JS / Node 脚本
@MainActor
final class NodeRunner: ObservableObject {
    static let shared = NodeRunner()

    @Published var running = false
    @Published var lastError: String?
    @Published var log: [String] = []

    var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("node", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    var entry: URL { dir.appendingPathComponent("main.js") }
    var logURL: URL { dir.appendingPathComponent("node-log.txt") }

    init() {
        seedScript()
    }

    private func note(_ s: String) {
        let line = "[lumo-node] " + s + "\n"
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            try? line.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    /// 写一个默认脚本，方便用户改
    func seedScript() {
        guard !FileManager.default.fileExists(atPath: entry.path) else { return }
        let demo = """
        // 这个脚本在 NodeMobile 里跑（CommonJS）
        const fs = require('fs');
        const path = require('path');
        const log = path.join(__dirname, 'node-log.txt');

        try {
          fs.appendFileSync(log, 'node ' + process.version + ' 已启动\\n');
          fs.appendFileSync(log, 'cwd=' + process.cwd() + '\\n');
          fs.appendFileSync(log, '平台=' + process.platform + '\\n');
          fs.writeFileSync(path.join(__dirname, 'node-output.txt'),
            'Node ' + process.version + ' 跑起来了');
        } catch (e) {
          // 连日志都写不了说明 fs 有问题
        }
        """
        try? demo.write(to: entry, atomically: true, encoding: .utf8)
    }

    /// 异步启动（照 nodejs-mobile 官方做法：独立线程 + 2MB 栈 + 连续内存 argv + chdir）
    func start() {
        guard !running else { return }
        guard NodeGate.claim() else { lastError = "Node 运行时已被占用（DSH 或上次启动），重启 App 后再试"; return }
        running = true
        lastError = nil

        let p = entry.path
        let d = dir.path
        try? "".write(to: logURL, atomically: true, encoding: .utf8)
        note("start entry=\(p) cwd=\(d)")

        let args = ["node", p]
        note("argv ready: \(args)")
        // argv 要让 Node 长期持有：用 strdup + 堆分配的指针数组，不能是临时 Swift 数组
        let cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        let argv = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: args.count + 1)
        for (i, a) in cArgs.enumerated() { argv[i] = a }
        argv[args.count] = nil

        let t = Thread { [weak self] in
            let rc = d.withCString { chdir($0) }
            let rc0 = node_start(Int32(args.count), argv)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.note("chdir=\(rc) node_start rc=\(rc0)")
                self.running = false
                if rc0 != 0 { self.lastError = "node 退出码 \(rc0)" }
            }
        }
        t.stackSize = 2 * 1024 * 1024
        t.name = "lumo-node"
        t.start()
    }

    /// 看上一次脚本是否写了输出
    func outputText() -> String {
        let u = dir.appendingPathComponent("node-output.txt")
        return (try? String(contentsOf: u, encoding: .utf8)) ?? "（还没有输出）"
    }

    func logText() -> String {
        (try? String(contentsOf: logURL, encoding: .utf8)) ?? "（暂无日志）"
    }
}
