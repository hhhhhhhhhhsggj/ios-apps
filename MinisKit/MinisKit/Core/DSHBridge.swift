import Foundation
import Combine
import NodeMobile

// MARK: - 模型

/// 一个 DSH 插件在宿主里的真实状态（来自 Node 侧 status.json / GET /dsh/status）。
struct DSHPluginStatus: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var packageName: String = ""
    var version: String = ""
    var title: String = ""
    var summary: String = ""
    var homepage: String = ""
    /// loaded / needs / failed / disabled / empty
    var state: String = ""
    var reason: String = ""
    var tools: [String] = []
    var notes: [String] = []
    var needs: [String] = []
    var skippedInjects: [String] = []
    var hasClient: Bool = false
    var clientPlatform: String = ""
    var clientEntry: String = ""
    var hasDshGo: Bool = false
    var dir: String = ""

    init?(json: [String: Any]) {
        guard let name = json["name"] as? String, !name.isEmpty else { return nil }
        self.name = name
        packageName = (json["packageName"] as? String) ?? name
        version = (json["version"] as? String) ?? ""
        title = (json["title"] as? String) ?? ""
        summary = (json["description"] as? String) ?? ""
        homepage = (json["homepage"] as? String) ?? ""
        state = (json["state"] as? String) ?? ""
        reason = (json["reason"] as? String) ?? ""
        tools = (json["tools"] as? [String]) ?? []
        notes = (json["notes"] as? [String]) ?? []
        needs = (json["needs"] as? [String]) ?? []
        skippedInjects = (json["skippedInjects"] as? [String]) ?? []
        hasClient = (json["hasClient"] as? Bool) ?? false
        clientPlatform = (json["clientPlatform"] as? String) ?? ""
        clientEntry = (json["clientEntry"] as? String) ?? ""
        hasDshGo = (json["hasDshGo"] as? Bool) ?? false
        dir = (json["dir"] as? String) ?? ""
    }

    var displayName: String { title.isEmpty ? packageName : title }

    var stateLabel: String {
        switch state {
        case "loaded": return "已载入"
        case "needs": return "缺宿主服务"
        case "failed": return "载入失败"
        case "disabled": return "已关闭"
        case "empty": return "无可用入口"
        default: return state.isEmpty ? "未知" : state
        }
    }

    var isLoaded: Bool { state == "loaded" }
    var isProblem: Bool { state == "failed" || state == "needs" || state == "empty" }
}

/// 一个已注册的 DSH 插件工具（name 是暴露给 Lumo 的名字，不带 dsh_ 前缀）。
struct DSHToolInfo: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var originalName: String
    var plugin: String
    var description: String
}

// MARK: - 桥

/// DSH 插件桥：在 NodeMobile 的常驻 Node 进程里跑 dsh-host.mjs，
/// 把插件用 `ctx.tools.register` 注册的工具按真实 DSH 契约接进 Lumo。
///
/// 对外接口保持原样：toolNames / running / log / root / pluginsDir / hostScript /
/// toolsFile / prepare() / start() / refreshTools() / specs() / call(_:args:)。
@MainActor
final class DSHBridge: ObservableObject {
    static let shared = DSHBridge()

    @Published var toolNames: [String] = []
    @Published var running = false
    @Published var log: [String] = []

    /// idle / starting / running / failed
    @Published var state: String = "idle"
    @Published var plugins: [DSHPluginStatus] = []
    @Published var tools: [DSHToolInfo] = []
    @Published var lastError: String?
    @Published var nodeVersion: String = ""
    @Published var warnings: [String] = []
    @Published var busy = false

    private var subs = Set<AnyCancellable>()

    var root: URL { NodeHost.shared.dshRoot }
    var pluginsDir: URL { NodeHost.shared.pluginsDir }
    var hostScript: URL { NodeHost.shared.dshHostScript }
    var toolsFile: URL { NodeHost.shared.toolsFile }
    var statusFile: URL { NodeHost.shared.statusFile }

