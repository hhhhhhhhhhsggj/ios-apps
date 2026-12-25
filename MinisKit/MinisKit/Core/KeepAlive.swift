import Foundation
import AVFoundation
import UIKit

/// 后台保活：播放静音音频，让 App 在后台不被立刻挂起。
/// 与音乐播放器同一机制，代价是持续耗电（约 2-5%/小时）。
@MainActor
final class KeepAlive {
    static let shared = KeepAlive()

    private var player: AVAudioPlayer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var observers: [NSObjectProtocol] = []
    /// 用户/任务是否仍希望保活：被系统中断后只在仍然希望时恢复。
    private(set) var wantsRunning = false
    private(set) var running = false

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            // 只把 UInt 原始值带进 MainActor，避免跨隔离传递 Notification。
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOption = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in self?.interruption(typeRaw: rawType, optionRaw: rawOption) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restartIfWanted() }
        })
    }

    // MARK: 启停

    func start() {
        wantsRunning = true
        guard !running else { return }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default,
                                    options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            Console.shared.append(.error, "[保活] 音频会话失败：\(error.localizedDescription)")
            return
        }

        guard let data = Self.silentWav() else { return }
        do {
            let p = try AVAudioPlayer(data: data)
            p.numberOfLoops = -1          // 无限循环
            p.volume = 0                  // 完全静音
            p.prepareToPlay()
            guard p.play() else { try? session.setActive(false); return }
            player = p
            running = true
            Console.shared.append(.output, "[保活] 已启用（静音音频）")
        } catch {
            Console.shared.append(.error, "[保活] 播放失败：\(error.localizedDescription)")
        }
    }

    func stop() {
        wantsRunning = false
        player?.stop()
        player = nil
        running = false
        try? AVAudioSession.sharedInstance().setActive(false,
                                                       options: .notifyOthersOnDeactivation)
        Console.shared.append(.output, "[保活] 已停止")
    }

    // MARK: 系统中断

    private func interruption(typeRaw: UInt?, optionRaw: UInt?) {
        guard let raw = typeRaw, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            // 被电话/其它 App 打断：播放停止，但不改变用户意图。
            running = false
            Console.shared.append(.output, "[保活] 音频被系统中断")
        case .ended:
            guard wantsRunning else { return }
            let options = optionRaw.map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            if options.contains(.shouldResume) { restartIfWanted() }
        @unknown default:
            break
        }
    }

    private func restartIfWanted() {
        guard wantsRunning, !running else { return }
        start()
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
