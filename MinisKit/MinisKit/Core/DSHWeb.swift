import Foundation
import Combine
import SwiftUI
import WebKit

// MARK: - 模型

/// 一个可以在网页端（WKWebView）打开的 DSH 插件。
/// 来源：直接扫描 Documents/dsh/plugins 里的 package.json（已安装、没被关闭、带浏览器半侧入口的包）；
/// status.json 只在有记录时补充宿主半侧状态。
struct DSHWebPlugin: Identifiable, Hashable {
    /// 插件目录名（同时也是暴露给工具/模型的 ID）
    var id: String
    var packageName: String
    var title: String
    var version: String
    /// 宿主半侧状态：loaded / needs / failed / empty
    var hostState: String
    var hostReason: String
    /// package.json 声明的浏览器半侧入口（相对包根）
    var clientEntry: String
    /// 解析并校验过的入口绝对路径（在 Documents/dsh/plugins 之内）
    var entryPath: String
    var entryExists: Bool
    var clientPlatform: String
    var dirPath: String
    var homepage: String
    /// package.json 里的 description（界面简介用）
    var summary: String = ""

    var displayName: String { title.isEmpty ? packageName : title }

    /// 宿主半侧标签。网页端能不能打开只看包里的浏览器入口，和这里无关。
    var hostLabel: String {
        switch hostState {
        case "loaded": return "已载入"
        case "needs": return "缺宿主服务"
        case "failed": return "载入失败"
        case "empty": return "无入口"
        case "disabled": return "已关闭"
        case "unknown": return "宿主未扫描"
        default: return hostState.isEmpty ? "未知" : hostState
        }
    }

    /// 网页端是独立的一份浏览器代码，宿主半侧的状态只做提示，不替它下结论。
    var hostNote: String {
        if hostReason.isEmpty { return "" }
        return "宿主半侧：\(hostLabel) — \(hostReason)"
    }
}

/// 网页端插件注册到的一处界面（页面调起的目标）。
struct DSHWebViewInfo: Identifiable, Hashable {
    var id: String
    /// page（页面组件 / main 面板）/ pane（右侧栏标签页正文）/ entry（侧栏入口，指向它的面板）/ slot（其它插槽）
    var kind: String
    var title: String
    var openable: Bool
    var reason: String

    var kindLabel: String {
        switch kind {
        case "page": return "页面组件"
        case "pane": return "侧栏标签页"
        case "entry": return "侧栏入口"
        case "slot": return "插槽"
        default: return kind.isEmpty ? "视图" : kind
        }
    }
}

/// 一次网页端载入 / 调起的真实结果。
struct DSHWebLoadOutcome {
    var ok: Bool
    var pluginID: String
    var title: String
    var module: String
    var views: [DSHWebViewInfo]
    var notes: [String]
    var exports: [String]
    var needs: [String]
    var error: String
    var viewError: String
    var activeView: String
    var at: Date

    static func failure(_ pluginID: String, _ title: String, _ error: String) -> DSHWebLoadOutcome {
        DSHWebLoadOutcome(ok: false, pluginID: pluginID, title: title, module: "", views: [],
                          notes: [], exports: [], needs: [], error: error, viewError: "",
                          activeView: "", at: Date())
    }

    var shortState: String {
        if ok {
            let open = views.filter(\.openable).count
            return "已载入，注册视图 \(views.count) 个（可打开 \(open) 个）"
        }
        return "载入失败：" + String(error.prefix(80))
    }

    /// 给模型看的多行详情。
    var detailLines: [String] {
        var lines: [String] = []
        lines.append("上次网页端载入：\(ok ? "成功" : "失败")" + (module.isEmpty ? "" : "（模块形态 \(module)）"))
        if !error.isEmpty { lines.append("失败原因：\(error)") }
        if !needs.isEmpty { lines.append("缺少的客户端服务：\(needs.joined(separator: "、"))") }
        if !exports.isEmpty { lines.append("模块导出：\(exports.joined(separator: ", "))") }
        if views.isEmpty {
            lines.append("注册视图：0 个")
        } else {
            lines.append("注册视图 \(views.count) 个：")
            for v in views {
                if v.openable {
                    lines.append("  · \(v.id)（\(v.kindLabel)：\(v.title)）可打开")
                } else {
                    lines.append("  · \(v.id)（\(v.kindLabel)：\(v.title)）不可独立渲染 — \(v.reason)")
                }
            }
        }
        if !activeView.isEmpty { lines.append("当前显示：\(activeView)") }
        if !viewError.isEmpty { lines.append("视图错误：\(viewError)") }
        if !notes.isEmpty { lines.append("备注：" + notes.joined(separator: "；")) }
        lines.append("时间：\(DSHWebLoadOutcome.stamp.string(from: at))")
        return lines
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

/// 写方法（POST / PUT）调用前的用户确认（每次调用一条，默认拒绝）。
struct DSHWebWritePrompt: Identifiable, Equatable {
    var id = UUID()
    var pluginID: String
    var method: String
    var path: String
    var source: String
}

/// 一次打开请求（也当作 SwiftUI fullScreenCover 的 item）。
struct DSHWebRequest: Identifiable, Equatable {
    var id = UUID()
    var pluginID: String
    var viewID: String?
}

// MARK: - 已安装插件登记（非隔离，工具清单 specs 也要用）

/// 只从 Documents/dsh 读：plugins/*/package.json（真实文件）+ disabled.json（开关）+ status.json（宿主快照，可选）。
/// 这里不做任何代码执行，只做路径/后缀/大小校验。
enum DSHWebRegistry {
    static let maxSourceBytes = 4 * 1024 * 1024
    static let allowedExtensions: Set<String> = ["js", "mjs", "cjs"]

    static var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var dshRoot: URL { docs.appendingPathComponent("dsh", isDirectory: true) }
    static var pluginsDir: URL { dshRoot.appendingPathComponent("plugins", isDirectory: true) }
    static var statusFile: URL { dshRoot.appendingPathComponent("status.json") }
    static var disabledFile: URL { dshRoot.appendingPathComponent("disabled.json") }

    static func readDisabled() -> Set<String> {
        guard let d = try? Data(contentsOf: disabledFile),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [String] else { return [] }
        return Set(arr)
    }

    private static func realPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// 从 package.json 解析浏览器半侧入口（exports['./client'] / dsh.client / lib/client.js）。
    /// 只看文件，不执行任何代码。
    static func clientEntryOf(pkg: [String: Any], dir: URL) -> (entry: String, platform: String)? {
        let dsh = pkg["dsh"] as? [String: Any]
        let client = dsh?["client"] as? [String: Any]
        var platform = "web"
        if let p = client?["platform"] as? String, !p.isEmpty { platform = p }

        var declared = false
        if client != nil { declared = true }

        var entry: String?
        if let exp = pkg["exports"] as? [String: Any] {
            if let raw = exp["./client"] {
                if let str = raw as? String { entry = str }
                else if let dict = raw as? [String: Any] {
                    entry = (dict["default"] as? String) ?? (dict["import"] as? String) ?? (dict["browser"] as? String)
                }
                if entry != nil { declared = true }
            }
        } else if let raw = pkg["exports"] as? String, raw.lowercased().contains("client") {
            entry = raw
            declared = true
        }
        if entry == nil, let c = client?["entry"] as? String, !c.isEmpty { entry = c }
        if entry == nil, let c = pkg["client"] as? String, !c.isEmpty { entry = c; declared = true }

        let fallback = "lib/client.js"
        let fallbackURL = dir.appendingPathComponent(fallback)
        let fallbackExists = FileManager.default.fileExists(atPath: fallbackURL.path)
        if entry == nil && (declared || fallbackExists) { entry = fallback }

        guard declared || fallbackExists, let e = entry, !e.isEmpty else { return nil }
        var clean = e.trimmingCharacters(in: .whitespaces)
        while clean.hasPrefix("./") { clean.removeFirst(2) }
        guard !clean.isEmpty, !clean.hasPrefix("/") else { return nil }
        return (clean, platform)
    }

    /// status.json 只是上次宿主运行的快照：只用来补充「宿主半侧」显示，不决定网页端能不能打开。
    private static func hostStatusByName() -> [String: [String: Any]] {
        guard let data = try? Data(contentsOf: statusFile),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["plugins"] as? [[String: Any]] else { return [:] }
        var map: [String: [String: Any]] = [:]
        for p in raw {
            if let n = p["name"] as? String { map[n] = p }
            if let pn = p["packageName"] as? String, map[pn] == nil { map[pn] = p }
        }
        return map
    }

    /// 已安装且启用、带网页入口的插件（按目录名排序）。
    /// 直接扫描 Documents/dsh/plugins 里的 package.json：不依赖 status.json 这个旧缓存，
    /// 所以宿主没启动过、或者 status.json 过期时，已装插件照样能直接打开。
    static func installed() -> [DSHWebPlugin] {
        let fm = FileManager.default
        let disabled = readDisabled()
        let rootReal = realPath(pluginsDir)
        let hostMap = hostStatusByName()

        let dirs = (try? fm.contentsOfDirectory(at: pluginsDir,
                                               includingPropertiesForKeys: [.isDirectoryKey],
                                               options: [.skipsHiddenFiles])) ?? []
        var out: [DSHWebPlugin] = []

        for dirURL in dirs {
            let dirName = dirURL.lastPathComponent
            guard (try? dirURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }

            // npm tarball 里所有文件都在 package/ 下，PluginInstaller 按原路径解压，
            // 所以 plugins/<name>/package/package.json 这种嵌套布局也要认。
            var pkgRoot = dirURL
            if !fm.fileExists(atPath: pkgRoot.appendingPathComponent("package.json").path) {
                let nested = dirURL.appendingPathComponent("package", isDirectory: true)
                if fm.fileExists(atPath: nested.appendingPathComponent("package.json").path) { pkgRoot = nested }
            }
            guard let pkgData = try? Data(contentsOf: pkgRoot.appendingPathComponent("package.json")),
                  let pkg = try? JSONSerialization.jsonObject(with: pkgData) as? [String: Any] else { continue }

            let packageName = (pkg["name"] as? String) ?? dirName
            if disabled.contains(dirName) || disabled.contains(packageName) { continue }

            guard let client = clientEntryOf(pkg: pkg, dir: pkgRoot) else { continue }
            if !client.platform.isEmpty && client.platform != "web" { continue }

            let dirReal = realPath(pkgRoot)
            guard dirReal.hasPrefix(rootReal + "/") else { continue }
            let candidate = pkgRoot.appendingPathComponent(client.entry).standardizedFileURL
            let entryReal = realPath(candidate)
            let inside = entryReal.hasPrefix(dirReal + "/") && allowedExtensions.contains(candidate.pathExtension.lowercased())
            var exists = false
            if inside,
               let values = try? URL(fileURLWithPath: entryReal).resourceValues(forKeys: [.isRegularFileKey]),
               values.isRegularFile == true {
                exists = fm.fileExists(atPath: entryReal)
            }

            let host = hostMap[dirName] ?? hostMap[packageName]
            let hostState = (host?["state"] as? String) ?? "unknown"
            var hostReason = (host?["reason"] as? String) ?? ""
            if host == nil {
                hostReason = "宿主还没扫描过这个插件；网页端只跑包里的浏览器入口，不需要宿主半侧"
            }
            if hostState == "disabled" { continue }

            let pkgTitle = (pkg["title"] as? String) ?? ""
            out.append(DSHWebPlugin(
                id: dirName,
                packageName: packageName,
                title: (host?["title"] as? String) ?? pkgTitle,
                version: (pkg["version"] as? String) ?? (host?["version"] as? String) ?? "",
                hostState: hostState,
                hostReason: hostReason,
                clientEntry: client.entry,
                entryPath: entryReal,
                entryExists: exists,
                clientPlatform: client.platform.isEmpty ? "web" : client.platform,
                dirPath: dirReal,
                homepage: (pkg["homepage"] as? String) ?? (host?["homepage"] as? String) ?? "",
                summary: (pkg["description"] as? String) ?? (host?["description"] as? String) ?? ""))
        }
        return out.sorted { $0.id < $1.id }
    }

    static func lookup(_ id: String) -> DSHWebPlugin? {
        let key = id.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        return installed().first { $0.id == key || $0.packageName == key }
    }

    /// 读插件网页端源码（只有校验通过的已安装插件文件才读；不联网、不 eval）。
    static func clientSource(_ p: DSHWebPlugin) -> (code: String, error: String?) {
        let rootReal = realPath(pluginsDir)
        let fileURL = URL(fileURLWithPath: p.entryPath)
        let real = realPath(fileURL)
        guard real.hasPrefix(rootReal + "/") else {
            return ("", "网页入口 \(p.clientEntry) 不在 Documents/dsh/plugins 里，已拒绝读取")
        }
        let ext = fileURL.pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else {
            return ("", "网页入口后缀 .\(ext) 不是 JS 文件，已拒绝读取")
        }
        guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true,
              let size = values.fileSize else {
            return ("", "读不到网页入口文件：\(p.clientEntry)")
        }
        guard size > 0 else { return ("", "网页入口文件是空的：\(p.clientEntry)") }
        guard size <= maxSourceBytes else {
            return ("", "网页入口文件 \(size) 字节，超过 \(maxSourceBytes) 字节上限，已拒绝载入")
        }
        guard let data = try? Data(contentsOf: fileURL) else {
            return ("", "读取网页入口文件失败：\(p.clientEntry)")
        }
        guard let code = String(data: data, encoding: .utf8) else {
            return ("", "网页入口文件不是 UTF-8 文本：\(p.clientEntry)")
        }
        return (code, nil)
    }
}

// MARK: - 受限兼容层：插件自己的 /plugins/<id>/ 与 /api/<id>/ 路由

/// Lumo 没有 DSH 的 webServer（宿主 HTTP 服务）。真实市场插件（如 dsh-go-workbuddy）的页面会请求
/// 自己的 /plugins/dsh-go-workbuddy/oauth 之类路由；这里给一层「受限兼容层」，绝不做任意代理：
///   - 路由表只从插件静态输入来：package.json 的 dsh.webServer.routes / 静态入口里的 webServer.get(…)、
///     以及用户在本机配置 Documents/dsh/config/<id>.json 里明确写的 web.routes；
///   - 只允许当前已载入插件访问它自己的 /plugins/<自身 id>/ 与 /api/<自身 id>/，别的插件 id 一律 403；
///   - 默认只读 GET / HEAD；POST / PUT 必须在配置里明确声明（allowWrite + 声明写路由），
///     并在每次转发前由用户在界面上确认一次；
///   - 转发只连本机回环（127.0.0.1 / localhost / ::1），10 秒超时，响应 ≤ 2MB，并发 ≤ 2，
///     请求不带页面 Cookie / Authorization / API key，响应丢掉 Set-Cookie；
///   - 没声明的路由 → 真实 JSON 404（code = ROUTE_NOT_DECLARED），页面拿到 status + body。
struct DSHWebRoute: Hashable {
    var method: String
    var path: String
    var write: Bool
    var source: String
}

enum DSHWebRouteLimits {
    static let maxResponseBytes = 2 * 1024 * 1024
    static let maxConcurrent = 2
    static let timeout: TimeInterval = 10
    static let maxEntryScanBytes = 512 * 1024
    static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]
    static let readMethods: Set<String> = ["GET", "HEAD"]
    static let writeMethods: Set<String> = ["POST", "PUT"]
    static let allMethods: Set<String> = ["GET", "HEAD", "POST", "PUT"]
}

struct DSHWebRouteTable {
    var pluginID: String = ""
    var routes: [DSHWebRoute] = []
    /// 本机回环 webServer 地址（如 http://127.0.0.1:PORT）；没有配置就只声明不转发。
    var base: String = ""
    /// 用户在本机配置里明确允许写方法（POST / PUT）。
    var allowWrite: Bool = false
    var notes: [String] = []

