import Foundation
import AVFoundation
import UIKit

/// 后台保活：播放静音音频，让 App 在后台不被立刻挂起。
/// 默认关闭；受 iOS 调度限制，不承诺后台持续可用。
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

    private var observers: [NSObjectProtocol] = []
    private(set) var wantsRunning = false
    private(set) var running = false
    private(set) var failure: Failure?
    private var starting = false
    private var interrupted = false
    private var needsManualResume = false
    private var audioEpoch = UUID()
    private var attemptsSuppressed = false
    private var foreground = true
    private var recordingIntent = false
    private var lastPreference = false
    private var taskEpoch = UUID()
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var failures = 0
    private var nextAttemptAt = Date.distantPast
    private var retryTask: Task<Void, Never>?
    private var loggedFailure: Failure?
    private var loggedAt = Date.distantPast
    private static let maxAutomaticRetries = 4
    private static let maxBackoff: TimeInterval = 60
    private static let logQuietInterval: TimeInterval = 300
    private let device = LumoAudioDevice.shared
    var statusText: String {
        if running { return "音频保活运行中" }
        if !wantsRunning { return "音频保活未启用" }
        if recordingIntent {return "麦克风优先"}
        if interrupted {return "系统中断中，未重新激活"}
        if needsManualResume {return "已暂停，请手动恢复"}
        if let failure { return "保活未生效：" + failure.text }
        return starting ? "正在启动静音音频" : "音频保活等待中"
    }
    private func publish() {
        BackgroundProtection.shared.reportAudio(running:running, text:statusText)
    }
    private init() {
        lastPreference = UserDefaults.standard.bool(forKey: "pref.keepAlive")
        let center=NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object:nil,queue:nil) { [weak self] note in
            let type=note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let option=note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in self?.interruption(typeRaw:type,optionRaw:option) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,object:nil,queue:nil){ [weak self] _ in
            Task { @MainActor in self?.mediaReset() }
        })
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification,object:nil,queue:nil){ [weak self] _ in
            Task { @MainActor in self?.preferenceChanged() }
        })
    }
    private var eligible:Bool {
        wantsRunning && foreground && !interrupted && !needsManualResume && !recordingIntent && BackgroundProtection.shared.mayPlayAudio
    }
    func foregroundChanged(_ active:Bool) {
        guard active != foreground else {return}
        foreground=active
        if active {endBackgroundTask(); recover()}
        else {
            retryTask?.cancel();retryTask=nil
            if starting {invalidatePlayer(release:true)}
        }
        publish()
    }
    func beginVoice() {
        recordingIntent=true
        invalidatePlayer(release:true)
        publish()
    }
    func endVoice() {
        guard recordingIntent else {return};recordingIntent=false
        if eligible {recover()};publish()
    }
    func resumeExplicitly(){
        guard wantsRunning, foreground, !recordingIntent else {return}
        interrupted=false;needsManualResume=false;recover();publish()
    }
    func start() {
        guard BackgroundProtection.shared.mayPlayAudio else {stop();return}
        wantsRunning = true
        guard eligible,!running,!starting,!attemptsSuppressed else {return}
        guard !VoiceInput.shared.recording else {return}
        // refresh() 会被任务/热/内存/前后台状态频繁触发，只允许一条排队中的激活。
        guard Date() >= nextAttemptAt else { return }
        let id=UUID();audioEpoch=id;starting=true;publish()
        device.begin(id) { [weak self] result in
            guard let self, self.audioEpoch==id else {return}
            guard self.eligible else {self.invalidatePlayer(release:true);self.publish();return}
            self.starting=false
            switch result {
            case .playing:
                self.running = true
                self.failure=nil;self.resetBackoff()
                Console.shared.append(.output, "[保活] 已启用（静音音频）")
            case let .failed(code, player):
                let error=NSError(domain:NSOSStatusErrorDomain,code:code)
                self.fail(player ? .player : Self.classify(error),error:error)
            }
            self.publish()
        }
    }
    private func invalidatePlayer(release:Bool) {
        retryTask?.cancel();retryTask=nil
        let id=audioEpoch
        let hadPlayer=starting || running
        audioEpoch=UUID();starting=false;running=false
        if hadPlayer {device.end(id,release:release)}
    }
    func stop() {
        wantsRunning = false
        let wasActive=running || starting
        invalidatePlayer(release:true)
        failure=nil;resetBackoff();publish()
        if wasActive {Console.shared.append(.output,"[保活] 已停止")}
    }

    private func interruption(typeRaw:UInt?,optionRaw:UInt?) {
        guard let raw=typeRaw,let type=AVAudioSession.InterruptionType(rawValue:raw) else {return}
        switch type {
        case .began:
            guard !interrupted else {return}
            interrupted=true
            invalidatePlayer(release:false)
            if recordingIntent {VoiceInput.shared.stop()}
            if wantsRunning {Console.shared.append(.output,"[保活] 系统音频中断，取消重试")}
        case .ended:
            guard interrupted else {return};interrupted=false
            guard wantsRunning else {publish();return}
            let options=AVAudioSession.InterruptionOptions(rawValue:optionRaw ?? 0)
            if options.contains(.shouldResume) { recover() }
            else { needsManualResume=true }
        @unknown default:break
        }
        publish()
    }
    private func mediaReset() {
        invalidatePlayer(release:false)
        if recordingIntent {VoiceInput.shared.stop()}
        interrupted=false;needsManualResume=wantsRunning
        publish()
    }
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


    private func scheduleRetry(after delay: TimeInterval) {
        retryTask?.cancel()
        guard wantsRunning, failures <= Self.maxAutomaticRetries else { attemptsSuppressed=true;return }
        guard eligible else {return}
        let revision=audioEpoch
        retryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            guard let self, self.audioEpoch==revision, self.eligible,!self.running,!self.starting else { return }
            self.nextAttemptAt = .distantPast;self.start()
        }
    }
    private func recover() {
        guard wantsRunning, !running else { return }
        guard eligible,!starting else {return}
        resetBackoff(); failure = nil; start()
    }
    private func resetBackoff() {
        failures = 0;attemptsSuppressed=false
        nextAttemptAt = .distantPast
        retryTask?.cancel();retryTask=nil;loggedFailure = nil;loggedAt = .distantPast
    }
    private func preferenceChanged() {
        let on=UserDefaults.standard.bool(forKey:"pref.keepAlive")
        guard lastPreference != on else {return}
        lastPreference=on
        if !on {needsManualResume=false;stop()}
        BackgroundProtection.shared.audio(on)
    }
    // The system grants a finite lease. Never renew twice for the same transition.
    func extendOnBackground() {
        guard bgTask == .invalid, !foreground, BackgroundProtection.shared.work else {return}
        let ticket=UUID();taskEpoch=ticket
        bgTask=UIApplication.shared.beginBackgroundTask(withName:"lumo.bg"){ [weak self] in
            Task { @MainActor in
                guard let self,self.taskEpoch==ticket else {return}
                self.endBackgroundTask()
            }
        }
    }
    func endBackgroundTask() {
        guard bgTask != .invalid else {return}
        let old=bgTask;bgTask = .invalid;taskEpoch=UUID()
        UIApplication.shared.endBackgroundTask(old)
    }
}

