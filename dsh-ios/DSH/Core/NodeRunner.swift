import Foundation
import NodeMobile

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

    init() {
        seedScript()
    }

    /// 写一个默认脚本，方便用户改
    func seedScript() {
        guard !FileManager.default.fileExists(atPath: entry.path) else { return }
        let demo = """
        // 这个脚本在 NodeMobile 里跑
        const fs = require('fs');
        const path = require('path');
        const out = path.join(__dirname, 'node-output.txt');
        fs.writeFileSync(out, 'Node ' + process.version + ' 跑起来了\\n');
        console.log('hello from node', process.version);
        """
        try? demo.write(to: entry, atomically: true, encoding: .utf8)
    }

    /// 启动 Node（阻塞在当前线程，调用方要放到后台）
    func runScript(_ path: String) {
        let a0 = strdup("node")
        let a1 = strdup(path)
        var argv: [UnsafeMutablePointer<CChar>?] = [a0, a1, nil]
        let rc = node_start(2, &argv)
        print("node_start returned \(rc)")
    }

    /// 异步启动（照 nodejs-mobile 官方做法：独立线程 + 2MB 栈 + 连续内存 argv）
    func start() {
        guard !running else { return }
        running = true
        lastError = nil
        let p = entry.path

        let args = ["node", p]
        var total = 0
        for a in args { total += a.utf8.count + 1 }

        // argv 必须放在一块连续内存里
        let buf = UnsafeMutablePointer<CChar>.allocate(capacity: total)
        var ptrs = [UnsafeMutablePointer<CChar>?]()
        ptrs.reserveCapacity(args.count + 1)

        var offset = 0
        for a in args {
            let bytes = Array(a.utf8)
            for (i, b) in bytes.enumerated() {
                buf[offset + i] = CChar(bitPattern: b)
            }
            buf[offset + bytes.count] = 0
            ptrs.append(buf + offset)
            offset += bytes.count + 1
        }
        ptrs.append(nil)

        let t = Thread { [weak self] in
            let rc = node_start(Int32(args.count), &ptrs)
            buf.deallocate()
            Task { @MainActor in
                self?.running = false
                if rc != 0 { self?.lastError = "node 退出码 \(rc)" }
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
}