    var summary: String {
        if routes.isEmpty { return "静态清单里没有声明任何 /plugins/\(pluginID)/ 或 /api/\(pluginID)/ 路由" }
        return routes.map { "\($0.method) \($0.path)" }.joined(separator: "、")
    }
}

enum DSHWebRouteScanner {
    static func normalized(_ raw: String) -> String? {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, p.hasPrefix("/") else { return nil }
        if p.contains("..") || p.contains("\\") || p.contains("//") { return nil }
        if p.split(separator: "/").count < 3 { return nil }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// 路由必须属于这个插件自己：/plugins/<id>/… 或 /api/<id>/…
    static func owned(_ path: String, pluginID: String) -> Bool {
        guard !pluginID.isEmpty else { return false }
        return path.hasPrefix("/plugins/\(pluginID)/") || path.hasPrefix("/api/\(pluginID)/")
    }

    static func method(_ raw: Any?) -> String {
        let m = ((raw as? String) ?? "GET").trimmingCharacters(in: .whitespaces).uppercased()
        return DSHWebRouteLimits.allMethods.contains(m) ? m : ""
    }

    private static func accept(_ list: [Any], pluginID: String, source: String, into out: inout [DSHWebRoute]) {
        for item in list {
            var methodValue = "GET"
            var path = ""
            var write = false
            if let s = item as? String {
                let parts = s.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
                if parts.count == 2 { methodValue = DSHWebRouteScanner.method(parts[0]); path = parts[1] } else { path = parts[0] }
            } else if let d = item as? [String: Any] {
                methodValue = DSHWebRouteScanner.method(d["method"])
                path = (d["path"] as? String) ?? ""
                write = (d["write"] as? Bool) ?? false
            } else { continue }
            guard let clean = normalized(path), owned(clean, pluginID: pluginID) else { continue }
            let m = DSHWebRouteLimits.allMethods.contains(methodValue) ? methodValue : ""
            guard !m.isEmpty else { continue }
            if DSHWebRouteLimits.writeMethods.contains(m) { write = true }
            if out.contains(where: { $0.method == m && $0.path == clean }) { continue }
            out.append(DSHWebRoute(method: m, path: clean, write: write, source: source))
        }
    }

    /// package.json 里的静态声明：dsh.webServer.routes / dsh.web.routes / dsh.routes（字符串或对象数组）。
    static func manifestRoutes(pkg: [String: Any], pluginID: String) -> [DSHWebRoute] {
        var out: [DSHWebRoute] = []
        let dsh = pkg["dsh"] as? [String: Any]
        let webServer = dsh?["webServer"] as? [String: Any]
        if let list = webServer?["routes"] as? [Any] { accept(list, pluginID: pluginID, source: "package.json dsh.webServer.routes", into: &out) }
        let web = dsh?["web"] as? [String: Any]
        if let list = web?["routes"] as? [Any] { accept(list, pluginID: pluginID, source: "package.json dsh.web.routes", into: &out) }
        if let list = dsh?["routes"] as? [Any] { accept(list, pluginID: pluginID, source: "package.json dsh.routes", into: &out) }
        return out
    }

    static func manifestBase(pkg: [String: Any]) -> String {
        let dsh = pkg["dsh"] as? [String: Any]
        let webServer = dsh?["webServer"] as? [String: Any]
        return (webServer?["base"] as? String) ?? (dsh?["webBase"] as? String) ?? ""
    }

    /// 静态入口里真实出现的 webServer.get('/plugins/<id>/…') / post / put 声明。
    /// 只读包内入口文件（≤512KB 文本），不执行任何代码。
    static func entryRoutes(fileURL: URL, pluginID: String) -> [DSHWebRoute] {
        guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize,
              size > 0, size <= DSHWebRouteLimits.maxEntryScanBytes,
              let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let pattern = #"webServer\s*\.\s*(get|post|put|head)\s*\(\s*['"]([^'"]+)['"]"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        var out: [DSHWebRoute] = []
        for m in re.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            guard m.numberOfRanges >= 3 else { continue }
            let verb = ns.substring(with: m.range(at: 1)).uppercased()
            let raw = ns.substring(with: m.range(at: 2))
            guard let clean = normalized(raw), owned(clean, pluginID: pluginID) else { continue }
            if out.contains(where: { $0.method == verb && $0.path == clean }) { continue }
            out.append(DSHWebRoute(method: verb, path: clean, write: DSHWebRouteLimits.writeMethods.contains(verb),
                                   source: "入口 webServer.\(verb.lowercased()) 声明"))
        }
        return out
    }

