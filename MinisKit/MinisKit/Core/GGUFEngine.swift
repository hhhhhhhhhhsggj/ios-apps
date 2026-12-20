import Combine
import Foundation

// MARK: - 错误

/// 本地 GGUF 推理的错误。都是“说人话”的可展示文案，不含路径以外的任何隐私内容。
public enum GGUFError: Error, LocalizedError, Sendable {
    /// 已有一次生成在进行（单会话串行，不排队）。
    case busy
    /// 纯文本提示为空。
    case emptyPrompt
    /// 模型文件不存在/不可读。
    case modelMissing(String)
    /// 模型打开失败（不是 GGUF、量化不支持、内存不足……）。
    case loadFailed(String)
    /// 上下文创建失败（n_ctx 过大或内存不足）。
    case contextFailed(String)
    /// 提示词本身超出上下文窗口（明确报错，不悄悄截断）。
    case promptTooLong(String)
    /// 解码/采样阶段失败。
    case generationFailed(String)
    /// 生成前就被取消/停止。
    case cancelled
    /// 桥接层没有可用的实现（构建未接入 llama.xcframework 等）。
    case bridgeUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .busy:
            return "正在生成回答，请先停止或等当前回答结束"
        case .emptyPrompt:
            return "请输入内容"
        case .modelMissing(let detail):
            return "模型文件不可用：\(detail)"
        case .loadFailed(let detail):
            return "模型加载失败：\(detail)"
        case .contextFailed(let detail):
            return "推理上下文创建失败：\(detail)"
        case .promptTooLong(let detail):
            return detail
        case .generationFailed(let detail):
            return "本地推理失败：\(detail)"
        case .cancelled:
            return "已取消"
        case .bridgeUnavailable(let detail):
            return "本地 GGUF 推理不可用：\(detail)"
        }
    }
}

// MARK: - 预算（低内存运行策略）

/// 一次本地推理的资源与采样预算。默认值按设备内存自动收敛，也可以调用方显式覆盖。
public struct GGUFBudget: Sendable, Equatable {
    /// 上下文窗口（prompt + 新生成的总 token 上限）。实际值由桥再夹到 [256, 32768]。
    public var maxContextTokens: Int = 2048
    /// 单次最多生成的新 token 数。
    public var maxNewTokens: Int = 256
    /// 单次生成的墙钟上限（秒），0 = 不限；到点正常收尾并返回已生成内容。
    public var maxSeconds: Int = 180
    /// 计算线程数；0 = 自动（硬件并发度的一半，夹到 1…4，给前台留余量）。
    public var threads: Int = 0
    /// 采样温度；<= 0 为贪心解码（确定性）。
    public var temperature: Float = 0.7
    public var topP: Float = 0.9
    public var topK: Int = 40
    /// 重复惩罚；1.0 = 关闭。
    public var repeatPenalty: Float = 1.1
    /// 重复惩罚回看窗口，0 = 关闭。
    public var repeatLastN: Int = 64
    /// 随机种子；默认随机。
    public var seed: UInt32 = 0xFFFF_FFFF
    /// 权重用 mmap（文件页可回收，降低常驻内存与 jetsam 风险）。
    public var useMmap: Bool = true
    /// 检测到 Metal GPU 时把层放到 GPU（不可用时桥自动退回 CPU，不会失败）。
    public var useMetal: Bool = true
    /// 显式打开 flash attention（默认 AUTO，由 llama.cpp 决定）。
    public var flashAttention: Bool = false
    /// KV 缓存用 Q8_0 代替 F16（约省一半 KV 内存；会强制打开 flash attention）。
    /// 默认关闭：老设备/个别架构上量化 KV 兼容性不如 F16，需要极致省内存时再打开。
    public var quantizedKVCache: Bool = false

    public init() {}

    /// 按设备内存/核心数生成保守的默认预算。
    /// ≤ 3.5 GB：1024 上下文 / 192 新 token；≤ 5.5 GB：1536 / 256；更大：2048 / 384。
    public static func adaptive() -> GGUFBudget {
        var budget = GGUFBudget()
        let gib = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        if gib < 3.5 {
            budget.maxContextTokens = 1024
            budget.maxNewTokens = 192
        } else if gib < 5.5 {
            budget.maxContextTokens = 1536
            budget.maxNewTokens = 256
        } else {
            budget.maxContextTokens = 2048
            budget.maxNewTokens = 384
        }
        let cores = ProcessInfo.processInfo.activeProcessorCount
        budget.threads = max(1, min(4, cores / 2))
        return budget
    }

