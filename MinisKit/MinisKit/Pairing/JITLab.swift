import Foundation
import Darwin

// JIT 与增强权限的真实探测。
// 这里不做任何绕过：只读取本进程真实拥有的 entitlement、可执行内存是否允许、
// 是否处于调试器下，然后按设备情况给出可用的开源路径（TrollStore / SideJITServer / StikDebug / Xcode）。

struct JITRoute {
    let name: String
    let available: Bool
    let detail: String
}

struct JITProbeResult {
    var execMemoryAllowed: Bool
    var execMmapErrno: Int32
    var isDebugged: Bool
    var entitlements: [(key: String, value: String)]
    var hasGetTaskAllow: Bool
    var hasDynamicCodesigning: Bool
    var hasPlatformApplication: Bool
    var hasNoSandbox: Bool
    var osVersion: String
    var bundlePath: String
    var detectedTrollStore: Bool
    var detectedJailbreak: Bool
    var routes: [JITRoute]

    var report: String {
        var lines: [String] = []
        lines.append("系统版本：iOS \(osVersion)")
        lines.append("可执行内存（JIT）：\(execMemoryAllowed ? "允许" : "被拒绝")" + (execMemoryAllowed ? "" : "（mmap PROT_EXEC errno \(execMmapErrno)）"))
        lines.append("处于调试器下：\(isDebugged ? "是（P_TRACED）" : "否")")
        lines.append("get-task-allow：\(hasGetTaskAllow ? "有" : "无") · dynamic-codesigning：\(hasDynamicCodesigning ? "有" : "无") · platform-application：\(hasPlatformApplication ? "有" : "无") · no-sandbox：\(hasNoSandbox ? "有" : "无")")
        if !entitlements.isEmpty {
            lines.append("描述文件 Entitlements：")
            for e in entitlements { lines.append("  - \(e.key) = \(e.value)") }
        }
        lines.append("TrollStore：\(detectedTrollStore ? "检测到" : "未检测到") · 越狱环境：\(detectedJailbreak ? "检测到" : "未检测到")")
        lines.append("App 路径：\(bundlePath)")
        lines.append("可走的 JIT 路线：")
        for r in routes { lines.append("  - [\(r.available ? "可尝试" : "不可用")] \(r.name)：\(r.detail)") }
        return lines.joined(separator: "\n")
    }
}

enum JITLab {

    /// 从 App 包内的 embedded.mobileprovision 读取描述文件里的 Entitlements（只读）。
    /// 沙盒 App 没有公开 API 直接读自身代码签名权限，描述文件里的授权是最可靠的本地来源。
    static func profileEntitlements() -> [(key: String, value: String)] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return [] }
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)),
              start.lowerBound < end.lowerBound else { return [] }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let obj = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let ents = obj["Entitlements"] as? [String: Any] else { return [] }
        return ents.keys.sorted().compactMap { key in
            guard let v = ents[key] else { return nil }
            return (key, describe(v))
        }
    }

    private static func describe(_ value: CFTypeRef) -> String {
        if let b = value as? Bool { return b ? "true" : "false" }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        if let arr = value as? [Any] { return arr.map { "\($0)" }.joined(separator: ", ") }
        return "\(value)"
    }

    /// 真实申请一小块 RWX 内存并立即释放，判断内核是否允许可执行内存
    static func probeExecMemory() -> (allowed: Bool, code: Int32) {
        let page = max(4096, Int(sysconf(Int32(_SC_PAGESIZE))))
        let p = mmap(nil, page, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0)
        if p == UnsafeMutableRawPointer(bitPattern: -1) { return (false, errno) }
        if let p { munmap(p, page) }
        return (true, 0)
    }

    /// 查看自身是否被调试器附加（KERN_PROC_PID 只查自己，沙盒允许）
    static func probeDebugger() -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let rc = mib.withUnsafeMutableBufferPointer { buf in
            sysctl(buf.baseAddress, UInt32(buf.count), &info, &size, nil, 0)
        }
        guard rc == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
    }

    private static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    static func probe() -> JITProbeResult {
        let ents = profileEntitlements()
        let getTaskAllow = ents.contains { $0.key == "get-task-allow" && $0.value == "true" }
        let dyn = ents.contains { $0.key == "dynamic-codesigning" && $0.value == "true" }
        let platform = ents.contains { $0.key == "platform-application" && $0.value == "true" }
        let noSandbox = ents.contains { $0.key == "com.apple.private.security.no-sandbox" && $0.value == "true" }
        let exec = probeExecMemory()
        let debugged = probeDebugger()

        let v = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"

        // 常见 TrollStore / 越狱痕迹（沙盒下可能被拒绝，结果仅作参考）
        let troll = exists("/Applications/TrollStore.app")
            || exists("/var/mobile/Library/Caches/TrollStore")
            || (dyn && platform)
        let jail = exists("/var/jb") || exists("/usr/sbin/sshd") || exists("/Applications/Dopamine.app")
            || exists("/usr/bin/frida-server")

        var routes: [JITRoute] = []
        routes.append(JITRoute(
            name: "当前进程直接 JIT",
            available: exec.allowed,
            detail: exec.allowed
                ? "已经可以申请可执行内存，JIT 直接可用。"
                : "内核拒绝 PROT_EXEC 内存（errno \(exec.code)）：需要 dynamic-codesigning 权限，或处在调试器下。"))
        routes.append(JITRoute(
            name: "TrollStore（dynamic-codesigning）",
            available: dyn,
            detail: dyn
                ? "本进程已有 dynamic-codesigning，JIT 可用。"
                : (version == "17.0"
                    ? "这台设备是 iOS 17.0，可用 TrollStore 重新安装 Lumo，并让签名带上 dynamic-codesigning。"
                    : "TrollStore 依赖的 CoreTrust 漏洞在 iOS 17.0 之后已修复，这条路线只适用于 iOS ≤17.0。")))
        routes.append(JITRoute(
            name: "SideJITServer（电脑端 HTTP 服务）",
            available: getTaskAllow || debugged,
            detail: getTaskAllow
                ? "Lumo 带 get-task-allow（开发证书签名），可在电脑运行 SideJITServer，用它的 /jit 接口让 debugserver 附加后开启 JIT。"
                : "需要 Lumo 用带 get-task-allow 的开发证书签名，并用 SideJITServer / Xcode / ios-deploy 调试启动。"))
        routes.append(JITRoute(
            name: "StikDebug / Jitterbug（配对文件）",
            available: getTaskAllow,
            detail: "StikDebug 用同一个 jitterbugpair 配对文件在设备上通过 RSD 启动 debugserver；Lumo 内没有 OpenSSL，TLS-PSK 握手留给 StikDebug，Lumo 负责准备配对文件与检测结果。"))
        routes.append(JITRoute(
            name: "Xcode / ios-deploy 附加",
            available: getTaskAllow,
            detail: getTaskAllow
                ? "在 Mac 上 `ios-deploy --debug --bundle Lumo.ipa` 或 Xcode 运行，进程处于调试器下即可 JIT。"
                : "需要重新用开发证书签名安装。"))

        return JITProbeResult(
            execMemoryAllowed: exec.allowed,
            execMmapErrno: exec.code,
            isDebugged: debugged,
            entitlements: ents,
            hasGetTaskAllow: getTaskAllow,
            hasDynamicCodesigning: dyn,
            hasPlatformApplication: platform,
            hasNoSandbox: noSandbox,
            osVersion: version,
            bundlePath: Bundle.main.bundlePath,
            detectedTrollStore: troll,
            detectedJailbreak: jail,
            routes: routes)
    }
}
