import Foundation

/// 竞争正常结果与 timeout 的一次性闸门；迟到结果绝不二次 resume continuation。
final class ToolTimeoutGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<String, Never>

    init(_ continuation: CheckedContinuation<String, Never>) {
        self.continuation = continuation
    }

    @discardableResult
    func finish(_ value: String) -> Bool {
        lock.lock()
        guard !finished else { lock.unlock(); return false }
        finished = true
        lock.unlock()
        continuation.resume(returning: value)
        return true
    }
}