    /// 本机配置（Documents/dsh/config/<id>.json）里用户明确写的 web 段。
    static func configured(pluginID: String) -> (routes: [Any], base: String, allowWrite: Bool) {
        let safe = pluginID.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let url = DSHConfigStore.root.appendingPathComponent(safe + ".json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let web = obj["web"] as? [String: Any] else { return ([], "", false) }
        return ((web["routes"] as? [Any]) ?? [], (web["base"] as? String) ?? "", (web["allowWrite"] as? Bool) ?? false)
    }

    /// 汇总一个已启用插件的受限路由表。
    static func table(for plugin: DSHWebPlugin) -> DSHWebRouteTable {
        var routes: [DSHWebRoute] = []
        var notes: [String] = []
        var base = ""
        let pkgRoot = URL(fileURLWithPath: plugin.dirPath)
        if let data = try? Data(contentsOf: pkgRoot.appendingPathComponent("package.json")),
           let pkg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            routes += manifestRoutes(pkg: pkg, pluginID: plugin.id)
            base = manifestBase(pkg: pkg)
        }
        if plugin.entryExists {
            routes += entryRoutes(fileURL: URL(fileURLWithPath: plugin.entryPath), pluginID: plugin.id)
        }
        let cfg = configured(pluginID: plugin.id)
        if !cfg.routes.isEmpty { accept(cfg.routes, pluginID: plugin.id, source: "本机配置 web.routes", into: &routes) }
        if !cfg.base.isEmpty { base = cfg.base }
        if !base.isEmpty, !DSHWebRouteLimits.loopbackHosts.contains(DSHWebRouteGate.host(base).lowercased()) {
            notes.append("配置的 webServer 地址 \(base) 不是本机回环，兼容层不会转发")
            base = ""
        }
        if cfg.allowWrite {
            let hasWrite = routes.contains { $0.write }
            if hasWrite {
                notes.append("本机配置允许写方法：POST / PUT 每次调用前都要用户在界面上确认一次")
            } else {
                notes.append("本机配置开了 allowWrite，但静态清单里没有任何写路由声明，写方法仍然不会被放行")
            }
        }
        if routes.isEmpty {
            notes.append("没有在静态清单里找到这个插件的 /plugins/\(plugin.id)/ 或 /api/\(plugin.id)/ 路由；页面请求这些地址会拿到真实的 JSON 404（ROUTE_NOT_DECLARED），不会被代理")
        }
        return DSHWebRouteTable(pluginID: plugin.id, routes: routes, base: base,
                                allowWrite: cfg.allowWrite && routes.contains { $0.write }, notes: notes)
    }
}

/// 判定结果（Swift 侧和 runtime.js 的 resolveRoute 同一套规则）。
struct DSHWebRouteDecision {
    var allowed: Bool
    var status: Int
    var code: String
    var message: String
    var method: String
    var path: String
    var target: String
    var extra: [String: Any] = [:]

    static func deny(_ status: Int, _ code: String, _ message: String, method: String = "", path: String = "", extra: [String: Any] = [:]) -> DSHWebRouteDecision {
        DSHWebRouteDecision(allowed: false, status: status, code: code, message: message, method: method, path: path, target: "", extra: extra)
    }
}

enum DSHWebRouteGate {
    static func host(_ base: String) -> String {
        guard let u = URL(string: base), let h = u.host else { return "" }
        return h
    }

    static func isLoopback(_ base: String) -> Bool {
        guard let u = URL(string: base), let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let h = u.host?.lowercased() else { return false }
        return DSHWebRouteLimits.loopbackHosts.contains(h)
    }

    /// 拆路径：返回 (kind, owner, path, bad, query)。
    static func parse(_ raw: String) -> (kind: String, owner: String, path: String, bad: Bool, query: String) {
        let noHash = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? raw
        var path = noHash
        var query = ""
        if let q = noHash.firstIndex(of: "?") {
            path = String(noHash[noHash.startIndex..<q])
            query = String(noHash[q...])
        }
        if let schemeRange = path.range(of: "://") {
            let after = String(path[schemeRange.upperBound...])
            path = after.firstIndex(of: "/").map { String(after[$0...]) } ?? "/"
        }
        if !path.hasPrefix("/") { path = "/" + path }
        let decoded = path.removingPercentEncoding ?? ""
        let lowered = path.lowercased()
        if decoded.contains("..") || decoded.contains("\\") || decoded.contains("\0") || decoded.contains("//")
            || lowered.contains("%2e") || lowered.contains("%2f") {
            return ("", "", path, true, query)
        }
        let segs = decoded.split(separator: "/").map(String.init)
        guard let head = segs.first, head == "plugins" || head == "api" else { return ("", "", path, false, query) }
        guard segs.count >= 2 else { return (head, "", path, true, query) }
        return (head, segs[1], "/" + segs.joined(separator: "/"), false, query)
    }

    static let pluginPathPrefixes = ["/plugins/", "/api/"]

    static func looksLikePluginRoute(_ path: String) -> Bool {
        pluginPathPrefixes.contains { path.hasPrefix($0) }
    }

    /// 核心判定：只有「当前插件自己的路径 + 静态声明的路由 + 允许的方法」才放行。
    static func decide(method rawMethod: String, path rawPath: String, table: DSHWebRouteTable, writeConfirmed: Bool) -> DSHWebRouteDecision {
        let method = rawMethod.uppercased()
        let parsed = parse(rawPath)
        let target = parsed.path.isEmpty ? rawPath : parsed.path + parsed.query
        if parsed.bad {
            return .deny(400, "BAD_PATH", "路由路径不合法（含 .. / // / 编码穿越）：\(String(rawPath.prefix(160)))", method: method, path: parsed.path)
        }
        if parsed.kind.isEmpty {
            return .deny(404, "NOT_PLUGIN_ROUTE", "这不是插件路由：\(parsed.path)。Lumo 网页端只处理已启用插件自己的 /plugins/<id>/ 与 /api/<id>/ 路由。", method: method, path: parsed.path)
        }
        if table.pluginID.isEmpty {
            return .deny(404, "NO_PLUGIN_LOADED", "当前网页端还没有载入任何插件，没有路由表：\(target)", method: method, path: parsed.path)
        }
        if parsed.owner != table.pluginID {
            return .deny(403, "FORBIDDEN_PLUGIN", "已载入的插件 \(table.pluginID) 不能访问插件 \(parsed.owner) 的路由（\(target)）。每个插件只能访问它自己的 /plugins/\(table.pluginID)/ 与 /api/\(table.pluginID)/。", method: method, path: parsed.path)
        }
        if !DSHWebRouteLimits.allMethods.contains(method) {
            return .deny(405, "METHOD_NOT_ALLOWED", "兼容层只支持 GET / HEAD（默认只读）；\(method) 不在允许的方法里：\(target)", method: method, path: parsed.path, extra: ["allow": "GET, HEAD"])
        }
        var hit = table.routes.first { $0.method == method && matches($0.path, parsed.path) }
        if hit == nil && method == "HEAD" {
            hit = table.routes.first { $0.method == "GET" && matches($0.path, parsed.path) }
        }
        guard let route = hit else {
            var hint = "插件 \(table.pluginID) 没有在静态清单（package.json 的 dsh.webServer.routes / 入口里用 webServer.\(method.lowercased()) 声明的路由 / 本机配置）里声明 \(method) \(parsed.path)。Lumo 没有 DSH 的 webServer 宿主服务，也不会代理任意 URL，所以这条路由真实不存在。"
            if DSHWebRouteLimits.writeMethods.contains(method) {
                hint += " 写方法（POST / PUT）还必须在配置里明确声明并在调用前由用户确认。"
            }
            return .deny(404, "ROUTE_NOT_DECLARED", hint, method: method, path: parsed.path,
                         extra: ["declared": table.routes.count, "declaredRoutes": table.routes.map { "\($0.method) \($0.path)" }])
        }
        if route.write || DSHWebRouteLimits.writeMethods.contains(method) {
            if !table.allowWrite {
                return .deny(403, "WRITE_NOT_ENABLED", "\(method) \(parsed.path) 是写方法：兼容层默认只读，必须在插件本机配置里明确声明允许写（web.allowWrite + web.routes），并且每次调用前由用户确认。", method: method, path: parsed.path)
            }
            if !writeConfirmed {
                return .deny(403, "WRITE_NEEDS_CONFIRMATION", "\(method) \(parsed.path) 需要用户确认后才能发送；这一次没有确认，所以没有转发。", method: method, path: parsed.path)
            }
        }
        guard !table.base.isEmpty else {
            return .deny(503, "WEB_SERVER_UNCONFIGURED", "路由 \(method) \(parsed.path) 已在静态清单里声明，但没有配置本机回环 webServer 地址（如 http://127.0.0.1:PORT）。Lumo 不会去外部地址找它。", method: method, path: parsed.path)
        }
        guard isLoopback(table.base) else {
            return .deny(403, "NON_LOOPBACK_BASE", "配置的 webServer 地址不是本机回环（127.0.0.1 / localhost / ::1），兼容层拒绝转发：\(table.base)", method: method, path: parsed.path)
        }
        guard let url = URL(string: table.base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + parsed.path + parsed.query) else {
            return .deny(400, "BAD_URL", "拼出的本机转发地址不合法：\(table.base)\(parsed.path)", method: method, path: parsed.path)
        }
        return DSHWebRouteDecision(allowed: true, status: 200, code: "OK", message: "", method: method, path: parsed.path, target: url.absoluteString)
    }

    static func matches(_ pattern: String, _ path: String) -> Bool {
        if pattern == path { return true }
        if pattern.hasSuffix("/*") {
            let head = String(pattern.dropLast())
            return path.hasPrefix(head)
        }
        return false
    }

    static func jsonBody(_ d: DSHWebRouteDecision) -> Data {
        var payload: [String: Any] = ["ok": false, "code": d.code, "error": d.message]
        for (k, v) in d.extra { payload[k] = v }
        return (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{\"ok\":false}".utf8)
    }
}

/// 转发到本机回环 webServer 的受限代理：10 秒超时、响应 ≤ 2MB、并发 ≤ 2、绝不转发 Cookie / API key。
actor DSHWebRouteProxy {
    static let shared = DSHWebRouteProxy()
    private var inFlight = 0

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.httpCookieAcceptPolicy = .never
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.timeoutIntervalForRequest = DSHWebRouteLimits.timeout
        cfg.timeoutIntervalForResource = DSHWebRouteLimits.timeout
        return URLSession(configuration: cfg)
    }()

