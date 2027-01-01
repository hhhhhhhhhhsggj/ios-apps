import Foundation
import Speech
import UIKit
import AVFoundation
import Combine

/// 语音输入：麦克风 → 实时转文字（中文优先，尽量用设备端识别）
@MainActor
final class VoiceInput: ObservableObject {
    static let shared = VoiceInput()

    @Published var recording = false
    @Published var error: String?

    /// 每次识别到的新文本（增量回调）
    var onText: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var lastText = ""
    private var generation=UUID()
    private var leased: UUID?
    @Published private(set) var starting=false

    func toggle(onText: @escaping (String) -> Void) {
        self.onText = onText
        if recording { stop() } else { start() }
    }

    func start() {
        guard !recording,!starting else {return}
        let ticket=UUID();generation=ticket;starting=true
        Task {
            defer { if generation==ticket {starting=false} }
            guard await askPermission(), generation==ticket,UIApplication.shared.applicationState == .active else {return}
            KeepAlive.shared.beginVoice()
            leased=ticket
            do {
                try await LumoAudioDevice.shared.acquireVoice(ticket)
                guard generation==ticket else { LumoAudioDevice.shared.releaseVoice(ticket);return }
                guard UIApplication.shared.applicationState == .active else {stop();return}
                try begin(ticket)
            } catch {
                guard generation==ticket else {return}; self.error=error.localizedDescription;stop()
            }
        }
    }

    private func askPermission() async -> Bool {
        let mic: Bool = await withCheckedContinuation { c in
            AVAudioApplication.requestRecordPermission { ok in
                c.resume(returning: ok)
            }
        }
        guard mic else {
            error = "没有麦克风权限，去 设置 → Lumo 打开"
            return false
        }
        let sp: Bool = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { st in
                c.resume(returning: st == .authorized)
            }
        }
        guard sp else {
            error = "没有语音识别权限，去 设置 → Lumo 打开"
            return false
        }
        return true
    }

    private func begin(_ ticket:UUID) throws {
        guard let rec = recognizer, rec.isAvailable else {
            error = "中文语音识别暂不可用";stop();return
        }
        lastText = ""
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if rec.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }

        let e = AVAudioEngine()
        let input = e.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else {
            error = "麦克风不可用";stop()
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { buf, _ in
            req.append(buf)
        }
        e.prepare()
        try e.start()

        task = rec.recognitionTask(with: req) { [weak self] result, err in
            guard let self else { return }
            if let r = result {
                let s = r.bestTranscription.formattedString
                Task { @MainActor in
                    guard self.generation==ticket,s != self.lastText else { return }
                    self.lastText = s
                    self.onText?(s)
                }
                if r.isFinal {
                    Task { @MainActor in if self.generation==ticket {self.stop()} }
                }
            }
            if let err {
                Task { @MainActor in
                    guard self.generation==ticket else {return}
                    self.error = err.localizedDescription
                    self.stop()
                }
            }
        }

        engine = e
        request = req
        recording = true
        error = nil
    }

    func stop() {
        generation=UUID();starting=false
        if let e = engine {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
        }
        request?.endAudio()
        task?.cancel()
        engine = nil
        request = nil
        task = nil
        if recording { recording = false }
        if let id=leased {
            leased=nil;LumoAudioDevice.shared.releaseVoice(id);KeepAlive.shared.endVoice()
        }
    }
}
