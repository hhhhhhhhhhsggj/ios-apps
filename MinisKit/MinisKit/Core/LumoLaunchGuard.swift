import SwiftUI

/// 只跟踪一次前台正常根的首次挂载。未完成可能是系统终止或强退，不等于已确认崩溃。
@MainActor
final class LumoLaunchGuard: ObservableObject {
    enum Route { case waiting, recovery, normal }
    @Published private(set) var route: Route = .waiting
    @Published private(set) var diagnostic = "上次启动未完成。为避免反复退出，已暂停自动启动。"

    private enum Stage: String, Codable { case mounting, appeared }
    private struct Marker: Codable {
        let stage: Stage
        let build: String
    }
    private var armed = false
    private var appeared = false
    private var settle: Task<Void, Never>?

    private static func markerURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("lumo-launch-v1.json")
    }

    init() {
        do {
            let file = try FileHandle(forReadingFrom: Self.markerURL())
            defer { try? file.close() }
            route = .recovery // 旧版本或损坏的标记也不自动重试。
            if let data = try file.read(upToCount: 512),
               let last = try? JSONDecoder().decode(Marker.self, from: data),
               last.build.range(of: #"^[0-9.]{1,32}$"#, options: .regularExpression) != nil {
                let stage = last.stage == .mounting ? "加载主界面" : "等待界面稳定"
                diagnostic = "上次启动未完成（构建 \(last.build) · \(stage)）。为避免反复退出，已暂停自动启动。"
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // 冷启尚未活跃（如后台刷新）不写启动标记。
        } catch {
            diagnostic = "无法读取启动标记。请确认设备已解锁后重试。"
            route = .recovery
        }
    }

    private func mark(_ stage: Stage) throws {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        var url = try Self.markerURL()
        let data = try JSONEncoder().encode(Marker(stage: stage, build: build))
        try data.write(to: url, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func startIfReady(_ phase: ScenePhase, manual: Bool = false) {
        guard phase == .active, !LumoShield.shared.locked, !LumoShield.shared.masking,
              route == .waiting || (route == .recovery && manual) else { return }
        do {
            // 同步原子替换成功，才允许 SwiftUI 创建正常根及其状态对象。
            try mark(.mounting)
            armed = true
            route = .normal
        } catch {
            diagnostic = "暂时无法写入启动标记。请检查设备可用空间后重试。"
            route = .recovery
        }
    }

    func normalRootAppeared(_ phase: ScenePhase) {
        guard armed, !appeared else { return }
        appeared = true
        try? mark(.appeared) // 写失败仍保留 mounting，不能提前当成稳定。
        phaseChanged(phase)
    }

    func phaseChanged(_ phase: ScenePhase) {
        // 不清除上次中断的标记：只在本进程已主动开始正常启动后才有清除权。
        guard armed else { return }
        settle?.cancel()
        settle = nil
        if phase == .background {
            finish()
        } else if phase == .active && appeared {
            settle = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.finish()
            }
        }
    }

    private func finish() {
        guard armed else { return }
        do {
            try FileManager.default.removeItem(at: Self.markerURL())
            armed = false
        } catch {
            // 暂时不可写时不碰别的文件；下次前后台切换可再试。
        }
    }
}
