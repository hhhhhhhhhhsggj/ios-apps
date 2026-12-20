import Foundation
import Combine

/// Keep guest stdout bounded; don't enqueue one update per byte on the main thread.
private final class AlpineOutput: @unchecked Sendable {
    private var bytes = Data()
    private var pending = Data()
    private var last: TimeInterval = 0
    private(set) var clipped = false
    let ticket: UInt64
    let key: String?
    init(_ id: UInt64, _ key: String?) { ticket=id; self.key=key }
    func receive(_ ptr: UnsafePointer<UInt8>, _ count: Int) {
        bytes.append(ptr,count:count); pending.append(ptr,count:count)
        if bytes.count > 262144 { bytes = Data(bytes.suffix(196608)); clipped = true }
        if pending.count > 32768 { pending = Data(pending.suffix(24000)) }
        let now = ProcessInfo.processInfo.systemUptime
        if now - last >= 0.09 { last = now; flush() }
    }
    func flush() {
        if pending.isEmpty { return }
        let text = String(decoding:pending,as:UTF8.self)
        pending.removeAll(keepingCapacity:true)
        let token = ticket, trace = key
        DispatchQueue.main.async {
            AlpineSession.shared.append(text, ticket:token, trace:trace)
        }
    }
    var text: String { (clipped ? "[仅保留末尾输出]\n" : "") + String(decoding:bytes,as:UTF8.self) }
}

@MainActor final class AlpineSession: ObservableObject {
    static let shared = AlpineSession()
    @Published private(set) var busy = false
    @Published private(set) var verified = false
    @Published private(set) var interactive = false
    @Published private(set) var status = "尚未启动"
    @Published private(set) var transcript = ""
    private var next: UInt64 = 0
    private let worker = DispatchQueue(label:"lumo.ish.worker",qos:.userInitiated)
    private init() {}
    nonisolated static var exchange: URL { ToolRunnerWorkRoot.url.appendingPathComponent("Alpine",isDirectory:true) }

    func clear() { transcript = "" }
    fileprivate func append(_ text:String,ticket:UInt64,trace:String?) {
        guard next == ticket, busy else { return }
        transcript += text
        if transcript.utf8.count > 100000 { transcript = String(transcript.suffix(48000)) }
        if let key = trace { TerminalFeed.shared.receive(key,text) }
    }
    func send(_ line:String) -> Bool {
        guard interactive && busy else { return false }
        let data = Array((line + "\n").utf8)
        guard data.count <= 4096 else { return false }
        return data.withUnsafeBufferPointer { b in Int(lumo_linux_write(next,b.baseAddress!,b.count)) == b.count }
    }
    func stop() {
        guard busy else { return }
        status = "正在停止…"; lumo_linux_cancel(next)
    }
    func run(_ command: String, interactive wantsInput:Bool = false, timeout:Int = 60) async -> String {
        guard !busy else { return "error: 实验终端已有前台会话，请先结束它" }
        guard !command.isEmpty, command.utf8.count <= 32000, !command.utf8.contains(0) else { return "error: 命令为空、过长或含无效字符" }
        guard !Task.isCancelled else { return "error: 已取消" }
        next &+= 1
        let id = next, trace = LiveTraceScope.key, needsTest = !verified
        busy = true; interactive = false; status = verified ? "执行中" : "正在校验 Alpine…"
        let result: (Int32,String,Bool) = await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                worker.async {
                    do {
                        let dir = try AlpineRoot.prepare()
                        guard let exchange = ToolPath("work/Alpine").url else { throw CocoaError(.fileWriteInvalidFileName) }
                        try FileManager.default.createDirectory(at:exchange,withIntermediateDirectories:true)
                        let boot = lumo_linux_boot(dir.path,exchange.path)
                        guard boot == 0 else { continuation.resume(returning:(boot,"挂载或初始化失败：\(boot)",false)); return }
                        if needsTest {
                            let test = AlpineOutput(0,nil)
                            let check = "set -e; test -x /bin/busybox; test -x /sbin/apk; test -d /work; uname -m; cat /etc/alpine-release; printf 'LUMO_PIPE' | tr A-Z a-z"
                            let code = lumo_linux_run(id,check,0,30) { ptr,n in test.receive(ptr,n) }
                            guard code == 0, test.text.contains("aarch64"), test.text.contains("3.21."), test.text.contains("lumo_pipe") else {
                                continuation.resume(returning:(-1,"启动自检未通过（\(code)）\n"+test.text,false)); return
                            }
                        }
                        DispatchQueue.main.async {
                            let s = AlpineSession.shared
                            guard s.next == id, s.busy else { return }
                            s.verified = true; s.interactive = wantsInput
                            s.status = wantsInput ? "交互会话" : "执行中"
                            s.transcript += wantsInput ? "\n[Alpine · ash]\n" : "\n$ " + command + "\n"
                        }
                        let capture = AlpineOutput(id,trace)
                        let code = lumo_linux_run(id,"cd /work || exit 125\n" + command,wantsInput ? 1 : 0,UInt32(max(1,min(timeout,3600)))) { ptr,n in capture.receive(ptr,n) }
                        capture.flush()
                        DispatchQueue.main.async { continuation.resume(returning:(code,capture.text,true)) }
                    } catch { continuation.resume(returning:(-1,error.localizedDescription,false)) }
                }
            }
        },onCancel:{ lumo_linux_cancel(id) })
        busy = false; interactive = false
        if let key = trace { TerminalFeed.shared.finish(key) }
        let (code,output,ok) = result
        if !ok || code == -EIO { verified = false }
        if !ok { transcript += "\n" + output }
        let note: String
        switch code {
        case 0: note = "已完成 · 退出码 0"
        case -ECANCELED: note = "已中断"
        case -ETIMEDOUT: note = "运行超时"
        default: note = ok ? "退出码 \(code)" : "初始化失败"
        }
        status = note; transcript += "\n[\(note)]\n"
        return code == 0 ? (output.isEmpty ? note : output) : "error: \(note)\n" + output
    }
}