    private func acquire() async {
        while inFlight >= DSHWebRouteLimits.maxConcurrent {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        inFlight += 1
    }

    private func release() { inFlight = max(0, inFlight - 1) }

    func forward(method: String, url: String, body: Data?) async -> DSHWebRouteFetch {
        guard let target = URL(string: url) else {
            return .failure(400, "BAD_URL", "转发地址不合法：\(String(url.prefix(160)))")
        }
        await acquire()
        defer { release() }
        var req = URLRequest(url: target)
        req.httpMethod = method
        req.timeoutInterval = DSHWebRouteLimits.timeout
        // 只带最小安全头：绝不带页面 Cookie / Authorization / API key
        req.setValue("application/json, text/plain; */*", forHTTPHeaderField: "Accept")
        if let body = body, !body.isEmpty {
            req.httpBody = body
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        req.httpShouldHandleCookies = false
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(502, "WEB_SERVER_BAD_RESPONSE", "本机 webServer 回的不是 HTTP 响应")
            }
            if data.count > DSHWebRouteLimits.maxResponseBytes {
                return .failure(502, "RESPONSE_TOO_LARGE", "本机 webServer 响应 \(data.count) 字节，超过 \(DSHWebRouteLimits.maxResponseBytes) 字节上限，已拒绝")
            }
            let mime = http.value(forHTTPHeaderField: "Content-Type") ?? "application/json; charset=utf-8"
            return DSHWebRouteFetch.success(status: http.statusCode, mime: mime, body: data)
        } catch let error as URLError where error.code == .timedOut {
            return .failure(504, "WEB_SERVER_TIMEOUT", "本机 webServer \(Int(DSHWebRouteLimits.timeout)) 秒内没有响应：\(method) \(url)")
        } catch {
            return .failure(502, "WEB_SERVER_UNREACHABLE", "没能连上本机 webServer：\(error.localizedDescription)。Lumo 没有 DSH 的 webServer 宿主服务，不会去外部地址找它。")
        }
    }
}

struct DSHWebRouteFetch {
    var ok: Bool
    var status: Int
    var mime: String
    var body: Data
    var code: String
    var message: String

    static func success(status: Int, mime: String, body: Data) -> DSHWebRouteFetch {
        DSHWebRouteFetch(ok: true, status: status, mime: mime, body: body, code: "", message: "")
    }

    static func failure(_ status: Int, _ code: String, _ message: String) -> DSHWebRouteFetch {
        let payload: [String: Any] = ["ok": false, "code": code, "error": message]
        let body = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
        return DSHWebRouteFetch(ok: false, status: status, mime: "application/json; charset=utf-8", body: body, code: code, message: message)
    }

    var isJSON: Bool { mime.lowercased().contains("json") }
}

/// 网页端请求插件路由时的统一入口：用当前已载入插件的路由表判定 → 必要时请求用户确认 → 转发或回真实 JSON。
@MainActor
final class DSHWebRouteCompat {
    static let shared = DSHWebRouteCompat()

    private(set) var table = DSHWebRouteTable()
    /// 由 DSHWebBridge 装上：写方法转发前弹一次用户确认。没装就等于拒绝。
    var confirmWrite: ((DSHWebRoute, String) async -> Bool)?
    /// 最近一次判定（界面/工具读真实状态用）。
    private(set) var lastDecision: DSHWebRouteDecision?
    private(set) var requestCount = 0
    /// 判定变化时通知桥（让界面刷新、日志里有真实记录）。
    var onDecision: ((DSHWebRouteDecision) -> Void)?

    func setTable(_ t: DSHWebRouteTable) {
        table = t
        lastDecision = nil
    }

    func handle(method rawMethod: String, path rawPath: String, body: Data?) async -> DSHWebRouteFetch {
        requestCount += 1
        let method = rawMethod.uppercased()
        var decision = DSHWebRouteGate.decide(method: method, path: rawPath, table: table, writeConfirmed: false)
        if !decision.allowed && decision.code == "WRITE_NEEDS_CONFIRMATION" {
            // 配置里明确声明了写路由：先问用户，这一次只对这一个 method + path 生效。
            let route = DSHWebRoute(method: method, path: decision.path, write: true, source: "本机配置")
            let allow = await confirmWrite?(route, table.pluginID) ?? false
            if allow {
                decision = DSHWebRouteGate.decide(method: method, path: rawPath, table: table, writeConfirmed: true)
            } else {
                decision = .deny(403, "WRITE_DENIED_BY_USER", "用户拒绝了这次 \(method) \(decision.path) 请求，没有转发。", method: method, path: decision.path)
            }
        }
        lastDecision = decision
        onDecision?(decision)
        guard decision.allowed else {
            return DSHWebRouteFetch(ok: false, status: decision.status, mime: "application/json; charset=utf-8",
                                    body: DSHWebRouteGate.jsonBody(decision), code: decision.code, message: decision.message)
        }
        return await DSHWebRouteProxy.shared.forward(method: method, url: decision.target, body: body)
    }
}

// MARK: - 运行时资源 scheme

/// 只服务 App 包里的 Resources/plugin-runtime 白名单文件（lumo-plugin-page://app/…）。
/// 插件代码不走这里：由 Swift 读完校验后经 callAsyncJavaScript 传进页面。
/// 插件想 fetch 自己的宿主 HTTP 路由（真实 DSH 的 webServer）时，这里会回一个说清原因的 501，
/// 让插件自己把失败显示出来，而不是假装有路由。
final class DSHWebRuntimeScheme: NSObject, WKURLSchemeHandler {
    static let scheme = "lumo-plugin-page"
    static let host = "app"
    private static let files: [String: String] = [
        "index.html": "text/html; charset=utf-8",
        "runtime.js": "application/javascript; charset=utf-8",
        "react.js": "application/javascript; charset=utf-8",
        "react-dom.js": "application/javascript; charset=utf-8",
        "primitives.js": "application/javascript; charset=utf-8"
    ]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else {
            task.didFailWithError(NSError(domain: "DSHWebRuntimeScheme", code: -1))
            return
        }
        var name = url.path
        while name.hasPrefix("/") { name.removeFirst() }
        if name.isEmpty { name = "index.html" }

        guard url.host == Self.host else {
            respond(task, url: url, status: 404, mime: "text/plain; charset=utf-8", body: Data("404".utf8))
            return
        }

        guard let mime = Self.files[name] else {
            // 插件（或依赖插件）请求自己的 /plugins/<id>/ 或 /api/<id>/ 路由：交给受限兼容层。
            // 只按「当前已载入插件自己的静态路由表」判定：未声明 → 真实 JSON 404，越权 → JSON 403，
            // 写方法 → 配置声明 + 用户确认后才转发到本机回环；绝不是任意代理。
            let rawPath = url.path.isEmpty ? "/" + name : url.path
            if DSHWebRouteGate.looksLikePluginRoute(rawPath) || DSHWebRouteGate.looksLikePluginRoute("/" + name) {
                let method = (task.request.httpMethod ?? "GET").uppercased()
                let body = task.request.httpBody
                Task { @MainActor in
                    let fetch = await DSHWebRouteCompat.shared.handle(method: method, path: rawPath.isEmpty ? "/" + name : rawPath, body: body)
                    self.respond(task, url: url, status: fetch.status, mime: fetch.mime, body: fetch.body)
                }
                return
            }
            // 其它未知路径：真实 404 + 说清原因的 JSON。
            let payload: [String: Any] = [
                "ok": false,
                "code": "NO_WEB_SERVER",
                "error": "Lumo 没有 DSH 的 webServer 服务，也没有这条资源：\(url.path)。插件自己的路由只有 /plugins/<id>/ 与 /api/<id>/ 会走受限兼容层，其它地址不代理。"
            ]
            let body = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
            respond(task, url: url, status: 404, mime: "application/json; charset=utf-8", body: body)
            return
        }

        guard let root = Bundle.main.url(forResource: "plugin-runtime", withExtension: nil),
              let data = try? Data(contentsOf: root.appendingPathComponent(name)) else {
            respond(task, url: url, status: 404, mime: "text/plain; charset=utf-8",
                    body: Data("404 plugin-runtime/\(name)".utf8))
            return
        }
        respond(task, url: url, status: 200, mime: mime, body: data)
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func respond(_ task: WKURLSchemeTask, url: URL, status: Int, mime: String, body: Data) {
        let headers = [
            "Content-Type": mime,
            "Content-Length": "\(body.count)",
            "Cache-Control": "no-store"
        ]
        guard let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            task.didFailWithError(NSError(domain: "DSHWebRuntimeScheme", code: 500))
            return
        }
        task.didReceive(resp)
        task.didReceive(body)
        task.didFinish()
    }
}

// MARK: - 错误

enum DSHWebBridgeError: Error, LocalizedError {
    case timeout

    var text: String {
        switch self {
        case .timeout: return "超时"
        }
    }

    var errorDescription: String? { text }
}

// MARK: - 消息代理（避免 WKUserContentController 强引用桥）

private final class DSHWebScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: DSHWebBridge?
    init(_ target: DSHWebBridge) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        Task { @MainActor in target?.onMessage(body) }
    }
}

// MARK: - 桥

/// DSH 网页端插件桥：在 WKWebView 里真实载入已安装且启用的插件的浏览器半侧，
/// 收集它注册的界面（页面 / 侧栏标签页 / 插槽），让 App 和 AI 能把页面调起、读到真实的状态与失败原因。
///
/// 边界（不伪造能力）：
///   - 只打开 Documents/dsh/plugins 里已安装、没被关闭、带 web 入口的插件（不依赖宿主是否启动）；
///   - 客户端服务提供 slots / sidebarRight / sidebarRightTabs / locale / layout 五个，别的按 Cordis 语义报错；
///   - 只提供浏览器半侧：没有 DSH 的 webServer；插件自己的 /plugins/<id>/ 与 /api/<id>/ 路由走受限兼容层
///     （只认静态清单里声明过的路由、只连本机回环、默认只读；没声明的路由回真实 JSON 404 ROUTE_NOT_DECLARED）；
///   - 模型只能传插件 ID / 视图 ID，永远不能传 JS 代码；也没有任何「执行脚本」的工具；
///   - 页面只加载本地 Resources/plugin-runtime，不拉任何远程脚本；
///   - 插件的 localStorage 走持久化 websiteDataStore：偏好、历史等在本机重启后仍在。
@MainActor
final class DSHWebBridge: NSObject, ObservableObject {
    static let shared = DSHWebBridge()

    // MARK: 工具清单（nonisolated：Tools.swift 在非隔离上下文读它）

