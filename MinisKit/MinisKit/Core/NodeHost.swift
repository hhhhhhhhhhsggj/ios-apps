import Foundation
import NodeMobile
import Combine

/// 控制通道信息（写在 Documents/node/ipc.json，只在本机 App 沙盒里，不出现在日志/界面里）
struct NodeHostIPC: Equatable {
    var port: Int
    var token: String
    var node: String
}

/// 唯一一次 node_start 的宿主：同时承载用户脚本 main.js 与 DSH 插件宿主。
///
/// NodeMobile 不支持二次初始化，所以整个 App 只启动一次 Node（`NodeGate` 把关），
/// `NodeRunner.start()` 与 `DSHBridge.start()` 都走这里，谁先点都一样；
/// JS 侧（Resources/node/bootstrap.mjs）在同一个进程里跑 main.js、按需载入 DSH 宿主，
/// 并通过 127.0.0.1 的随机端口 + 随机 token 接受 Swift 的控制请求。
/// 脚本里的 `process.exit` / 抛错只会结束那一次 main.js 运行，不会杀掉宿主进程。
@MainActor
final class NodeHost: ObservableObject {
    static let shared = NodeHost()

    @Published private(set) var running = false
    @Published private(set) var launching = false
    @Published private(set) var launchError: String?
    @Published private(set) var nodeVersion = ""
    @Published private(set) var mainState = "idle"
    @Published private(set) var mainError: String?

    private var ipc: NodeHostIPC?
    private var thread: Thread?

    private let fm = FileManager.default

    // MARK: 路径

    var docs: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var dir: URL { ensureDir(docs.appendingPathComponent("node", isDirectory: true)) }
    var dshRoot: URL { ensureDir(docs.appendingPathComponent("dsh", isDirectory: true)) }
    var pluginsDir: URL { ensureDir(dshRoot.appendingPathComponent("plugins", isDirectory: true)) }

    var mainEntry: URL { dir.appendingPathComponent("main.js") }
    var bootstrapScript: URL { dir.appendingPathComponent("lumo-bootstrap.mjs") }
    var dshHostScript: URL { dshRoot.appendingPathComponent("dsh-host.mjs") }
    var ipcFile: URL { dir.appendingPathComponent("ipc.json") }
    var logURL: URL { dir.appendingPathComponent("node-log.txt") }
    var outputURL: URL { dir.appendingPathComponent("node-output.txt") }
    var toolsFile: URL { dshRoot.appendingPathComponent("tools.json") }
    var statusFile: URL { dshRoot.appendingPathComponent("status.json") }

    private var bundleNodeDir: URL? {
        Bundle.main.url(forResource: "node", withExtension: nil)
    }

    init() {
        prepareFiles()
    }

