import Foundation

/// Reads existing engine snapshots only: no login, shell, preparation, or JIT grant.
enum LinuxToolInfo {
    static func validDirectory(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count <= 1024 && path.rangeOfCharacter(from: .controlCharacters) == nil && !path.split(separator:"/").contains("..")
    }

    @MainActor static func report() -> String {
        let ish = AlpineSession.shared
        let vm = GuestKitSession.shared
        let linked = GuestKitEngineInfo.availability == .engineLinked
        let guestState = !linked ? "not_linked" : vm.isSuspendedInBackground ? "suspended" : vm.preparingJIT ? "preparing_jit" : vm.commandRunning ? "busy" : vm.phase.isReady ? "ready" : vm.phase.isTransitioning ? "transition" : "not_ready"
        let info: [String:Any] = [
            "linux_exec": ["state":ish.busy ? "busy" : ish.verified ? "ready" : "cold", "cwd":"/work", "shared":"work/Alpine"],
            "guestkit_exec": ["state":guestState, "cwd":"/root", "shared":"none", "execution":linked ? vm.jitStatus : "unavailable"],
            "policy":"Only invoke tools present in tools/list. Separate shells; files persist per engine. Do not replay after timeout."
        ]
        guard let data = try? JSONSerialization.data(withJSONObject:info,options:[.sortedKeys,.withoutEscapingSlashes]) else { return "error: 状态不可用" }
        return String(decoding:data,as:UTF8.self)
    }

    static var guidance: String {
        var text = "\n只在任务需要并获准时调用 Linux。linux_exec 是 iSH，起始 /work 对应原生 work/Alpine；console_exec 不是 Linux。"
        if GuestKitEngineInfo.availability == .engineLinked && ToolAccess.level == 2 {
            text += "虚拟机任务用 guestkit_exec，复用热机和当前 JIT，cwd 指定绝对目录（默认 /root）；文件不与 iSH 共享。"
        }
        return text + "不清楚忙闲或引擎时读 linux_status，勿反复探测。每次是新 shell；同目录相关操作用 && 合并，限制大输出，检查退出码。不要自动安装软件；超时、失败或缺回执先查状态，不得跨引擎重放写操作。"
    }
}