    init() {
        if !NodeHost.shared.running && !NodeHost.shared.launching {
            // App 刚起来、Node 还没跑：上次留下的 tools.json 是过期清单，
            // 不能让 Tools.swift 把已经调不动的工具发给模型。
            clearStaleTools()
        }
        // 加载上次的插件状态（只用于界面显示，不代表宿主在运行）
        loadStatusFile()

        NodeHost.shared.$running
            .receive(on: RunLoop.main)
            .sink { [weak self] alive in
                Task { @MainActor in
                    guard let self else { return }
                    if !alive {
                        self.running = false
                        if self.state == "running" { self.state = "idle" }
                        self.clearStaleTools()
                    }
                }
            }
            .store(in: &subs)
    }

    // MARK: 文件

    /// 把 Resources/node/ 里的宿主脚本与适配层铺到 Documents/dsh（NodeHost 启动时也会做）。
    func prepare() {
        NodeHost.shared.prepareFiles()
    }

    private func clearStaleTools() {
        try? FileManager.default.removeItem(at: toolsFile)
        toolNames = []
        tools = []
    }

    private func loadStatusFile() {
        guard let d = try? Data(contentsOf: statusFile),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        applyStatus(obj, trusted: false)
    }

    // MARK: 启动 / 刷新

    /// 启动 DSH 插件宿主（若 Node 尚未启动会先启动同一个常驻进程，绝不二次 node_start）。
    func start() {
        guard state != "running" && state != "starting" else { return }
        state = "starting"
        lastError = nil
        busy = true
        Task { @MainActor in
            let alive = await NodeHost.shared.ensureStarted()
            guard alive else {
                self.busy = false
                self.state = "failed"
                self.running = false
                self.lastError = NodeHost.shared.launchError ?? "Node 宿主启动失败"
                self.append("启动失败：\(self.lastError ?? "")")
                return
            }
            let r = await NodeHost.shared.request("POST", "/dsh/start", body: [:], timeout: 120)
            self.busy = false
            self.apply(r)
        }
    }

