import Foundation

// 供 Lumo 对话里的 AI 直接调用的配对 / 调试权限工具。
// 所有数据来自 PairingStore 的真实状态与真实探测，不编造结果。

enum PairingTools {

    static let specs: [ToolSpec] = [
        ToolSpec(
            name: "pairing_debug",
            description: "配对文件与调试权限：查看配对状态、能力清单、本机设备信息、进程列表，真实探测本机 lockdownd(62078) 端口与 JIT 能力（mmap PROT_EXEC / entitlement / 调试器），或移除配对记录。受 iOS 沙盒限制的项会如实标注原因。",
            parameters: [
                "action": ["type": "string", "description": "status（配对状态+本机摘要）| capabilities（可用/受限能力清单）| device_info（型号/系统/内存/pid）| processes（枚举进程，沙盒下通常只有本 App）| probe（TCP 探测本机 62078）| jit（JIT 与增强权限实测 + 可用路线）| forget（移除配对记录）"],
                "host": ["type": "string", "description": "probe 时额外探测的主机，如 192.168.1.5；默认只测本机地址与 127.0.0.1"],
                "port": ["type": "integer", "description": "probe 端口，默认 62078"],
                "id": ["type": "string", "description": "forget 时指定 identifier；留空表示清空全部配对记录"]
            ],
            required: ["action"])
    ]

    static func run(_ name: String, _ args: [String: Any]) async -> String? {
        guard name == "pairing_debug" else { return nil }
        let action = ((args["action"] as? String) ?? "").lowercased()
        let store = await MainActor.run { PairingStore.shared }

        switch action {
        case "status":
            let report = await MainActor.run { store.statusReport() }
            return report

        case "capabilities":
            let report = await MainActor.run { store.capabilitiesReport() }
            return report

        case "device_info":
            let info = await MainActor.run { () -> LocalDeviceInfo in
                store.refreshDeviceInfo()
                return PairingRuntime.deviceInfo()
            }
            let lines = [
                "设备名称：\(info.deviceName)",
                "型号：\(info.model) · \(info.machine)",
                "系统：\(info.systemName) \(info.systemVersion)",
                "CPU：\(info.processorCount) 核（活跃 \(info.activeProcessorCount)）",
                "内存：\(info.physicalMemoryMB) MB",
                "屏幕：\(info.screen)",
                "Lumo 版本：\(info.bundleVersion) (\(info.bundleBuild))",
                "进程 PID：\(info.processIdentifier) · 已运行 \(info.uptimeHours) 小时"
            ]
            return lines.joined(separator: "\n")

        case "processes":
            await MainActor.run { store.refreshProcesses() }
            let report = await MainActor.run { store.processReport() }
            return report

        case "probe":
            var port = 62078
            if let p = args["port"] as? Int, (1...65535).contains(p) { port = p }
            let host = (args["host"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            await store.probe(extraHost: (host?.isEmpty == false) ? host : nil, port: UInt16(port))
            let report = await MainActor.run { store.probeReport() }
            return report

        case "jit":
            return JITLab.probe().report

        case "forget":
            let target = ((args["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return await MainActor.run { () -> String in
                if target.isEmpty {
                    store.removeAll()
                    return "已清空全部配对记录与文件。"
                }
                if let r = store.records.first(where: { $0.identifier == target || $0.id.uuidString == target }) {
                    store.remove(r)
                    return "已移除配对记录 \(r.identifier)。"
                }
                return "error: 没有找到 identifier 为 \(target) 的配对记录"
            }

        default:
            return "error: 未知 action「\(action)」，可用：status / capabilities / device_info / processes / probe / jit / forget"
        }
    }
}
