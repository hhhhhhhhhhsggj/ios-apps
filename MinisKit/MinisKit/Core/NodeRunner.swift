import Foundation
import NodeMobile
import Combine

/// node_start 全进程只能成功启动一次（NodeMobile 不支持二次初始化）。
/// NodeRunner 与 DSHBridge 共用这一道门，改走 NodeHost 的同一个常驻 Node 进程。
@MainActor
enum NodeGate {
    static var claimed = false
    static func claim() -> Bool {
        if claimed { return false }
        claimed = true
        return true
    }
}

/// Node.js 运行时（NodeMobile）：在 App 内跑 JS / Node 脚本。
///
/// 现在真正的进程由 `NodeHost` 持有：一次 node_start 同时承载
/// `Documents/node/main.js`（这里的入口）和 DSH 插件宿主，所以这里只是门面，
/// 原有属性与方法保持不变（running / lastError / log / dir / entry / logURL /
/// start() / outputText() / logText() / seedScript()）。
@MainActor
final class NodeRunner: ObservableObject {
    static let shared = NodeRunner()

    @Published var running = false
    @Published private(set) var executing = false
    @Published var lastError: String?
    @Published var log: [String] = []
    /// main.js 这次运行的结果：idle / running / done / failed / missing / stopped
    @Published var mainState: String = "idle"
    @Published var mainError: String?

    private var subs = Set<AnyCancellable>()

    var dir: URL { NodeHost.shared.dir }
    var entry: URL { NodeHost.shared.mainEntry }
    var logURL: URL { NodeHost.shared.logURL }

    init() {
        let host = NodeHost.shared
        host.$running
            .receive(on: RunLoop.main)
            .sink { [weak self] alive in
                Task { @MainActor in self?.running = alive }
            }
            .store(in: &subs)
        host.$launchError
            .receive(on: RunLoop.main)
            .sink { [weak self] err in
                Task { @MainActor in self?.lastError = err }
            }
            .store(in: &subs)
        host.$mainState
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                Task { @MainActor in self?.mainState = state }
            }
            .store(in: &subs)
        host.$mainError
            .receive(on: RunLoop.main)
            .sink { [weak self] err in
                Task { @MainActor in self?.mainError = err }
            }
            .store(in: &subs)
        running = host.running
        lastError = host.launchError
    }

    /// 写一个默认脚本，方便用户改
    func seedScript() {
        NodeHost.shared.seedMainScript()
    }

    /// 启动（或复用）常驻 Node 并运行 main.js。重复点击不会二次 node_start。
    func start() {
        guard !executing else { return }
        executing = true
        lastError = nil
        Task {
            defer { executing = false }
            let result = await NodeHost.shared.rerunMain()
            if (result["ok"] as? Bool) != true {
                self.lastError = (result["error"] as? String) ?? NodeHost.shared.mainError ?? "运行失败"
            }
        }
    }

    /// 只重跑 main.js（不动 DSH 宿主，不重启 Node）。
    func rerunMain() async {
        let r = await NodeHost.shared.rerunMain()
        if (r["ok"] as? Bool) != true {
            lastError = (r["error"] as? String) ?? "main.js 运行失败"
        } else {
            lastError = nil
        }
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 200 { log.removeFirst(log.count - 200) }
        NodeHost.shared.appendLog("[node] " + line)
    }

    /// 看上一次脚本是否写了输出
    func outputText() -> String {
        NodeHost.shared.outputText()
    }

    func logText() -> String {
        NodeHost.shared.logText()
    }
}