    /// 工具名一律以 `dsh_web_` 开头。没有任何已安装启用的网页端插件时返回空数组（不占模型的工具位）。
    nonisolated static var specs: [ToolSpec] {
        guard !DSHWebRegistry.installed().isEmpty else { return [] }
        return [
            ToolSpec(name: "dsh_web_list",
                     description: "[DSH 网页端] 列出本机已安装且启用的 DSH 网页端插件（ID、版本、宿主半侧状态、网页入口、上次在本机网页端载入的结果）。要打开哪个插件前先用它确认 ID。",
                     parameters: [:],
                     required: []),
            ToolSpec(name: "dsh_web_open",
                     description: "[DSH 网页端] 在 App 的网页视图里真实载入并调起一个已安装且启用的 DSH 插件的网页界面（它自己的浏览器代码；页面组件、main 面板、侧栏标签页都算）。不需要先启动 Node 宿主。只接受 dsh_web_list 里的插件 ID 和它注册的视图 ID，不接受任何 JS 代码或脚本。",
                     parameters: [
                        "plugin": ["type": "string", "description": "插件 ID（dsh_web_list 里的 ID）"],
                        "view": ["type": "string", "description": "可选：视图 ID（如 tab:plan-note 或 page）。不填时：只有一个可打开视图会自动打开，否则列出可选视图"]
                     ],
                     required: ["plugin"]),
            ToolSpec(name: "dsh_web_status",
                     description: "[DSH 网页端] 读 DSH 网页端插件的真实状态和失败反馈：上次载入是否成功、模块形态、注册了哪些视图（可打开 / 不可独立渲染的原因）、缺哪些客户端服务、网页端报出的渲染错误。",
                     parameters: [
                        "plugin": ["type": "string", "description": "可选：插件 ID。不填则返回当前打开页面和全部插件的概览"]
                     ],
                     required: []),
            ToolSpec(name: "dsh_web_close",
                     description: "[DSH 网页端] 关闭当前打开的 DSH 网页端插件页面。",
                     parameters: [:],
                     required: [])
        ]
    }

    // MARK: 发布状态

    /// 是否正在展示网页端页面（由 DSHWebPresenter 绑定）
    @Published var isPresented = false
    /// 当前 / 待打开的请求
    @Published var request: DSHWebRequest?
    /// 正在载入插件
    @Published var loading = false
    /// 网页运行时（Resources/plugin-runtime）是否已就绪
    @Published var runtimeReady = false
    /// 运行时自身的错误（资源缺失等）
    @Published var pageError: String?
    /// 当前页面的载入结果
    @Published var current: DSHWebLoadOutcome?
    /// 每个插件上次的真实载入结果
    @Published var outcomes: [String: DSHWebLoadOutcome] = [:]
    /// 网页端最新一条反馈（渲染错误等）
    @Published var stageText = ""
    /// 桥日志
    @Published var logs: [String] = []

    // MARK: 私有

    private var webView: WKWebView?
    private var pageLoaded = false
    private var waiters: [UUID: [CheckedContinuation<DSHWebLoadOutcome?, Never>]] = [:]
    private var activeTicket: String?
    private var postedResult: String?
    private var buffered: [UUID: DSHWebLoadOutcome] = [:]

    override init() {
        super.init()
        // 写方法（POST / PUT）在真正转发前，由这里弹一次用户确认；没有确认就是拒绝。
        DSHWebRouteCompat.shared.confirmWrite = { [weak self] route, pluginID in
            guard let self else { return false }
            return await self.requestWriteConfirmation(route: route, pluginID: pluginID)
        }
        DSHWebRouteCompat.shared.onDecision = { [weak self] d in
            guard let self else { return }
            if d.allowed {
                self.append("[路由] \(d.method) \(d.path) → 已放行（只转发到本机回环）")
            } else {
                self.append("[路由] \(d.method) \(d.path) → 拒绝 \(d.status) \(d.code)：\(String(d.message.prefix(120)))")
            }
        }
    }

    // MARK: 写方法确认（每次调用一次，默认拒绝）

    @Published var writePrompt: DSHWebWritePrompt?
    private var writeContinuation: CheckedContinuation<Bool, Never>?

