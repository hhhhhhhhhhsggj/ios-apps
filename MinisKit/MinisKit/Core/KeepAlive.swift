import Foundation
import AVFoundation
import UIKit

/// 后台保活：播放静音音频，让 App 在后台不被立刻挂起。
/// 与音乐播放器同一机制，代价是持续耗电（约 2-5%/小时）。
///
/// ## 音频会话激活失败的语义（非代码缺陷）
/// Apple 文档（`AVAudioSession.setActive(_:options:)`）：
/// > “The session fails to activate if another audio session has higher priority than yours
/// >  (such as a phone call) and neither audio session allows mixing.”
/// 对应的错误常量是 `AVAudioSessionErrorInsufficientPriority`（Swift 新名 `AVAudioSession.ErrorCode.insufficientPriority`），
/// 四字符码 `'!pri'` = 0x21707269 = **561017449**，正是用户截图里的 OSStatus。
/// 另外 `'!int'`（cannotInterruptOthers，560557684）也是“被别的音频占用”。
///
/// 这类失败是**环境状态**（通话中、别的 App 正在独占音频、系统优先级不给），不是 bug：
/// · 不能在每次 `BackgroundProtection.refresh()` 时都重试并往控制台刷屏；
/// · 不能假装已经保活成功（`running` 只在静音播放器真的播起来之后才为 true）；
/// · 只能在环境变化（回前台、系统中断结束、媒体服务重置、用户重新开启开关）时合理重试。
@MainActor
final class KeepAlive {
    static let shared = KeepAlive()

    /// 保活无法启动的真实原因，可直接展示（不伪造成功）。
    enum Failure: Equatable {
        /// 被其它 App / 通话 / 系统优先级占用（561017449 '!pri'、560557684 '!int'）
        case occupied
        /// 本机音频会话或媒体服务当前不可用（'!pla' / '!cat' / 'msrv' / 其它 OSStatus）
        case unavailable
        /// 静音播放器本身创建或启动失败
        case player

        var text: String {
            switch self {
            case .occupied: return "音频被其它 App 或通话占用（系统未给到优先级）"
            case .unavailable: return "系统音频当前不可用"
            case .player: return "静音播放器无法启动"
            }
        }
    }

    /// 已知的 AVAudioSession OSStatus（四字符码，与 Apple 头文件一致）。
    /// 只用于把失败归类并给出人话说明，绝不用于“忽略错误”。
    enum SessionCode {
        static let insufficientPriority = 561017449   // '!pri' 0x21707269
        static let cannotInterruptOthers = 560557684  // '!int' 0x21696E74
        static let incompatibleCategory = 560161140   // '!cat' 0x21636174
        static let cannotStartPlaying = 561015905     // '!pla' 0x21706C61
        static let mediaServicesFailed = 1836282486   // 'msrv' 0x6D737276
    }

    private var player: AVAudioPlayer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var observers: [NSObjectProtocol] = []
    /// 用户/任务是否仍希望保活：被系统中断后只在仍然希望时恢复。
    private(set) var wantsRunning = false
    private(set) var running = false
    /// 最近一次启动失败的原因；成功启动或 stop() 后清空。
    /// 不伪造成功：`running == false` 且“仍在退避/已放弃自动重试”时这里一定有值。
    private(set) var failure: Failure?
    /// 用户/界面可直接读的诚实状态（不写“运行中”除非真的在播）。
    var statusText: String {
        if running { return "音频保活运行中" }
        if let failure { return "保活未生效：" + failure.text }
        return wantsRunning ? "音频保活等待中" : "音频保活未启用"
    }

    /// 连续失败次数（成功即清零），用于指数退避与自动重试上限。
    private var failures = 0
    /// 下一次允许尝试的时间点；失败后随 refresh 反复调用 start() 也会被挡在这里。
    private var nextAttemptAt = Date.distantPast
    private var retryTask: Task<Void, Never>?
    /// 同一个失败原因只提示一次（或在很久之后才再提示）。
    private var loggedFailure: Failure?
    private var loggedAt = Date.distantPast
    /// 会话是否由我们自己激活过（只有激活过才去 deactivate，避免误关语音输入/播放器的会话）。
    private var sessionActive = false
    /// 上一次看到的“后台保活”开关值（用于识别用户显式重新开启）。
    private var lastPreference = false

