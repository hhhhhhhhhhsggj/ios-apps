import Foundation
import NodeMobile
import Combine

/// DSH 插件桥：在 NodeMobile 里跑 dsh-host.mjs，把插件注册的工具桥进 Lumo
@MainActor
final class DSHBridge: ObservableObject {
    static let shared = DSHBridge()

    @Published var toolNames: [String] = []
    @Published var running = false
    @Published var log: [String] = []

    var root: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dsh", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    var pluginsDir: URL { root.appendingPathComponent("plugins") }
    var hostScript: URL { root.appendingPathComponent("dsh-host.mjs") }
    var toolsFile: URL { root.appendingPathComponent("tools.json") }

    private var seq = 0
    private var started = false

    func prepare() {
        try? FileManager.default.createDirectory(at: pluginsDir,
                                                 withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: hostScript.path),
           let src = Bundle.main.url(forResource: "node", withExtension: nil)?
            .appendingPathComponent("dsh-host.mjs") {
            try? FileManager.default.copyItem(at: src, to: hostScript)
        }
    }

    func start() {
        guard !started else { return }
        started = true
        prepare()
        running = true

        let host = hostScript.path
        let rootPath = root.path
        let args = ["node", host, rootPath]

        var total = 0
        for a in args { total += a.utf8.count + 1 }

        let buf = UnsafeMutablePointer<CChar>.allocate(capacity: total)
        var ptrs = [UnsafeMutablePointer<CChar>?]()
        var offset = 0
        for a in args {
            let bytes = Array(a.utf8)
            for (i, b) in bytes.enumerated() { buf[offset + i] = CChar(bitPattern: b) }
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
                self?.log.append("node 退出码 \(rc)")
            }
        }
        t.stackSize = 2 * 1024 * 1024
        t.name = "lumo-dsh-node"
        t.start()

        Task {
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if refreshTools() { break }
            }
        }
    }

    @discardableResult
    func refreshTools() -> Bool {
        guard let d = try? Data(contentsOf: toolsFile),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]
        else { return false }
        let names = arr.compactMap { $0["name"] as? String }
        if !names.isEmpty { toolNames = names }
        return !names.isEmpty
    }

    func specs() -> [ToolSpec] {
        guard let d = try? Data(contentsOf: toolsFile),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]
        else { return [] }

        return arr.compactMap { obj -> ToolSpec? in
            guard let name = obj["name"] as? String else { return nil }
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

    func call(_ rawName: String, args: [String: Any]) async -> String {
        let name = rawName.hasPrefix("dsh_") ? String(rawName.dropFirst(4)) : rawName
        seq += 1
        let id = "\(Int(Date().timeIntervalSince1970))-\(seq)"

        let reqFile = root.appendingPathComponent("req-\(id).json")
        let resFile = root.appendingPathComponent("res-\(id).json")

        guard let d = try? JSONSerialization.data(withJSONObject: [
            "id": id, "name": name, "args": args
        ]) else { return "error: 参数序列化失败" }
        try? d.write(to: reqFile, options: .atomic)

        for _ in 0..<120 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if let rd = try? Data(contentsOf: resFile),
               let obj = try? JSONSerialization.jsonObject(with: rd) as? [String: Any],
               let out = obj["out"] as? String {
                try? FileManager.default.removeItem(at: resFile)
                return out
            }
        }
        return "error: DSH 插件工具超时（Node 没响应）"
    }
}