    private func ensureDir(_ url: URL) -> URL {
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: 准备 Runtime 文件

    /// 把 bundle 里的宿主脚本、@deepseek-ai/dsh-tools 适配层铺到 Documents，并种一份示例 main.js。
    func prepareFiles() {
        _ = pluginsDir
        seedMainScript()
        copyFile("bootstrap.mjs", to: bootstrapScript)
        copyFile("dsh-host.mjs", to: dshHostScript)
        seedBundledDSHPlugins()

        if let src = bundleNodeDir?.appendingPathComponent("shims/dsh-tools"),
           fm.fileExists(atPath: src.path) {
            let dest = dshRoot.appendingPathComponent("node_modules/@deepseek-ai/dsh-tools", isDirectory: true)
            try? fm.removeItem(at: dest)
            ensureDir(dest.deletingLastPathComponent())
            do {
                try fm.copyItem(at: src, to: dest)
            } catch {
                appendLog("拷贝 @deepseek-ai/dsh-tools 适配层失败：\(error.localizedDescription)")
            }
        }
    }

    /// 内置的 DSH 思考强度插件是只读清单；不覆盖用户已安装或修改过的同名插件。
    private func seedBundledDSHPlugins() {
        guard let sourceRoot = Bundle.main.resourceURL?.appendingPathComponent("dsh-plugins", isDirectory: true),
              let dirs = try? fm.contentsOfDirectory(at: sourceRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
        for source in dirs {
            let dest = pluginsDir.appendingPathComponent(source.lastPathComponent, isDirectory: true)
            guard !fm.fileExists(atPath: dest.path) else { continue }
            do { try fm.copyItem(at: source, to: dest) }
            catch { appendLog("拷贝内置 DSH 插件 \(source.lastPathComponent) 失败：\(error.localizedDescription)") }
        }
        DSHInputChipStore.shared.reload()
    }

    private func copyFile(_ name: String, to dest: URL) {
        guard let src = bundleNodeDir?.appendingPathComponent(name),
              fm.fileExists(atPath: src.path) else { return }
        try? fm.removeItem(at: dest)
        ensureDir(dest.deletingLastPathComponent())
        do {
            try fm.copyItem(at: src, to: dest)
        } catch {
            appendLog("拷贝 \(name) 失败：\(error.localizedDescription)")
        }
    }

    /// 写一个默认脚本，方便用户改（保持原有入口与内容）。
    func seedMainScript() {
        guard !fm.fileExists(atPath: mainEntry.path) else { return }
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
        try? demo.write(to: mainEntry, atomically: true, encoding: .utf8)
    }

    // MARK: 启动

    /// 保证 Node 宿主已经启动（全进程只启动一次）。返回 true 表示控制通道可用。
    @discardableResult
    func ensureStarted() async -> Bool {
        if running && ipc != nil { return true }

        if launching {
            // 另一个调用正在启动：等它出结果，不重复 node_start
            for _ in 0..<200 {
                if running && ipc != nil { return true }
                if !launching { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return running && ipc != nil
        }

        guard NodeGate.claim() else {
            launchError = "Node 运行时已经被 NodeMobile 初始化过，但进程已退出。NodeMobile 不支持二次启动，请重启 App 后再试。"
            return false
        }

        launching = true
        launchError = nil
        try? fm.removeItem(at: ipcFile)
        prepareFiles()

        let args = ["node", bootstrapScript.path, dir.path, dshRoot.path]
        // argv 要让 Node 长期持有：strdup + 堆分配的指针数组，不能是临时 Swift 数组
        let cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        let argv = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: args.count + 1)
        for (i, a) in cArgs.enumerated() { argv[i] = a }
        argv[args.count] = nil

        let cwdPath = dshRoot.path
        appendLog("启动常驻 Node：bootstrap=\(bootstrapScript.path) dsh=\(dshRoot.path)")

        let t = Thread { [weak self] in
            let chdirRC = cwdPath.withCString { chdir($0) }
            // node_start 会在这一路事件循环结束前一直阻塞这个后台线程，不占用主线程
            let rc = node_start(Int32(args.count), argv)
            Task { @MainActor in
                guard let self else { return }
                self.appendLog("node_start 返回 rc=\(rc)（chdir=\(chdirRC)）")
                self.ipc = nil
                self.running = false
                self.launching = false
                self.mainState = "stopped"
                if self.launchError == nil {
                    self.launchError = "Node 进程已退出（rc=\(rc)）。NodeMobile 不支持在同一进程里二次启动，请重启 App。"
                }
            }
        }
        t.stackSize = 2 * 1024 * 1024
        t.name = "lumo-node"
        thread = t
        t.start()

        // 等 JS 侧把控制通道端口写进 ipc.json（最多 15 秒）
        for _ in 0..<150 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if readIPC() {
                launching = false
                running = true
                mainState = "idle"
                appendLog("控制通道就绪，Node \(nodeVersion)")
                return true
            }
            if !launching { break }
        }

        launching = false
        if !running {
            launchError = launchError ?? "Node 宿主启动超时（15 秒内没写下 ipc.json），请查看日志"
            appendLog("启动失败：\(launchError ?? "")")
        }
        return running
    }

    private func readIPC() -> Bool {
        guard let d = try? Data(contentsOf: ipcFile),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let port = obj["port"] as? Int, port > 0,
              let token = obj["token"] as? String, !token.isEmpty
        else { return false }
        let version = (obj["node"] as? String) ?? ""
        ipc = NodeHostIPC(port: port, token: token, node: version)
        nodeVersion = version
        return true
    }

    // MARK: 控制通道

    /// 向常驻 Node 发一个控制请求。失败时返回 `["ok": false, "error": "..."]`，不抛错。
    func request(_ method: String, _ path: String,
                 body: [String: Any]? = nil,
                 timeout: TimeInterval = 20) async -> [String: Any] {
        guard let ipc, running else {
            return ["ok": false, "error": "Node 宿主未运行"]
        }
        guard let url = URL(string: "http://127.0.0.1:\(ipc.port)\(path)") else {
            return ["ok": false, "error": "控制通道地址无效"]
        }

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue(ipc.token, forHTTPHeaderField: "x-lumo-token")
        if let body {
            guard let data = try? JSONSerialization.data(withJSONObject: body) else {
                return ["ok": false, "error": "请求参数序列化失败"]
            }
            req.httpBody = data
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 5
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return ["ok": false, "error": "Node 宿主没有返回 HTTP 响应"]
            }
            if http.statusCode == 401 {
                return ["ok": false, "error": "控制通道 token 不匹配（Node 可能已重启）"]
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ["ok": false, "error": "Node 宿主响应不是 JSON（HTTP \(http.statusCode)）"]
            }
            return obj
        } catch {
            return ["ok": false, "error": "请求 Node 宿主失败：\(error.localizedDescription)"]
        }
    }

    /// 读取 main.js 的最新状态（顺带把 GET /status 里的 main 字段同步下来）。
    func syncMainStatus() async {
        guard running else { return }
        let r = await request("GET", "/status", timeout: 8)
        guard (r["ok"] as? Bool) == true, let main = r["main"] as? [String: Any] else { return }
        mainState = (main["state"] as? String) ?? mainState
        let err = (main["error"] as? String) ?? ""
        mainError = err.isEmpty ? nil : err
    }

    /// 触发重新运行 main.js（不会重启 Node 进程）。
    @discardableResult
    func rerunMain() async -> [String: Any] {
        let alive = await ensureStarted()
        guard alive else { return ["ok": false, "error": launchError ?? "Node 宿主未运行"] }
        let r = await request("POST", "/run-main", body: [:], timeout: 60)
        await syncMainStatus()
        return r
    }

    // MARK: 日志/输出

    func appendLog(_ line: String) {
        let text = "[lumo-swift] \(line)\n"
        guard let data = text.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: logURL)
        }
    }

    func logText() -> String {
        (try? String(contentsOf: logURL, encoding: .utf8)) ?? "（暂无日志）"
    }

    func outputText() -> String {
        let u = outputURL
        return (try? String(contentsOf: u, encoding: .utf8)) ?? "（还没有输出）"
    }
}
