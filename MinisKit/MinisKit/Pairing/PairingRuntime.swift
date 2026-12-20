import Foundation
import Darwin
import Network
import UIKit

// 本机真实可得的调试相关信息：设备信息、进程列表（尽力而为）、本机 IP 与 lockdownd 端口探测。

struct LocalDeviceInfo: Codable, Equatable {
    var deviceName: String
    var model: String
    var machine: String
    var systemName: String
    var systemVersion: String
    var processorCount: Int
    var activeProcessorCount: Int
    var physicalMemoryMB: Int
    var processIdentifier: Int32
    var uptimeHours: Double
    var screen: String
    var bundleVersion: String
    var bundleBuild: String
}

struct ProcessEntry: Codable, Equatable, Identifiable {
    var id: Int32 { pid }
    let pid: Int32
    let ppid: Int32
    let name: String
    var uid: UInt32 = 0
}

enum PairingRuntime {

    // MARK: - 设备信息

    @MainActor
    static func deviceInfo() -> LocalDeviceInfo {
        let pi = ProcessInfo.processInfo
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        let bundle = Bundle.main
        let screen: String
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let b = scene.screen.bounds
            screen = "\(Int(b.width))×\(Int(b.height)) @\(Int(scene.screen.scale))x"
        } else {
            screen = "未获取"
        }
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return LocalDeviceInfo(
            deviceName: UIDevice.current.name,
            model: UIDevice.current.model,
            machine: machine,
            systemName: UIDevice.current.systemName,
            systemVersion: UIDevice.current.systemVersion,
            processorCount: pi.processorCount,
            activeProcessorCount: pi.activeProcessorCount,
            physicalMemoryMB: Int(ProcessInfo.processInfo.physicalMemory / 1_048_576),
            processIdentifier: pi.processIdentifier,
            uptimeHours: (pi.systemUptime / 3600 * 10).rounded() / 10,
            screen: screen,
            bundleVersion: version,
            bundleBuild: build)
    }

    // MARK: - 本机 IP

    /// 返回当前活动的 IPv4 地址（en0 等），不含回环
    static func localIPv4Addresses() -> [String] {
        var results: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return results }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            defer { ptr = cur.pointee.ifa_next }
            let flags = Int32(cur.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: cur.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let len = socklen_t(addr.pointee.sa_len)
            if getnameinfo(addr, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if !results.contains(ip) { results.append(ip) }
            }
        }
        return results
    }

    // MARK: - 进程列表

    /// 尽力而为地枚举进程。iOS 沙盒下通常只能拿到本 App 与极少数系统可见项。
    static func processList() -> (entries: [ProcessEntry], note: String) {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        let probe = mib.withUnsafeMutableBufferPointer { buf in
            sysctl(buf.baseAddress, UInt32(buf.count), nil, &size, nil, 0)
        }
        guard probe == 0, size > 0 else {
            return ([], "sysctl(KERN_PROC_ALL) 返回失败（errno \(errno)），iOS 沙盒阻止了进程枚举。")
        }
        let stride = MemoryLayout<kinfo_proc>.stride
        var count = size / stride
        guard count > 0 else { return ([], "sysctl 返回 0 个进程。") }
        if count > 2048 { count = 2048 }
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        var realSize = count * stride
        let rc = mib.withUnsafeMutableBufferPointer { buf in
            procs.withUnsafeMutableBytes { raw in
                sysctl(buf.baseAddress, UInt32(buf.count), raw.baseAddress, &realSize, nil, 0)
            }
        }
        guard rc == 0 else {
            return ([], "sysctl 第二次调用失败（errno \(errno)）。")
        }
        let got = min(count, realSize / stride)
        var entries: [ProcessEntry] = []
        for i in 0..<got {
            var p = procs[i]
            var comm = p.kp_proc.p_comm
            let name = withUnsafeBytes(of: &comm) { raw -> String in
                let bytes = raw.prefix { $0 != 0 }
                return String(decoding: bytes, as: UTF8.self)
            }
            let entry = ProcessEntry(pid: p.kp_proc.p_pid,
                                     ppid: p.kp_eproc.e_ppid,
                                     name: name.isEmpty ? "(pid \(p.kp_proc.p_pid))" : name,
                                     uid: p.kp_eproc.e_pcred.p_ruid)
            entries.append(entry)
        }
        entries.sort { $0.pid < $1.pid }
        let own = ProcessInfo.processInfo.processIdentifier
        let hasOwn = entries.contains { $0.pid == own }
        let note = "sysctl 返回 \(entries.count) 个进程" + (hasOwn ? "，含 Lumo 自身（pid \(own)）。" : "，但未包含 Lumo 自身，说明列表不完整。")
        return (entries, note)
    }

    // MARK: - TCP 探测

    enum ProbeResult: Equatable {
        case reachable
        case refused
        case timeout
        case invalid
    }

    /// 真实 TCP 连接探测（不发送应用层数据）
    static func tcpReachable(host: String, port: UInt16, timeout: TimeInterval = 3) async -> ProbeResult {
        guard let nwPort = NWEndpoint.Port(rawValue: port), !host.isEmpty else { return .invalid }
        return await withCheckedContinuation { (cont: CheckedContinuation<ProbeResult, Never>) in
            let queue = DispatchQueue(label: "lumo.pairing.tcp-probe")
            let once = OnceFlag()
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            let finish: (ProbeResult) -> Void = { result in
                once.run {
                    conn.cancel()
                    cont.resume(returning: result)
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.reachable)
                case .failed:
                    finish(.refused)
                case .waiting:
                    finish(.refused)
                case .cancelled:
                    finish(.timeout)
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                finish(.timeout)
            }
        }
    }

    /// 探测本机 lockdownd 的常见入口：Wi-Fi 62078 与回环 62078
    static func probeLockdown(extraHost: String? = nil, port: UInt16 = 62078,
                              timeout: TimeInterval = 2.5) async -> [(host: String, result: ProbeResult)] {
        var hosts = localIPv4Addresses()
        if let extraHost, !extraHost.isEmpty, !hosts.contains(extraHost) { hosts.append(extraHost) }
        if !hosts.contains("127.0.0.1") { hosts.append("127.0.0.1") }
        var out: [(String, ProbeResult)] = []
        for h in hosts {
            let r = await tcpReachable(host: h, port: port, timeout: timeout)
            out.append((h, r))
        }
        return out
    }

    static func describe(_ r: ProbeResult) -> String {
        switch r {
        case .reachable: return "端口开放"
        case .refused:   return "连接被拒绝"
        case .timeout:   return "超时"
        case .invalid:   return "地址无效"
        }
    }
}

/// 保护一次性的 continuation 恢复，防止 NWConnection 多次回调造成崩溃
final class OnceFlag {
    private var done = false
    private let lock = NSLock()

    func run(_ body: () -> Void) {
        lock.lock()
        if done {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        body()
    }
}