    /// 转成桥接层配置。
    func makeConfig() -> lumo_gguf_config {
        var config = lumo_gguf_default_config()
        config.n_ctx = UInt32(max(256, min(maxContextTokens, 32768)))
        config.n_batch = UInt32(max(16, min(128, max(256, maxContextTokens))))
        config.n_threads = Int32(max(0, min(threads, 8)))
        config.n_gpu_layers = -1 // 自动：有 Metal 才用 GPU
        config.max_tokens = UInt32(max(1, maxNewTokens))
        config.max_seconds = UInt32(max(0, maxSeconds))
        config.temperature = temperature
        config.top_p = topP
        config.top_k = UInt32(max(0, topK))
        config.repeat_penalty = repeatPenalty
        config.repeat_last_n = Int32(max(0, repeatLastN))
        config.seed = seed

        var flags: Int32 = Int32(LUMO_GGUF_FLAG_SILENT) // 不往控制台刷 llama.cpp 日志
        if useMmap { flags |= Int32(LUMO_GGUF_FLAG_MMAP) }
        if useMetal { flags |= Int32(LUMO_GGUF_FLAG_METAL) }
        if flashAttention { flags |= Int32(LUMO_GGUF_FLAG_FLASH_ATTN) }
        if quantizedKVCache { flags |= Int32(LUMO_GGUF_FLAG_KV_Q8) }
        config.flags = UInt32(bitPattern: flags)
        return config
    }
}

// MARK: - 内部线程安全小件

/// 会话槽：持有 C 会话指针与它对应的模型路径。
/// 约定：`openIfNeeded`/`close` 只在 worker 串行队列调用；`requestStop` 可从任意线程调用。
/// 锁内只做指针读写和原子停止位，绝不跨 llama 调用（加载/释放/推理都在锁外），避免卡主线程。
private final class GGUFSessionSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var pointer: OpaquePointer?
    private var loadedPath: String?

    func openIfNeeded(path newPath: String,
                      config: UnsafePointer<lumo_gguf_config>,
                      error: UnsafeMutablePointer<CChar>,
                      errorSize: Int) -> OpaquePointer? {
        lock.lock()
        let current = pointer
        let currentPath = loadedPath
        lock.unlock()

        if let current, currentPath == newPath {
            return current
        }
        if let current {
            // 换模型：先摘掉指针（停止请求从此无副作用），再慢慢释放。
            lock.lock()
            pointer = nil
            loadedPath = nil
            lock.unlock()
            lumo_gguf_close(current)
        }
        let opened = lumo_gguf_open(newPath, config, error, errorSize)
        lock.lock()
        pointer = opened
        loadedPath = opened != nil ? newPath : nil
        lock.unlock()
        return opened
    }

    /// 开跑前在锁内清停止位：与 `requestStop` 互斥，保证“先清后停”的停止请求不会丢。
    func clearStop(_ session: OpaquePointer) {
        lock.lock()
        if pointer == session {
            lumo_gguf_clear_stop(session)
        }
        lock.unlock()
    }

    /// 任意线程可调用：只翻 C 侧的原子停止位。
    func requestStop() {
        lock.lock()
        if let current = pointer {
            lumo_gguf_request_stop(current)
        }
        lock.unlock()
    }

    /// 释放会话（阻塞到 llama 释放完）。摘指针在锁内，真正释放在锁外。
    func close() {
        lock.lock()
        let current = pointer
        pointer = nil
        loadedPath = nil
        lock.unlock()
        if let current {
            lumo_gguf_close(current)
        }
    }
}

/// 跨线程的“是否按下停止”标志（与槽的 C 停止位配合，覆盖加载/开跑之间的窗口）。
private final class GGUFStopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// 把 worker 线程产出的增量安全、有序地交给 MainActor 的 AsyncStream。
private final class GGUFStreamBox: @unchecked Sendable {
    let continuation: AsyncStream<String>.Continuation

    init(_ continuation: AsyncStream<String>.Continuation) {
        self.continuation = continuation
    }

    /// 桥只交出完整 UTF-8 片段，这里直接解码。
    func yield(bytes: UnsafePointer<CChar>, length: Int) {
        let raw = UnsafeRawBufferPointer(start: UnsafeRawPointer(bytes), count: length)
        continuation.yield(String(decoding: raw, as: UTF8.self))
    }

    func finish() {
        continuation.finish()
    }
}

/// worker 的最终成败（文本本身由流累积，这里只传状态/错误）。
private final class GGUFResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: Result<String, Error>?

    func set(_ value: Result<String, Error>) {
        lock.lock()
        outcome = value
        lock.unlock()
    }

    func take() -> Result<String, Error> {
        lock.lock()
        defer { lock.unlock() }
        return outcome ?? .failure(GGUFError.generationFailed("推理线程未返回结果"))
    }
}

