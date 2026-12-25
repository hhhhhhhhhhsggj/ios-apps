import Foundation
import Combine

/// Alpine 终端的内存/节流策略。低内存设备全部再收紧一档；数值都是硬上限。
enum AlpineLimits {
    static let lowMemory = GGUFBudget.isLowMemoryDevice
    /// 保留给我们自己解码的输出总字节（超出只保留末尾）。
    static let tailBytes = lowMemory ? 98_304 : 196_608
    /// 超过这个字节数就开始丢弃头部（保留 `tailBytes`）。
    static let hardBytes = lowMemory ? 131_072 : 262_144
    /// 尚未交付到主线程的待发缓冲上限；到顶立刻交付，不丢字。
    static let pendingBytes = lowMemory ? 16_384 : 32_768
    /// 界面转录的字符上限与裁剪后保留的末尾长度。
    static let transcriptChars = lowMemory ? 48_000 : 100_000
    static let transcriptTail = lowMemory ? 24_000 : 48_000
    /// 流式回显的节流间隔（50–100ms）。
    static let flushInterval: TimeInterval = 0.08
}

/// 收集一次 guest 运行的输出：总量有界、按 80ms 节流合并，并且只交付完整的 UTF-8 前缀。
/// 只在 worker 线程上被调用；唯一外发的动作是把解码好的文本投递到主线程。
private final class AlpineOutput: @unchecked Sendable {
    private var bytes = Data()
    private var pending = Data()
    private var last: TimeInterval = 0
    private(set) var clipped = false
    let ticket: UInt64
    let key: String?
    /// 自检输出只用来断言，不需要回显到转录里（省掉无用的主线程投递）。
    private let echo: Bool
    init(_ id: UInt64, _ key: String?, echo: Bool = true) { ticket = id; self.key = key; self.echo = echo }
    func receive(_ ptr: UnsafePointer<UInt8>, _ count: Int) {
        guard count > 0 else { return }
        bytes.append(ptr, count: count)
        if bytes.count > AlpineLimits.hardBytes {
            var tail = Data(bytes.suffix(AlpineLimits.tailBytes))
            // 切成末尾后开头可能落在多字节字符中间：丢掉无主的续字节，避免解码出替换字符。
            let skip = AlpineOutput.leadingContinuationCount(tail)
            if skip > 0 { tail = Data(tail.dropFirst(skip)) }
            bytes = tail
            clipped = true
        }
        guard echo else { return }
        pending.append(ptr, count: count)
        let now = ProcessInfo.processInfo.systemUptime
        // 两条触发条件：攒满待发上限（立刻交付，绝不静默丢字）或到节流间隔。
        if pending.count >= AlpineLimits.pendingBytes || now - last >= AlpineLimits.flushInterval {
            last = now
            flush()
        }
    }
    /// - Parameter final: 结束时把剩下的（可能不完整的）尾部也交付出去。
    func flush(final: Bool = false) {
        guard echo, !pending.isEmpty else { return }
        // 节流边界可能正好切在多字节字符中间：只交付完整的 UTF-8 前缀，余下的留到下一批。
        let usable = final ? pending.count : AlpineOutput.completePrefixLength(pending)
        guard usable > 0 else { return }
        let text = String(decoding: pending.prefix(usable), as: UTF8.self)
        pending = Data(pending.dropFirst(usable))
        let token = ticket, trace = key
        DispatchQueue.main.async {
            AlpineSession.shared.append(text, ticket: token, trace: trace)
        }
    }
    var text: String { (clipped ? "[仅保留末尾输出]\n" : "") + String(decoding: bytes, as: UTF8.self) }

    /// 开头连续多少个字节是「UTF-8 续字节」（0x80...0xBF，最多 3 个）。
    private static func leadingContinuationCount(_ data: Data) -> Int {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            var skip = 0
            while skip < raw.count, skip < 3, (raw[skip] & 0xC0) == 0x80 { skip += 1 }
            return skip
        }
    }

    /// 返回 `data` 中从开头起「完整 UTF-8 序列」的字节数；末尾被切断的多字节序列不计入。
    private static func completePrefixLength(_ data: Data) -> Int {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            let n = raw.count
            guard n > 0 else { return 0 }
            var i = n - 1
            var back = 0
            while i >= 0 && back < 4 {
                let b = raw[i]
                if b < 0x80 { return n }          // ASCII 结尾：整块都完整
                if b & 0xC0 == 0xC0 {             // 前导字节：看它要求的长度够不够
                    let need: Int
                    if b & 0xF8 == 0xF0 { need = 4 }
                    else if b & 0xF0 == 0xE0 { need = 3 }
                    else if b & 0xE0 == 0xC0 { need = 2 }
                    else { return n }
                    return (n - i) >= need ? n : i
                }
                i -= 1
                back += 1                          // 续字节：继续往回找前导字节
            }
            return n
        }
    }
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

    /// 内存警告 / 过热时调用：只裁掉可再生界面缓存（转录），不动正在跑的会话或工作区文件。
    func releaseMemory() {
        if transcript.count > AlpineLimits.transcriptTail {
            transcript = String(transcript.suffix(AlpineLimits.transcriptTail))
        }
    }

    fileprivate func append(_ text:String,ticket:UInt64,trace:String?) {
        guard next == ticket, busy, !text.isEmpty else { return }
        transcript += text
        if transcript.utf8.count > AlpineLimits.transcriptChars {
            transcript = String(transcript.suffix(AlpineLimits.transcriptTail))
        }
        if let key = trace { TerminalFeed.shared.receive(key,text) }
    }

    /// 写入交互会话的一行输入。校验在主线程，真正的写系统调用排到 worker 上，避免卡主线程。
    func send(_ line:String) async -> Bool {
        guard interactive && busy else { return false }
        let data = Array((line + "\n").utf8)
        guard data.count <= 4096 else { return false }
        let id = next
        let worker = self.worker
        let written: Bool = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            worker.async {
                let n = data.withUnsafeBufferPointer { buffer -> Int32 in
                    guard let base = buffer.baseAddress else { return -1 }
                    return lumo_linux_write(id, base, buffer.count)
                }
                continuation.resume(returning: n == Int32(data.count))
            }
        }
        if !written && busy && next == id { status = "写入未完成 · 会话可能已结束" }
        return written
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
                            let test = AlpineOutput(0,nil,echo:false)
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
                        capture.flush(final:true)
                        // 在 worker 上解码（最多 ~200 KB），主线程只拿到成品字符串。
                        let text = capture.text
                        DispatchQueue.main.async { continuation.resume(returning:(code,text,true)) }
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
        if transcript.utf8.count > AlpineLimits.transcriptChars {
            transcript = String(transcript.suffix(AlpineLimits.transcriptTail))
        }
        return code == 0 ? (output.isEmpty ? note : output) : "error: \(note)\n" + output
    }
}
