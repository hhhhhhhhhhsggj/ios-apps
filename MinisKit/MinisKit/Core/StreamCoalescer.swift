import Foundation

/// 主线程流式 UI 合并器：把高频 token 合成约 80ms 一次的可渲染批次。
/// 推理线程不等待 UI；结束、取消和异常路径都可显式 flush，避免尾部丢字。
@MainActor
final class StreamCoalescer {
    private var text = ""
    private var reasoning = ""
    private var flushTask: Task<Void, Never>?
    private var lastFlush = ContinuousClock.now
    private let interval: Duration
    private let deliver: (String, String) -> Void

    init(intervalMilliseconds: Int = 80,
         deliver: @escaping @MainActor (String, String) -> Void) {
        self.interval = .milliseconds(intervalMilliseconds)
        self.deliver = deliver
    }

    func append(text: String, reasoning: String) {
        self.text += text
        self.reasoning += reasoning
        let now = ContinuousClock.now
        if now - lastFlush >= interval {
            flush()
        } else if flushTask == nil {
            flushTask = Task { [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: self.interval)
                guard !Task.isCancelled else { return }
                await self.flush()
            }
        }
    }

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard !text.isEmpty || !reasoning.isEmpty else { return }
        let t = text, r = reasoning
        text = ""; reasoning = ""
        lastFlush = ContinuousClock.now
        deliver(t, r)
    }

    deinit { flushTask?.cancel() }
}