    /// 重新扫描插件目录并重新载入（同一 Node 进程内，插件用时间戳查询串重新 import）。
    func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let alive = await NodeHost.shared.ensureStarted()
        guard alive else {
            state = "failed"
            running = false
            lastError = NodeHost.shared.launchError ?? "Node 宿主启动失败"
            return
        }
        let r = await NodeHost.shared.request("POST", "/dsh/refresh", body: [:], timeout: 120)
        apply(r)
    }

    /// 宿主在运行时才刷新（插件页开关插件后调用）。
    func refreshIfRunning() async {
        guard running else { return }
        await refresh()
    }

    /// 从宿主拉一次最新状态。
    func fetchStatus() async {
        guard NodeHost.shared.running else { return }
        let r = await NodeHost.shared.request("GET", "/dsh/status", timeout: 15)
        guard (r["ok"] as? Bool) == true else { return }
        if let status = r["status"] as? [String: Any] {
            applyStatus(status, trusted: true)
        } else if state == "idle" {
            // Node 在跑但 DSH 宿主还没启动
            running = false
        }
    }

    private func apply(_ r: [String: Any]) {
        guard (r["ok"] as? Bool) == true else {
            let msg = (r["error"] as? String) ?? "DSH 宿主返回失败"
            state = "failed"
            running = false
            lastError = msg
            append(msg)
            return
        }
        if let status = r["status"] as? [String: Any] {
            applyStatus(status, trusted: true)
        }
    }

    private func applyStatus(_ status: [String: Any], trusted: Bool) {
        Task { @MainActor in DSHInputChipStore.shared.reload() }
        let hostState = (status["state"] as? String) ?? "running"
        nodeVersion = (status["node"] as? String) ?? nodeVersion
        warnings = (status["warnings"] as? [String]) ?? []
        let rawPlugins = (status["plugins"] as? [[String: Any]]) ?? []
        plugins = rawPlugins.compactMap { DSHPluginStatus(json: $0) }
        if trusted {
            // 只有宿主真的在跑时才把工具表当成可用清单；status.json 是上次运行的快照，
            // 拿它去填 toolNames 会让界面显示一堆其实调不动的工具。
            let rawTools = (status["tools"] as? [[String: Any]]) ?? []
            tools = rawTools.compactMap { t in
                guard let n = t["name"] as? String else { return nil }
                return DSHToolInfo(name: n,
                                   originalName: (t["originalName"] as? String) ?? n,
                                   plugin: (t["plugin"] as? String) ?? "",
                                   description: (t["description"] as? String) ?? "")
            }
            toolNames = tools.map(\.name)
            state = hostState
            running = hostState == "running" && NodeHost.shared.running
            let err = (status["lastError"] as? String) ?? ""
            lastError = err.isEmpty ? nil : err
        }
    }

    // MARK: 工具清单（兼容原有接口 + Tools.swift 的读法）

    /// 同步读文档目录里的 tools.json（Node 每次注册变化都会重写它）。
    /// 返回是否有可用工具。
    @discardableResult
    func refreshTools() -> Bool {
        guard let d = try? Data(contentsOf: toolsFile),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else {
            if !toolNames.isEmpty { toolNames = [] }
            return false
        }
        let names = arr.compactMap { $0["name"] as? String }
        if toolNames != names { toolNames = names }
        return !names.isEmpty
    }

    /// 与 Tools.swift 里的 dshSpecs 读同一份工具清单，形状保持一致。
    func specs() -> [ToolSpec] {
        guard let d = try? Data(contentsOf: toolsFile),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]
        else { return [] }
        return arr.compactMap { obj -> ToolSpec? in
            guard let name = obj["name"] as? String, !name.isEmpty else { return nil }
            let desc = (obj["description"] as? String) ?? ""
            let schema = obj["schema"] as? [String: Any] ?? [:]
            let props = schema["properties"] as? [String: Any] ?? [:]
            let required = schema["required"] as? [String] ?? []
            return ToolSpec(name: "dsh_" + name,
                            description: "[DSH 插件] " + desc,
                            parameters: props,
                            required: required)
        }
    }

    // MARK: 调用

    /// 调用插件工具。out 是插件 `output.render` 渲染出的模型可读文本（没有 render 时退回 JSON）。
    /// 失败一律以 `error: ` 开头，并说清真实原因（未运行 / 未知工具 / 参数不合法 / 插件抛错 / 超时）。
    func call(_ rawName: String, args: [String: Any]) async -> String {
        // 网页端插件桥的工具（dsh_web_*）由 DSHWebBridge 负责：
        // Tools.swift 把所有 dsh_ 前缀都先送到这里，这里再按名字分流，不用改 Tools.swift。
        if rawName.hasPrefix("dsh_web_") {
            return await DSHWebBridge.shared.call(rawName, args: args)
        }
        let name = rawName.hasPrefix("dsh_") ? String(rawName.dropFirst(4)) : rawName

        if !NodeHost.shared.running {
            return "error: DSH 插件宿主未运行。请到「设置 → 插件 → DSH 宿主」点「启动」后再调用 \(rawName)。"
        }
        if state != "running" {
            // Node 在跑但 DSH 还没载入插件：如实说明，不偷偷启动
            return "error: DSH 插件宿主还没有载入插件（当前状态：\(state)）。请到「设置 → 插件 → DSH 宿主」点「启动」或「刷新」。"
        }

        let r = await NodeHost.shared.request("POST", "/dsh/call",
                                              body: ["name": name, "args": args],
                                              timeout: 40)
        if (r["ok"] as? Bool) == true {
            if let out = r["out"] as? String, !out.isEmpty { return out }
            return "（插件工具 \(name) 没有返回文本）"
        }
        let msg = (r["error"] as? String) ?? "DSH 工具调用失败（宿主没有给出原因）"
        if let code = r["code"] as? String, !msg.contains(code) {
            append("[call] \(name) 失败 \(code)：\(msg)")
        } else {
            append("[call] \(name) 失败：\(msg)")
        }
        return "error: " + msg
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 200 { log.removeFirst(log.count - 200) }
        NodeHost.shared.appendLog("[dsh-bridge] " + line)
    }
}