// MARK: - 引擎

/// 本地 GGUF 推理引擎（llama.cpp b13544，真实推理，无模拟）。
///
/// 线程模型：
/// • 所有 llama.cpp 调用都在一个专属后台串行队列（`.userInitiated`）上执行，主线程只负责状态与回调；
/// • 单会话串行：`busy == true` 时再次 `generate` 直接抛 `.busy`，不排队；
/// • 增量文本通过 `AsyncStream` 从 worker 有序送到 MainActor，再回调 `onToken`（保证顺序）；
/// • `stop()` 只翻原子标志 + 唤醒 abort_callback，可在任意时刻调用；
/// • `unload()` 把释放排进同一条串行队列，永远不会和正在跑的推理并发释放内存。
///
/// 使用示例：
/// ```swift
/// let reply = try await GGUFEngine.shared.generate(model: url, prompt: "你好") { delta in
///     self.text += delta
/// }
/// ```
@MainActor
public final class GGUFEngine: ObservableObject {
    public static let shared = GGUFEngine()

    /// 是否正在加载/生成。只由主线程写。
    @Published public private(set) var busy: Bool = false

    /// 资源与采样预算。默认按设备内存自动收敛；在 `generate` 开始时取快照。
    public var budget: GGUFBudget

    private let worker: DispatchQueue
    private let slot = GGUFSessionSlot()
    private let stopFlag = GGUFStopFlag()

    public init(budget: GGUFBudget = .adaptive()) {
        self.budget = budget
        self.worker = DispatchQueue(label: "com.yourname.miniskit.gguf.worker", qos: .userInitiated)
    }

    // MARK: 公开 API

    /// 用本地 GGUF 模型生成回答。
    ///
    /// - Parameters:
    ///   - model: 本地 `.gguf` 文件 URL（沙盒内/安全作用域内的真实文件）。
    ///   - prompt: 用户纯文本。角色标记、系统提示、停止符等全部由桥按模型内置聊天模板构建；
    ///     模板缺失或无法识别时依次回退 chatml → 纯文本补全格式。
    ///   - onToken: 主线程增量回调，按顺序收到每次新增的完整 UTF-8 文本片段。
    /// - Returns: 本次生成的全部文本（等于 `onToken` 片段按序拼接；用户 `stop()` 时返回已交付的部分）。
    /// - Throws: `GGUFError`（忙碌/空输入/模型或上下文失败/提示过长/生成失败）或 `CancellationError`。
    public func generate(model: URL,
                         prompt: String,
                         onToken: @escaping @MainActor (String) -> Void) async throws -> String {
        guard !busy else { throw GGUFError.busy }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GGUFError.emptyPrompt }
        guard model.isFileURL, FileManager.default.isReadableFile(atPath: model.path) else {
            throw GGUFError.modelMissing(model.lastPathComponent)
        }
        // 防御性上限：纯文本超过 1 MiB 已经没有意义，也不该在主线程上编码。
        guard prompt.utf8.count <= 1_048_576 else {
            throw GGUFError.promptTooLong("输入过长，请缩短后再试")
        }

        busy = true
        defer { busy = false }
        stopFlag.set(false)

        let budgetSnapshot = budget
        let modelPath = model.path
        let slot = self.slot
        let worker = self.worker
        let stopFlag = self.stopFlag

        let (stream, continuation) = AsyncStream<String>.makeStream(of: String.self)
        let streamBox = GGUFStreamBox(continuation)
        let resultBox = GGUFResultBox()

        worker.async {
            Self.runWorker(modelPath: modelPath,
                           prompt: prompt,
                           budget: budgetSnapshot,
                           slot: slot,
                           stopFlag: stopFlag,
                           streamBox: streamBox,
                           resultBox: resultBox)
        }

        var accumulated = ""
        for await delta in stream {
            if Task.isCancelled {
                // 任务被取消：尽早让 decoder 停下，但继续排空流，避免悬挂。
                self.stopFlag.set(true)
                slot.requestStop()
                continue
            }
            if stopFlag.isSet {
                continue // 已经按下停止：丢弃尚未交付的增量，等待流收尾
            }
            accumulated += delta
            onToken(delta)
        }

        if Task.isCancelled {
            self.stopFlag.set(true)
            slot.requestStop()
            throw CancellationError()
        }