    /// 自动重试上限；之后只在恢复事件（回前台、中断结束、媒体服务重置、用户重新开启）时再试。
    private static let maxAutomaticRetries = 4
    private static let maxBackoff: TimeInterval = 60
    /// 同一失败原因的静默窗口：期间不重复刷屏。
    private static let logQuietInterval: TimeInterval = 300

    private init() {
        lastPreference = UserDefaults.standard.bool(forKey: "pref.keepAlive")
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            // 只把 UInt 原始值带进 MainActor，避免跨隔离传递 Notification。
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOption = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in self?.interruption(typeRaw: rawType, optionRaw: rawOption) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            // 媒体服务被重置 = 全新的音频环境，清空退避后重试一次。
            Task { @MainActor in self?.recover() }
        })
        // 回到前台：系统音频优先级环境可能已经变化（通话/其它 App 结束），清空退避再试一次。
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.recover() }
        })
        // 用户显式开关“后台保活”（Prefs.keepAlive 写 UserDefaults）：视为新的启用意图。
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.preferenceChanged() }
        })
    }

    // MARK: 启停

    func start() {
        wantsRunning = true
        guard !running else { return }
        // 前台语音输入正在用麦克风：会话优先权归它，这里不改写类别、不抢激活，也不算失败。
        guard !VoiceInput.shared.recording else {
            scheduleRetryWhileVoiceActive(after: 2)
            return
        }
        // 退避期内直接返回：refresh() 会被任务/热/内存/前后台状态频繁触发，不能每次都重试。
        guard Date() >= nextAttemptAt else { return }

        let session = AVAudioSession.sharedInstance()
        do {
            // .playback + .mixWithOthers：静音保活不打断用户自己的音乐/播客。
            try session.setCategory(.playback, mode: .default,
                                    options: [.mixWithOthers])
            try session.setActive(true)
            sessionActive = true
        } catch {
            // 激活失败（常见：561017449 '!pri'）：如实记录一次原因并进入退避，running 保持 false。
            fail(Self.classify(error), error: error)
            return
        }

        guard let data = Self.silentWav() else {
            fail(.player, error: nil)
            return
        }
        do {
            let p = try AVAudioPlayer(data: data)
            p.numberOfLoops = -1          // 无限循环
            p.volume = 0                  // 完全静音
            p.prepareToPlay()
            guard p.play() else {
                deactivateSession()
                fail(.player, error: nil)
                return
            }
            player = p
            running = true
            failure = nil
            resetBackoff()
            Console.shared.append(.output, "[保活] 已启用（静音音频）")
        } catch {
            deactivateSession()
            fail(.player, error: error)
        }
    }

    func stop() {
        wantsRunning = false
        player?.stop()
        player = nil
        running = false
        failure = nil
        resetBackoff()
        deactivateSession()
        Console.shared.append(.output, "[保活] 已停止")
    }

    // MARK: 系统中断

    private func interruption(typeRaw: UInt?, optionRaw: UInt?) {
        guard let raw = typeRaw, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            // 被电话/其它 App 打断：播放已被系统停下，但不改变用户意图，也不算“失败”。
            player?.stop()
            player = nil
            running = false
            sessionActive = false
            Console.shared.append(.output, "[保活] 音频被系统中断")
        case .ended:
            guard wantsRunning else { return }
            let options = optionRaw.map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            if options.contains(.shouldResume) { recover() }
        @unknown default:
            break
        }
    }

    // MARK: 失败 / 退避 / 恢复

    /// 把 AVAudioSession 的 OSStatus 归类成人话原因。
    private static func classify(_ error: Error) -> Failure {
        let code = (error as NSError).code
        switch code {
        case SessionCode.insufficientPriority, SessionCode.cannotInterruptOthers:
            return .occupied
        default:
            return .unavailable
        }
    }

    /// 记录失败：不计成功、不改写 running、同因只提示一次，并安排有限次数的指数退避重试。
    private func fail(_ kind: Failure, error: Error?) {
        running = false
        player?.stop()
        player = nil
        failure = kind
        failures += 1
        let delay = min(Self.maxBackoff, pow(2, Double(min(failures, 6))))
        nextAttemptAt = Date().addingTimeInterval(delay)
        logFailureOnce(kind, error: error, delay: delay)
        scheduleRetry(after: delay)
    }

    /// 同一个原因只报一次（或在静默窗口之后才再报），避免 refresh 循环刷屏。
    private func logFailureOnce(_ kind: Failure, error: Error?, delay: TimeInterval) {
        let now = Date()
        guard loggedFailure != kind || now.timeIntervalSince(loggedAt) > Self.logQuietInterval else { return }
        loggedFailure = kind
        loggedAt = now
        let code = error.map { ($0 as NSError).code }
        let detail = code.map { "OSStatus \($0)" } ?? "无错误码"
        Console.shared.append(.error, "[保活] 音频会话未就绪：\(kind.text)（\(detail)）。保活未生效，\(Int(delay)) 秒后再试；同类原因不再重复提示。")
    }

    /// 有限的自动重试；超过上限后静默等待恢复事件，不在后台无限自旋。
    private func scheduleRetry(after delay: TimeInterval) {
        retryTask?.cancel()
        guard wantsRunning, failures <= Self.maxAutomaticRetries else { return }
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard self.wantsRunning, !self.running else { return }
            self.nextAttemptAt = .distantPast
            self.start()
        }
    }

    /// 语音输入占用麦克风期间，不算失败地稍后再试；最多等 1 分钟，之后交给下一次 refresh/恢复事件。
    private func scheduleRetryWhileVoiceActive(after delay: TimeInterval, attempts: Int = 0) {
        retryTask?.cancel()
        guard wantsRunning, attempts < 30 else { return }
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard self.wantsRunning, !self.running else { return }
            if VoiceInput.shared.recording {
                self.scheduleRetryWhileVoiceActive(after: delay, attempts: attempts + 1)
            } else {
                self.start()
            }
        }
    }

    /// 环境变了（回前台 / 中断结束 / 媒体服务重置 / 用户重新开启）：清空退避，给一次真实重试。
    private func recover() {
        guard wantsRunning, !running else { return }
        resetBackoff()
        failure = nil
        start()
    }

    private func resetBackoff() {
        failures = 0
        nextAttemptAt = .distantPast
        retryTask?.cancel()
        retryTask = nil
        loggedFailure = nil
        loggedAt = .distantPast
    }

    /// 用户重新打开“后台保活”开关时立刻给一次机会；关掉时清干净状态，不留“假运行”。
    private func preferenceChanged() {
        let on = UserDefaults.standard.bool(forKey: "pref.keepAlive")
        guard on != lastPreference else { return }
        lastPreference = on
        if on {
            wantsRunning = true
            recover()
        } else {
            wantsRunning = false
            failure = nil
            resetBackoff()
        }
    }

    /// 只有会话确实由我们激活过才去激活；前台语音输入占着会话时绝不关（否则会掐断录音）。
    private func deactivateSession() {
        guard sessionActive else { return }
        sessionActive = false
        guard !VoiceInput.shared.recording else { return }
        try? AVAudioSession.sharedInstance().setActive(false,
                                                       options: .notifyOthersOnDeactivation)
    }

    /// 进入后台时申请额外时间（约 30 秒），给正在跑的请求收尾
    func extendOnBackground() {
        endBackgroundTask()
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "lumo.bg") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    func endBackgroundTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }

    // MARK: 静音 WAV

    /// 生成 1 秒 16-bit 单声道静音 WAV
    private static func silentWav(seconds: Double = 1.0,
                                  sampleRate: UInt32 = 8000) -> Data? {
        let frames = UInt32(Double(sampleRate) * seconds)
        let dataSize = frames * 2
        var d = Data(capacity: Int(44 + dataSize))

        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }

        d.append(contentsOf: Array("RIFF".utf8))
        u32(36 + dataSize)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8))
        u32(16)
        u16(1)                    // PCM
        u16(1)                    // mono
        u32(sampleRate)
        u32(sampleRate * 2)       // byte rate
        u16(2)                    // block align
        u16(16)                   // bits
        d.append(contentsOf: Array("data".utf8))
        u32(dataSize)
        d.append(Data(count: Int(dataSize)))

        return d.count > 44 ? d : nil
    }
}