/// The single audio-session control lane is independent of the UI. Never synchronously wait on it.
final class LumoAudioDevice: @unchecked Sendable {
    static let shared=LumoAudioDevice()
    private let lane=DispatchQueue(label:"lumo.audio.session",qos:.userInitiated)
    private var player:AVAudioPlayer?
    private var owner:UUID?
    private var microphone:UUID?
    private var sessionActive=false
    private init(){}
    enum Outcome: Sendable {case playing,failed(Int,Bool)}
    func begin(_ ticket:UUID, report:@escaping @MainActor @Sendable (Outcome)->Void){
        lane.async { [self] in
            let value=play(ticket)
            Task { @MainActor in report(value) }
        }
    }
    private func play(_ ticket:UUID)->Outcome {
        guard microphone==nil else {return .failed(561017449,false)}
        shutdown(release:true)
        let session=AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default,
                                    options: [.mixWithOthers])
            try session.setActive(true)
            sessionActive = true;owner=ticket
        } catch {return .failed((error as NSError).code,false)}
        guard let data = Self.silentWav() else {shutdown(release:true);return .failed(0,true)}
        do {
            let p=try AVAudioPlayer(data:data);p.numberOfLoops = -1;p.volume=0
            guard p.prepareToPlay() else {shutdown(release:true);return .failed(0,true)}
            guard p.play() else {shutdown(release:true);return .failed(0,true)}
            player=p;return .playing
        } catch {shutdown(release:true);return .failed((error as NSError).code,true)}
    }
    func end(_ ticket:UUID,release:Bool){
        lane.async { [self] in guard owner==ticket else {return};shutdown(release:release) }
    }
    private func shutdown(release:Bool){
        guard owner != nil else {return}
        player?.stop();player=nil;owner=nil
        guard sessionActive else {return};sessionActive=false
        let session=AVAudioSession.sharedInstance()
        if release && microphone==nil && session.category == .playback {
            try? session.setActive(false,options:.notifyOthersOnDeactivation)
        }
    }
    func acquireVoice(_ ticket:UUID) async throws {
        try await withCheckedThrowingContinuation { (c:CheckedContinuation<Void,Error>) in
            lane.async { [self] in
                guard microphone==nil else {c.resume(throwing:NSError(domain:NSOSStatusErrorDomain,code:561017449));return}
                shutdown(release:true)
                do {
                    let session=AVAudioSession.sharedInstance()
                    try session.setCategory(.record,mode:.measurement,options:[.duckOthers])
                    try session.setActive(true);microphone=ticket;c.resume()
                } catch {c.resume(throwing:error)}
            }
        }
    }
    func releaseVoice(_ ticket:UUID){
        lane.async { [self] in
            guard microphone==ticket else {return};microphone=nil
            let session=AVAudioSession.sharedInstance()
            if session.category == .record {try? session.setActive(false,options:.notifyOthersOnDeactivation)}
        }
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