        switch resultBox.take() {
        case .success:
            return accumulated
        case .failure(let error):
            // 用户主动停止时，即使桥报“未产出任何 token 就取消”，也当作正常收尾（返回已交付文本）。
            if stopFlag.isSet, let ggufError = error as? GGUFError, case .cancelled = ggufError {
                return accumulated
            }
            throw error
        }
    }

    /// 停止当前生成。可随时调用（含加载途中）；不阻塞、不释放内存。
    /// 生成协程会以“已生成的文本”正常返回。
    public func stop() {
        stopFlag.set(true)
        guard busy else { return }
        slot.requestStop()
    }

    /// 卸载模型并释放 KV/上下文内存（也停止正在进行的生成）。
    /// 释放发生在后台串行队列上，排在任何进行中的推理之后；主线程只标记状态。
    public func unload() {
        stopFlag.set(true)
        if busy {
            slot.requestStop()
        }
        let slot = self.slot
        worker.async {
            slot.close()
        }
    }

    // MARK: 后台 worker（全部 llama.cpp 调用都在这里）

    /// 在 worker 串行队列上完成：按需加载模型 → 生成 → 汇报结果。
    /// 不访问任何主线程状态；与主线程只通过线程安全的槽、流、结果盒交互。
    nonisolated private static func runWorker(modelPath: String,
                                              prompt: String,
                                              budget: GGUFBudget,
                                              slot: GGUFSessionSlot,
                                              stopFlag: GGUFStopFlag,
                                              streamBox: GGUFStreamBox,
                                              resultBox: GGUFResultBox) {
        var config = budget.makeConfig()
        let errorCapacity = 512
        var errorBuffer = [CChar](repeating: 0, count: errorCapacity)

        // 1) 加载（或复用）模型 + 上下文。阻塞在后台队列上。
        let opened: OpaquePointer? = withUnsafePointer(to: &config) { configPointer in
            slot.openIfNeeded(path: modelPath,
                              config: configPointer,
                              error: &errorBuffer,
                              errorSize: errorCapacity)
        }
        guard let session = opened else {
            let message = text(from: errorBuffer)
            resultBox.set(.failure(GGUFError.loadFailed(message.isEmpty ? "无法打开模型" : message)))
            streamBox.finish()
            return
        }

        // 2) 开跑前清停止位（与 stop() 互斥），并核对加载途中是否已被停止。
        //    stop() 先置 stopFlag 再调 requestStop，因此这里“清完再看 flag”不会漏掉任何停止请求：
        //    · 停止发生在清位之前 → flag 已置位，这里直接返回 cancelled；
        //    · 停止发生在清位之后 → requestStop 会把 C 停止位立起来，generate 入口就返回 cancelled。
        slot.clearStop(session)
        if stopFlag.isSet {
            resultBox.set(.failure(GGUFError.cancelled))
            streamBox.finish()
            return
        }

        // 3) 生成。提示词按 UTF-8 字节交给桥，模板由桥内部套用。
        let promptCString = Array(prompt.utf8CString)
        let byteCount = max(0, promptCString.count - 1)
        let contextPointer = Unmanaged.passUnretained(streamBox).toOpaque()

        var status: Int = LUMO_GGUF_ERR_INTERNAL
        promptCString.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            status = Int(lumo_gguf_generate(
                session,
                base,
                byteCount,
                { context, bytes, length in
                    guard let context, length > 0 else { return }
                    let box = Unmanaged<GGUFStreamBox>.fromOpaque(context).takeUnretainedValue()
                    box.yield(bytes: bytes, length: length)
                },
                contextPointer,
                &errorBuffer,
                errorCapacity
            ))
        }

        // 4) 汇报结果（先写结果再关流，消费端读完流一定拿得到结果）。
        if status == LUMO_GGUF_OK {
            resultBox.set(.success(""))
        } else {
            let message = text(from: errorBuffer)
            switch status {
            case LUMO_GGUF_ERR_CANCELED:
                resultBox.set(.failure(GGUFError.cancelled))
            case LUMO_GGUF_ERR_PROMPT_TOO_LONG:
                resultBox.set(.failure(GGUFError.promptTooLong(message.isEmpty ? "输入超出上下文窗口" : message)))
            case LUMO_GGUF_ERR_MODEL:
                resultBox.set(.failure(GGUFError.loadFailed(message.isEmpty ? "模型不可用" : message)))
            case LUMO_GGUF_ERR_CONTEXT:
                resultBox.set(.failure(GGUFError.contextFailed(message.isEmpty ? "上下文创建失败" : message)))
            case LUMO_GGUF_ERR_ARGUMENT where byteCount == 0:
                resultBox.set(.failure(GGUFError.emptyPrompt))
            default:
                resultBox.set(.failure(GGUFError.generationFailed(message.isEmpty ? "status \(status)" : message)))
            }
        }
        streamBox.finish()
    }

    nonisolated private static func text(from buffer: [CChar]) -> String {
        buffer.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return "" }
            return String(cString: base)
        }
    }
}