    func requestWriteConfirmation(route: DSHWebRoute, pluginID: String) async -> Bool {
        append("[\(pluginID)] 请求写方法 \(route.method) \(route.path)，等待用户确认")
        writePrompt = DSHWebWritePrompt(pluginID: pluginID, method: route.method, path: route.path, source: route.source)
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            self?.answerWrite(false)
        }
        let allowed = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            if writeContinuation != nil { answerWrite(false) }
            writeContinuation = c
        }
        timer.cancel()
        append("[\(pluginID)] \(route.method) \(route.path) 用户\(allowed ? "允许" : "拒绝")")
        return allowed
    }

    /// 用户点「允许 / 拒绝」。没有等待中的确认时忽略。
    func answerWrite(_ allow: Bool) {
        writePrompt = nil
        guard let c = writeContinuation else { return }
        writeContinuation = nil
        c.resume(returning: allow)
    }

    // MARK: WebView

    /// 只创建一次；`DSHWebContainerView` / `PluginPageView` 复用它。
    func attachWebView() -> WKWebView {
        if let webView { return webView }
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(DSHWebRuntimeScheme(), forURLScheme: DSHWebRuntimeScheme.scheme)
        // 持久化：插件的偏好、ledger、历史都写在 localStorage 里，用 nonPersistent 会每次启动都清空。
        cfg.websiteDataStore = .default()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.allowsInlineMediaPlayback = true
        let controller = WKUserContentController()
        controller.add(DSHWebScriptHandler(self), name: "dsh")
        cfg.userContentController = controller

        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = self
        w.uiDelegate = self
        w.isOpaque = false
        w.backgroundColor = .clear
        w.allowsBackForwardNavigationGestures = false
        webView = w
        runtimeReady = false
        pageLoaded = false
        pageError = nil
        return w
    }

    func detachWebView(_ w: WKWebView) {
        guard webView === w else { return }
        // 实例留着复用（重新上屏不用重载 React），但下次要重新确认运行时是否还活着
        runtimeReady = false
        pageLoaded = false
    }

    /// 确保 Resources/plugin-runtime 的页面已经跑起来。返回错误文本或 nil。
    private func ensureRuntime() async -> String? {
        // 全屏页刚出现时 makeUIView 可能还没跑：等它把 WKWebView 挂上来
        if webView == nil {
            for _ in 0..<30 {
                if webView != nil { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        guard let web = webView else { return "网页端还没挂载（界面没挂上 DSHWebPresenter？）" }
        if runtimeReady { return nil }
        if !pageLoaded {
            guard let url = URL(string: "\(DSHWebRuntimeScheme.scheme)://\(DSHWebRuntimeScheme.host)/index.html") else {
                return "网页运行时地址无效"
            }
            pageLoaded = true
            pageError = nil
            web.load(URLRequest(url: url))
        }
        for _ in 0..<120 {
            if runtimeReady { return nil }
            if let err = pageError {
                pageLoaded = false
                return "网页运行时载入失败：\(err)"
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        pageLoaded = false
        return "网页运行时 12 秒内没有就绪（Resources/plugin-runtime 里的文件是否打进 App？）"
    }

    // MARK: 消息

    /// 只认固定的几种消息类型；未知类型一律忽略，绝不把消息内容当代码求值。
    func onMessage(_ body: Any) {
        guard let d = body as? [String: Any], let type = d["type"] as? String else { return }
        let text = String(((d["text"] as? String) ?? "").prefix(2000))
        switch type {
        case "ready":
            runtimeReady = true
            pageError = nil
            append("网页运行时已就绪（v\(text)）")
        case "log":
            if !text.isEmpty { append("web: \(text)") }
        case "error":
            pageError = text.isEmpty ? "网页运行时报告了错误" : text
            runtimeReady = false
            stageText = pageError ?? ""
            append("网页运行时错误：\(text)")
        case "module_error":
            stageText = text
            append("插件错误：\(text)")
        case "view_error":
            stageText = text
            if text.isEmpty { stageText = "页面渲染出错" }
            if current != nil { current?.viewError = stageText }
            append("渲染错误：\(text)")
        case "view_opened":
            stageText = ""
            append("已调起视图 \(text)")
        case "outcome":
            if let id = d["token"] as? String, id == activeTicket, let json = d["json"] as? String { postedResult = json }
        case "view_closed":
            append("已关闭视图")
        case "open_tab":
            append("插件请求打开侧栏标签 \(text)")
        case "panel_select":
            // layout.selectPanel(null)：插件里的「返回对话」按钮。Lumo 里对话就在这个页面后面，
            // 所以真实动作就是关掉网页端页面，回到对话。
            append(text.isEmpty ? "插件请求返回对话" : "插件请求切换到面板 \(text)")
            if text.isEmpty {
                dismiss()
            } else if let cur = current, !cur.pluginID.isEmpty {
                stageText = ""
            }
        default:
            break
        }
    }

    // MARK: 打开 / 调起

    /// 用户侧发起的打开（不等待结果）。
    func requestOpen(pluginID: String, viewID: String?) {
        stageText = ""
        request = DSHWebRequest(pluginID: pluginID, viewID: viewID)
        isPresented = true
    }

    /// 供 AI 工具用的打开：会等到真实的载入结果（或超时返回 nil）。
    func begin(pluginID: String, viewID: String?) async -> DSHWebLoadOutcome? {
        let req = DSHWebRequest(pluginID: pluginID, viewID: viewID)
        stageText = ""
        request = req
        isPresented = true
        return await waitOutcome(id: req.id, timeout: 20)
    }

    private func waitOutcome(id: UUID, timeout: TimeInterval) async -> DSHWebLoadOutcome? {
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.resume(id, nil)
        }
        let outcome = await withCheckedContinuation { (c: CheckedContinuation<DSHWebLoadOutcome?, Never>) in
            if let ready = buffered.removeValue(forKey: id) {
                c.resume(returning: ready)
            } else {
                waiters[id, default: []].append(c)
            }
        }
        timer.cancel()
        return outcome
    }

    private func resume(_ id: UUID, _ outcome: DSHWebLoadOutcome?) {
        let list = waiters.removeValue(forKey: id) ?? []
        if list.isEmpty {
            if let outcome {
                buffered[id] = outcome
                if buffered.count > 8 { buffered.removeAll() }
            }
            return
        }
        for c in list { c.resume(returning: outcome) }
    }

    private func resumeAll(_ outcome: DSHWebLoadOutcome?) {
        let all = waiters
        waiters.removeAll()
        for (_, list) in all {
            for c in list { c.resume(returning: outcome) }
        }
        buffered.removeAll()
    }

    /// 关闭页面（用户点关闭或 dsh_web_close）。
    func dismiss() {
        isPresented = false
        request = nil
        resumeAll(nil)
    }

    /// 页面出现后载入 request 指定的插件。
    func loadCurrent() async {
        guard let req = request else { return }
        let key = req.pluginID.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else {
            finish(req, DSHWebLoadOutcome.failure("", "", "没有指定插件 ID"))
            return
        }
        guard let plugin = DSHWebRegistry.lookup(key) else {
            finish(req, DSHWebLoadOutcome.failure(key, key,
                "\(key) 不是已安装且启用的 DSH 网页端插件（只有 Documents/dsh/plugins 里已安装、未被关闭、带 web 入口的插件能打开；用 dsh_web_list 看清单）"))
            return
        }
        loading = true
        stageText = ""
        defer { loading = false }

        if let err = await ensureRuntime() {
            finish(req, DSHWebLoadOutcome.failure(plugin.id, plugin.displayName, err))
            return
        }
        guard plugin.entryExists else {
            finish(req, DSHWebLoadOutcome.failure(plugin.id, plugin.displayName,
                "网页入口文件不存在或不在插件目录里：\(plugin.clientEntry)"))
            return
        }
        let src = DSHWebRegistry.clientSource(plugin)
        if let err = src.error {
            finish(req, DSHWebLoadOutcome.failure(plugin.id, plugin.displayName, err))
            return
        }
        guard let web = webView else {
            finish(req, DSHWebLoadOutcome.failure(plugin.id, plugin.displayName, "网页端还没挂载"))
            return
        }

        // 结果回传：带 token，运行时会同时把结果记进邮箱；WebKit 的返回值不一定是字符串，
        // 所以这里先拆信封，再兜底读邮箱，最后才报带类型/原始内容的诊断。
        let token = UUID().uuidString
        activeTicket = token; postedResult = nil
        defer { if activeTicket == token { activeTicket = nil; postedResult = nil } }
        let body = """
        try {
          if (!window.DSHWeb || typeof window.DSHWeb.openPlugin !== 'function') {
            return JSON.stringify({ token: token, kind: 'missing', json: '', error: '网页运行时里没有 window.DSHWeb.openPlugin（plugin-runtime 的 runtime.js 没加载成功？）' });
          }
          var out = await window.DSHWeb.openPlugin({ id: id, title: title, entry: entry, source: source, view: view, token: token });
          if (typeof out !== 'string' || !out) {
            if (typeof window.DSHWeb.takeOutcome === 'function') {
              var remembered = window.DSHWeb.takeOutcome(token);
              if (typeof remembered === 'string' && remembered) out = remembered;
            }
          }
          if (typeof out !== 'string' && out && typeof out === 'object') {
            try { out = JSON.stringify(out); } catch (e2) { out = ''; }
          }
          return JSON.stringify({ token: token, kind: typeof out, json: typeof out === 'string' ? out : '' });
        } catch (e) {
          var msg = (e && e.message) ? String(e.message) : String(e);
          var stack = (e && e.stack) ? String(e.stack) : '';
          return JSON.stringify({ token: token, kind: 'throw', json: '', error: msg, stack: stack });
        }
        """
        // 受限路由兼容层：路由表只来自这个插件的静态清单 / 本机配置，每次载入都重设（绝不留上一个插件的路由）。
        let routeTable = DSHWebRouteScanner.table(for: plugin)
        DSHWebRouteCompat.shared.setTable(routeTable)
        if !routeTable.notes.isEmpty { routeTable.notes.forEach { append("[\(plugin.id)] 路由：\($0)") } }
        let args: [String: Any] = [
            "id": plugin.id,
            "title": plugin.displayName,
            "entry": plugin.clientEntry,
            "source": src.code,
            "view": req.viewID ?? "",
            "token": token,
            "routes": routeTable.routes.map { "\($0.method) \($0.path)" },
            // 写方法：JS 侧 confirmed 由宿主接管（Swift 代理在真正转发前逐次弹用户确认）
            "allowWrite": routeTable.allowWrite,
            "confirmed": routeTable.allowWrite,
            "base": routeTable.base
        ]
        let result = await callJS(web, body: body, args: args, timeout: 20)
        guard request?.id == req.id, activeTicket == token else { return }
        if let json = postedResult, Self.jsonObject(json)?["id"] as? String == plugin.id {
            finish(req, Self.parse(json, plugin: plugin)); return
        }
        switch result {
        case .failure(let error):
            if let e = error as? DSHWebBridgeError {
                finish(req, DSHWebLoadOutcome.failure(plugin.id, plugin.displayName,
                    "网页端执行插件代码超时：20 秒内没有返回结果（插件的 apply(ctx) 可能返回了永不完成的 Promise，或页面卡住了）。"))
                append("[\(plugin.id)] 网页端调用超时（\(e.text)）")
            } else {
                finish(req, DSHWebLoadOutcome.failure(plugin.id, plugin.displayName,
                    "网页端执行插件代码失败：\(error.localizedDescription)"))
            }
        case .success(let value):
            var outcome = Self.parse(value: value, plugin: plugin)
            if !outcome.ok, outcome.error.contains("没有返回可解析的结果") || outcome.error.contains("返回了空字符串") {
                // 兜底 1：读运行时邮箱
                let recalled = await takeOutcome(web, token: token)
                if !recalled.isEmpty {
                    let second = Self.parse(recalled, plugin: plugin)
                    if second.error.isEmpty || !second.error.contains("没有返回可解析的结果") {
                        append("[\(plugin.id)] 结果从运行时邮箱取回（WebKit 回传值类型 \(Self.typeName(value))）")
                        outcome = second
                        finish(req, outcome)
                        return
                    }
                }
                // 兜底 2：给出真实诊断（类型 + 最后一次反馈 + 原始片段），不再只说「空」
                let stage = stageText.trimmingCharacters(in: .whitespacesAndNewlines)
                let raw = Self.stringify(value) ?? ""
                let detail = [
                    "WebKit 回传类型：\(Self.typeName(value))",
                    raw.isEmpty ? "" : "原始值：\(String(raw.prefix(160)))",
                    stage.isEmpty ? "" : "页面反馈：\(stage)",
                    ""
                ].filter { !$0.isEmpty }.joined(separator: "；")
                outcome.error += "（\(detail)）"
            }
            finish(req, outcome)
        }
    }

    /// 重新载入当前插件（用户的刷新按钮）。
    func reload() async {
        guard request != nil else { return }
        await loadCurrent()
    }

    /// 调起插件已注册的一个视图（标签页正文 / 页面组件）。
    @discardableResult
    func openView(_ viewID: String) async -> String {
        guard runtimeReady, let web = webView else { return "error: 网页运行时没就绪" }
        let body = """
        try {
          if (!window.DSHWeb || typeof window.DSHWeb.openView !== 'function') {
            return JSON.stringify({ ok: false, view: id, error: '网页运行时里没有 openView' });
          }
          return await window.DSHWeb.openView(id);
        } catch (e) {
          return JSON.stringify({ ok: false, view: id, error: (e && e.message) ? String(e.message) : String(e) });
        }
        """
        let result = await callJS(web, body: body, args: ["id": viewID], timeout: 10)
        if case .failure(let error) = result {
            return "error: 视图调用失败：\(error.localizedDescription)"
        }
        guard case .success(let value) = result else { return "error: 视图调用没有返回结果" }
        let unwrapped = Self.unwrapResult(value)
        guard let d = unwrapped.dict else {
            return "error: 视图调用没有返回可解析的结果（\(unwrapped.problem ?? "未知原因")）"
        }
        let ok = (d["ok"] as? Bool) ?? false
        if ok {
            stageText = ""
            let id = (d["view"] as? String) ?? viewID
            if current != nil { current?.activeView = id }
            if let pid = current?.pluginID, current != nil { outcomes[pid] = current }
            append("已调起视图 \(id)")
            return "已调起视图 \(id)"
        }
        let err = (d["error"] as? String) ?? "调起视图失败"
        stageText = err
        append("调起视图失败：\(err)")
        return "error: \(err)"
    }

    /// 只关掉页面里的视图，不关闭整个页面。
    func closeView() async {
        guard runtimeReady, let web = webView else { return }
        _ = try? await web.callAsyncJavaScript("return window.DSHWeb.closeView();", arguments: [:], in: nil, in: .page)
        if current != nil { current?.activeView = "" }
    }

    private func finish(_ req: DSHWebRequest, _ outcome: DSHWebLoadOutcome) {
        current = outcome
        if !outcome.pluginID.isEmpty { outcomes[outcome.pluginID] = outcome }
        if !req.pluginID.isEmpty && outcome.pluginID != req.pluginID { outcomes[req.pluginID] = outcome }
        if !outcome.error.isEmpty {
            stageText = outcome.error
        } else if !outcome.viewError.isEmpty {
            stageText = outcome.viewError
        }
        append("[\(outcome.pluginID)] " + (outcome.ok ? "网页端载入成功：注册视图 \(outcome.views.count) 个" : "网页端载入失败：\(outcome.error)"))
        resume(req.id, outcome)
    }

    private func append(_ line: String) {
        logs.append(line)
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
    }

    // MARK: 解析网页端返回值

    nonisolated static func jsonObject(_ json: String) -> [String: Any]? {
        guard let d = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return obj
    }

    /// WebKit 的 callAsyncJavaScript 回传值不一定是 String（可能是 NSDictionary / NSData / NSNull / nil）。
    /// 这里统一成字符串；拿不到就返回 nil，由调用方给出真实诊断，绝不静默当成「空」。
    nonisolated static func stringify(_ value: Any?) -> String? {
        switch value {
        case nil:
            return nil
        case let s as String:
            return s
        case let d as Data:
            return String(data: d, encoding: .utf8)
        case let d as [String: Any]:
            guard JSONSerialization.isValidJSONObject(d),
                  let data = try? JSONSerialization.data(withJSONObject: d) else { return nil }
            return String(data: data, encoding: .utf8)
        case let a as [Any]:
            guard JSONSerialization.isValidJSONObject(a),
                  let data = try? JSONSerialization.data(withJSONObject: a) else { return nil }
            return String(data: data, encoding: .utf8)
        case let n as NSNumber:
            return n.stringValue
        default:
            return nil
        }
    }

    /// 回传值到底是什么类型：诊断信息里如实写出来（用户/模型能据此判断是桥的问题还是插件的问题）。
    nonisolated static func typeName(_ value: Any?) -> String {
        guard let value else { return "nil" }
        if value is NSNull { return "null" }
        if value is String { return "string" }
        if value is NSNumber { return "number" }
        if value is [String: Any] { return "object" }
        if value is [Any] { return "array" }
        if value is Data { return "data" }
        return String(describing: type(of: value))
    }

    /// 把「JS 返回了什么」规范化成结果字典：
    ///   - 直接是结果对象 → 用它；
    ///   - 是 { token, json } 信封 → 拆信封；
    ///   - 是 JSON 字符串 → 解析。
    /// 返回 (结果字典, 问题说明)。字典为 nil 时问题说明一定是能看懂的原因。
    nonisolated static func unwrapResult(_ value: Any?) -> (dict: [String: Any]?, problem: String?) {
        let raw = stringify(value)
        if let raw {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return (nil, "网页端返回了空字符串（类型 string）")
            }
            guard let obj = jsonObject(trimmed) else {
                return (nil, "网页端返回的不是 JSON 对象（前 120 字）：\(String(trimmed.prefix(120)))")
            }
            // 信封：{ token, kind, json, error, stack }
            if let inner = obj["json"] as? String, obj["token"] != nil {
                if inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let err = (obj["error"] as? String) ?? ""
                    let why = err.isEmpty ? "网页端调用抛错但没有给出原因" : "网页端调用抛错：\(err)"
                    return (nil, why)
                }
                guard let innerObj = jsonObject(inner) else {
                    return (nil, "网页端信封里的结果不是 JSON 对象（前 120 字）：\(String(inner.prefix(120)))")
                }
                return (innerObj, nil)
            }
            return (obj, nil)
        }
        if let d = value as? [String: Any] {
            if let inner = d["json"] as? String, d["token"] != nil {
                if let innerObj = jsonObject(inner) { return (innerObj, nil) }
                let err = (d["error"] as? String) ?? "网页端信封里没有可解析的结果"
                return (nil, err)
            }
            return (d, nil)
        }
        let t = typeName(value)
        if t == "null" { return (nil, "网页端返回了 null（插件可能没有返回结果）") }
        return (nil, "网页端返回了无法解析的类型 \(t)")
    }

    /// 规范化：去重视图、校验 activeView、把运行时给的注册细节收进 notes。
    nonisolated static func normalize(_ d: [String: Any], plugin: DSHWebPlugin) -> DSHWebLoadOutcome {
        let ok = (d["ok"] as? Bool) ?? (d["applied"] as? Bool) ?? false
        let rawViews = (d["views"] as? [[String: Any]]) ?? []
        var seen: Set<String> = []
        var views: [DSHWebViewInfo] = []
        for v in rawViews {
            guard let id = (v["id"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty else { continue }
            if seen.contains(id) { continue }
            seen.insert(id)
            let rawKind = (v["kind"] as? String) ?? ""
            let kind: String
            switch rawKind {
            case "page", "pane", "entry", "slot": kind = rawKind
            case "react-page", "main": kind = "page"
            default: kind = rawKind.isEmpty ? "page" : rawKind
            }
            let openable = (v["openable"] as? Bool) ?? (kind == "page" || kind == "pane")
            let title = ((v["title"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            var reason = (v["reason"] as? String) ?? ""
            if !openable && reason.isEmpty { reason = "运行时没有把它标记为可独立渲染" }
            views.append(DSHWebViewInfo(id: id, kind: kind, title: title.isEmpty ? id : title,
                                        openable: openable, reason: reason))
        }
        var activeView = (d["activeView"] as? String) ?? ""
        if !activeView.isEmpty, !views.contains(where: { $0.id == activeView }) { activeView = "" }
        var notes = (d["notes"] as? [String]) ?? []
        func addNote(_ s: String) { if !s.isEmpty && !notes.contains(s) { notes.append(s) } }
        let declared = (d["declaredInject"] as? [String]) ?? []
        if !declared.isEmpty { addNote("插件声明的客户端服务：" + declared.joined(separator: "、")) }
        let services = (d["services"] as? [String]) ?? []
        if !services.isEmpty { addNote("Lumo 网页端提供的客户端服务：" + services.joined(separator: "、")) }
        let skipped = (d["skippedInjects"] as? [String]) ?? []
        if !skipped.isEmpty { addNote("跳过的 inject 回调：" + skipped.joined(separator: "、")) }
        let openTabs = (d["openTabs"] as? [String]) ?? []
        if !openTabs.isEmpty { addNote("插件请求打开的侧栏标签：" + openTabs.joined(separator: "、")) }
        let namespaces = (d["localeNamespaces"] as? [String]) ?? []
        if !namespaces.isEmpty { addNote("注册的文案命名空间：" + namespaces.joined(separator: "、")) }
        if (d["applied"] as? Bool) == true, (d["module"] as? String) == "apply" {
            addNote("已调用插件的 apply(ctx)")
        }

        var out = DSHWebLoadOutcome(
            ok: ok,
            pluginID: plugin.id,
            title: plugin.displayName,
            module: (d["module"] as? String) ?? "",
            views: views,
            notes: notes,
            exports: (d["exports"] as? [String]) ?? [],
            needs: (d["needs"] as? [String]) ?? [],
            error: (d["error"] as? String) ?? "",
            viewError: (d["viewError"] as? String) ?? "",
            activeView: activeView,
            at: Date())
        if ok, let stack = d["stack"] as? String, !stack.isEmpty {
            out.notes.append("堆栈：" + String(stack.prefix(300)))
        }
        if !ok && out.error.isEmpty {
            if !out.needs.isEmpty {
                out.error = "插件需要 Lumo 网页端没有的客户端服务：" + out.needs.joined(separator: "、")
            } else if views.isEmpty {
                out.error = "插件网页端没有给出原因的失败（也没有注册任何视图）"
            } else {
                out.error = "插件网页端没有给出原因的失败"
            }
        }
        return out
    }

    nonisolated static func parse(_ json: String, plugin: DSHWebPlugin) -> DSHWebLoadOutcome {
        let unwrapped = unwrapResult(json)
        guard let d = unwrapped.dict else {
            return DSHWebLoadOutcome.failure(plugin.id, plugin.displayName,
                "网页运行时没有返回可解析的结果（\(unwrapped.problem ?? "未知原因")）")
        }
        return normalize(d, plugin: plugin)
    }

    /// 从 WebKit 回传的任意值出结果（含失败诊断）。
    nonisolated static func parse(value: Any?, plugin: DSHWebPlugin) -> DSHWebLoadOutcome {
        let unwrapped = unwrapResult(value)
        guard let d = unwrapped.dict else {
            return DSHWebLoadOutcome.failure(plugin.id, plugin.displayName,
                "网页运行时没有返回可解析的结果（\(unwrapped.problem ?? "未知原因")）")
        }
        return normalize(d, plugin: plugin)
    }

    /// 带超时的 JS 调用：插件的 apply(ctx) 返回一个永不 resolve 的 Promise 时，不能把整个界面卡死。
    private func callJS(_ web: WKWebView, body: String, args: [String: Any], timeout: TimeInterval) async -> Result<Any, Error> {
        // Explicit completionHandler: avoid accidentally selecting the Void overload inside a task group.
        await withCheckedContinuation { continuation in
            var completed = false
            let timer = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)) } catch { return }
                guard !completed else { return }
                completed = true
                continuation.resume(returning: .failure(DSHWebBridgeError.timeout))
            }
            web.callAsyncJavaScript(body, arguments: args, in: nil, in: .page, completionHandler: { result in
                guard !completed else { return }
                completed = true
                timer.cancel()
                switch result {
                case .success(let value): continuation.resume(returning: .success(value ?? NSNull()))
                case .failure(let error): continuation.resume(returning: .failure(error))
                }
            })
        }
    }

    /// 兜底取回结果：直接读运行时邮箱（tracked token）。
    private func takeOutcome(_ web: WKWebView, token: String) async -> String {
        let script = """
        (function () {
          try {
            if (!window.DSHWeb || typeof window.DSHWeb.takeOutcome !== 'function') return '';
            return String(window.DSHWeb.takeOutcome(token) || '');
          } catch (e) { return ''; }
        })()
        """
        let r = await callJS(web, body: "return \(script);", args: ["token": token], timeout: 5)
        if case .success(let v) = r, let s = Self.stringify(v), !s.isEmpty {
            return s
        }
        // 有些 WebKit 版本对同步 return 的 async 包装不友好：再试一次 evaluateJavaScript。
        if let v = try? await web.evaluateJavaScript("((token) => \(script))('\(token)')"),
           let s = Self.stringify(v), !s.isEmpty {
            return s
        }
        return ""
    }

    // MARK: 工具调用（AI 调用桥）

    /// 模型调用。只接受插件 ID / 视图 ID，不接受代码；未知工具名直接报错。
    func call(_ name: String, args: [String: Any]) async -> String {
        let bare = name.hasPrefix("dsh_web_") ? String(name.dropFirst(8)) : name
        switch bare {
        case "list":
            return listText()

        case "open":
            let pid = ((args["plugin"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            guard !pid.isEmpty else {
                return "error: 缺少 plugin 参数。先用 dsh_web_list 拿到插件 ID。"
            }
            guard let plugin = DSHWebRegistry.lookup(pid) else {
                return "error: \(pid) 不是已安装且启用的 DSH 网页端插件。用 dsh_web_list 看能打开哪些。"
            }
            guard plugin.entryExists else {
                return "error: 插件 \(plugin.id) 声明了网页入口 \(plugin.clientEntry)，但文件不存在或不在插件目录里，不能打开。"
            }
            let viewArg = ((args["view"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            guard let outcome = await begin(pluginID: plugin.id, viewID: viewArg.isEmpty ? nil : viewArg) else {
                return "error: 已请求打开 \(plugin.id)，但 20 秒内网页端没有给出结果（界面没挂上 DSHWebPresenter，或网页运行时没就绪）。当前反馈：\(stageText.isEmpty ? "无" : stageText)"
            }
            return openText(outcome)

        case "status":
            let pid = ((args["plugin"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            return statusText(pluginID: pid.isEmpty ? nil : pid)

        case "close":
            dismiss()
            return "已关闭 DSH 网页端插件页面。"

        default:
            return "error: 未知工具 \(name)。可用：dsh_web_list、dsh_web_open、dsh_web_status、dsh_web_close。"
        }
    }

    /// Lumo 网页端真实提供/不提供的客户端能力（给模型看的固定说明，不随插件变）。
    static let capabilityNote = "Lumo 的网页端提供客户端服务：slots / sidebarRight / sidebarRightTabs / locale / layout；没有 DSH 的 webServer（只有受限兼容层：每个已启用插件只能访问它自己在静态清单里声明的 /plugins/<id>/ 与 /api/<id>/ 路由，默认只读 GET/HEAD、只连本机回环、10 秒超时、响应 ≤2MB、并发 ≤2、不转发 Cookie/API key；POST/PUT 需配置明确声明且每次用户确认；没声明的路由回真实 JSON 404 ROUTE_NOT_DECLARED），也没有对话/会话宿主。"

    private func listText() -> String {
        let plugins = DSHWebRegistry.installed()
        guard !plugins.isEmpty else {
            return "本机 Documents/dsh/plugins 里没有已安装且启用的 DSH 网页端插件（带浏览器入口的包一个都没有）。去「DSH 插件市场」安装后再试。"
        }
        var lines: [String] = ["已安装且启用的 DSH 网页端插件 \(plugins.count) 个（直接扫描 Documents/dsh/plugins 里的 package.json，不依赖宿主有没有启动）："]
        for (i, p) in plugins.enumerated() {
            var line = "\(i + 1). \(p.id)"
            if !p.version.isEmpty { line += " v\(p.version)" }
            line += " — \(p.displayName)"
            line += " · 网页入口：\(p.clientEntry)" + (p.entryExists ? "" : "（文件缺失，打不开）")
            line += " · 宿主半侧：\(p.hostLabel)（只影响 dsh_ 工具，不影响网页能不能打开）"
            if let o = outcomes[p.id] { line += " · 上次网页端：\(o.shortState)" }
            lines.append(line)
            if let o = outcomes[p.id], !o.ok {
                lines.append("   原因：\(o.error)")
            }
            if let o = outcomes[p.id], o.ok, !o.views.isEmpty {
                let viewList = o.views.map { v in
                    v.id + (v.openable ? "（\(v.kindLabel)）" : "（不可打开）")
                }.joined(separator: "、")
                lines.append("   视图：\(viewList)")
            }
        }
        lines.append("调起：dsh_web_open {plugin: <上面的 ID>[, view: <视图 ID>]}。只接受这些已安装启用的插件和它们自己注册的视图，不能执行任意 JS。")
        lines.append(Self.capabilityNote)
        return lines.joined(separator: "\n")
    }

    private func openText(_ outcome: DSHWebLoadOutcome) -> String {
        if !outcome.ok {
            var s = "error: DSH 网页端插件 \(outcome.pluginID) 没能载入：\(outcome.error)"
            if !outcome.needs.isEmpty { s += "\n缺少的客户端服务：\(outcome.needs.joined(separator: "、"))" }
            if !outcome.notes.isEmpty { s += "\n备注：\n" + outcome.notes.map { "· " + $0 }.joined(separator: "\n") }
            return s
        }
        var lines: [String] = ["已在 App 里真实载入并打开 DSH 网页端插件 \(outcome.title)（\(outcome.pluginID)）。"]
        if !outcome.module.isEmpty {
            lines.append("模块形态：\(outcome.module)" + (outcome.exports.isEmpty ? "" : "，导出 \(outcome.exports.joined(separator: ", "))"))
        }
        if !outcome.activeView.isEmpty {
            lines.append("当前显示：\(outcome.activeView)")
        } else if outcome.views.isEmpty {
            lines.append("这个插件没有注册可显示的界面。")
        } else {
            lines.append("可调起的视图：")
            for v in outcome.views {
                if v.openable {
                    lines.append("  · \(v.id)（\(v.kindLabel)：\(v.title)）")
                } else {
                    lines.append("  · \(v.id)（\(v.kindLabel)：\(v.title)）不可独立渲染 — \(v.reason)")
                }
            }
            lines.append("用 dsh_web_open 传 view 参数可以调起其中一个。")
        }
        if !outcome.viewError.isEmpty { lines.append("视图错误：\(outcome.viewError)") }
        if !outcome.notes.isEmpty { lines.append("备注：" + outcome.notes.joined(separator: "；")) }
        lines.append("边界：" + Self.capabilityNote + "插件页面里要宿主 HTTP 路由的数据会读不到（页面自己会显示未安装/读不到）。")
        lines.append("用 dsh_web_status 可读网页端最新反馈（渲染错误等）。")
        return lines.joined(separator: "\n")
    }

    private func statusText(pluginID: String?) -> String {
        if let pid = pluginID {
            guard let p = DSHWebRegistry.lookup(pid) else {
                return "error: \(pid) 不是已安装且启用的 DSH 网页端插件。用 dsh_web_list 看清单。"
            }
            var lines = ["\(p.id)" + (p.version.isEmpty ? "" : " v\(p.version)") + " — \(p.displayName)",
                         "安装目录：\(p.dirPath)",
                         "网页入口：\(p.clientEntry)（\(p.entryExists ? "存在" : "文件缺失")），平台 \(p.clientPlatform)",
                         "网页端：独立于宿主半侧，可直接用 dsh_web_open 打开",
                         "宿主/工具半侧：\(p.hostLabel)" + (p.hostReason.isEmpty ? "" : " — \(p.hostReason)"),
                         "受限路由表：" + DSHWebRouteScanner.table(for: p).summary,
                         "边界：" + Self.capabilityNote]
            if DSHWebRouteCompat.shared.table.pluginID == p.id, let d = DSHWebRouteCompat.shared.lastDecision {
                lines.append("最近一次插件路由请求：\(d.method) \(d.path) → " + (d.allowed ? "已放行（转发到本机回环）" : "拒绝 \(d.status) \(d.code)"))
            }
            if let o = outcomes[p.id] {
                lines.append(contentsOf: o.detailLines)
            } else {
                lines.append("网页端状态：还没在本机网页端载入过（打开一次后这里会有真实结果）。")
            }
            return lines.joined(separator: "\n")
        }

        var lines: [String] = []
        if let cur = current {
            lines.append("当前页面：\(cur.pluginID)（\(cur.title)）" + (cur.activeView.isEmpty ? "" : "，显示 \(cur.activeView)"))
            lines.append(contentsOf: cur.detailLines)
        } else {
            lines.append("当前没有打开 DSH 网页端页面。")
        }
        lines.append("网页运行时：\(runtimeReady ? "就绪" : "未就绪")" + (pageError.map { "（\($0)）" } ?? ""))
        lines.append("最新反馈：\(stageText.isEmpty ? "无" : stageText)")
        if !outcomes.isEmpty {
            lines.append("各插件上次结果：")
            for (id, o) in outcomes.sorted(by: { $0.key < $1.key }) {
                lines.append("  · \(id)：\(o.shortState)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 导航 / UI 代理

extension DSHWebBridge: WKNavigationDelegate {
    func webView(_ webView: WKWebView,
                             decidePolicyFor navigationAction: WKNavigationAction,
                             decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        // 只允许本地运行时页面（lumo-plugin-page://app/…）；插件想跳转到网络地址一律拦住并记下来。
        if url.scheme == DSHWebRuntimeScheme.scheme, url.host == DSHWebRuntimeScheme.host {
            decisionHandler(.allow)
            return
        }
        let target = url.absoluteString
        decisionHandler(.cancel)
        Task { @MainActor [weak self] in
            self?.append("已阻止页面跳转：\(String(target.prefix(160)))")
            self?.stageText = "已阻止插件页面跳转到外部地址：\(String(target.prefix(120)))"
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.pageError == nil { self.pageError = message }
            self.pageLoaded = false
            self.runtimeReady = false
            self.append("运行时页面载入失败：\(message)")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            self?.append("运行时页面错误：\(message)")
        }
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.runtimeReady = false
            self.pageLoaded = false
            self.stageText = "网页内容进程被系统回收，点刷新重新载入"
            self.append("网页内容进程被回收")
        }
    }
}

extension DSHWebBridge: WKUIDelegate {
    /// 插件里 window.open / target=_blank 不开应用内新窗口。
    /// 只有用户点出来的 http(s) 外链（例如插件里的「官网 / 积分详情」按钮）交给系统浏览器打开，
    /// 其余（javascript:、file:、自定义 scheme）一律忽略并记下来。
    func webView(_ webView: WKWebView,
                             createWebViewWith configuration: WKWebViewConfiguration,
                             for navigationAction: WKNavigationAction,
                             windowFeatures: WKWindowFeatures) -> WKWebView? {
        let url = navigationAction.request.url
        let scheme = (url?.scheme ?? "").lowercased()
        let allowed = (scheme == "https" || scheme == "http") && navigationAction.navigationType == .linkActivated
        if allowed, let url {
            Task { @MainActor [weak self] in
                self?.append("在系统浏览器打开外部链接：\(String(url.absoluteString.prefix(120)))")
                UIApplication.shared.open(url)
            }
        } else {
            Task { @MainActor [weak self] in
                self?.append("已忽略插件的新窗口请求：\(String((url?.absoluteString ?? "").prefix(120)))")
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView,
                             runJavaScriptAlertPanelWithMessage message: String,
                             initiatedByFrame frame: WKFrameInfo,
                             completionHandler: @escaping () -> Void) {
        Task { @MainActor [weak self] in
            self?.append("插件 alert：\(String(message.prefix(200)))")
        }
        completionHandler()
    }

    func webView(_ webView: WKWebView,
                             runJavaScriptConfirmPanelWithMessage message: String,
                             initiatedByFrame frame: WKFrameInfo,
                             completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor [weak self] in
            self?.append("已拒绝插件的 confirm：\(String(message.prefix(120)))")
        }
        completionHandler(false)
    }
}

// MARK: - 容器视图

/// 把桥里那个唯一的 WKWebView 上屏。页面出现后由 DSHWebScreen 调 loadCurrent()。
struct DSHWebContainerView: UIViewRepresentable {
    @ObservedObject private var bridge = DSHWebBridge.shared

    func makeUIView(context: Context) -> WKWebView {
        DSHWebBridge.shared.attachWebView()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: ()) {
        DSHWebBridge.shared.detachWebView(uiView)
    }
}
