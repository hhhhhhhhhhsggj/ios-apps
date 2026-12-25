import Combine
import Darwin
import Foundation
import UIKit

/// 本机资源与性能策略的真实读数。
/// 只读取系统 API（task_info / 磁盘容量 / 热状态 / 低电量 / 内存警告通知），
/// 不做压测、不编造帧率或内存数字；收到内存警告或过热时只释放可再生的模型/KV，
/// 不删除任何用户文件，也不阻止之后重新发起下载或推理。
@MainActor final class MemoryDiagnostics: ObservableObject {
    static let shared = MemoryDiagnostics()

    @Published private(set) var physicalBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    /// 进程物理内存占用（phys_footprint），由 task_info(TASK_VM_INFO) 读取。
    @Published private(set) var footprintBytes: UInt64 = 0
    /// 进程常驻内存（resident_size），仅作对照。
    @Published private(set) var residentBytes: UInt64 = 0
    /// 设备可用存储（important usage）。
    @Published private(set) var freeBytes: UInt64 = 0
    /// 进程占用 / 物理内存的实测比值文本（不是系统内存压力等级）。
    @Published private(set) var pressure: String = "未知"
    @Published private(set) var thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    @Published private(set) var lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published private(set) var warnings: [String] = []
    @Published private(set) var memoryWarningCount: Int = 0
    @Published private(set) var lastMemoryWarning: Date?

    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var lastThermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState

    private init() {
        refresh()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            // Timer 回调不在 MainActor 上，显式切回主线程再读状态。
            Task { @MainActor [weak self] in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                           object: nil,
                                           queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleMemoryWarning() }
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                           object: nil,
                                           queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        })
        observers.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange,
                                           object: nil,
                                           queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        })
    }

    func refresh() {
        let info = ProcessInfo.processInfo
        physicalBytes = info.physicalMemory
        lowPower = info.isLowPowerModeEnabled
        let previousThermal = lastThermal
        let currentThermal = info.thermalState
        thermal = currentThermal
        lastThermal = currentThermal
        readTaskMemory()
        readFreeSpace()
        let gib = Double(physicalBytes) / 1_073_741_824.0
        let used = Double(footprintBytes) / 1_073_741_824.0
        let percent = physicalBytes > 0 ? Double(footprintBytes) / Double(physicalBytes) * 100.0 : 0
        pressure = String(format: "%.2f / %.1f GB（%.0f%%）", used, gib, percent)

        var w: [String] = []
        if lowPower { w.append("系统低电量模式：本地推理自动限制线程与上下文") }
        if currentThermal == .serious { w.append("设备较热：已按降档预算运行，空闲时释放模型") }
        if currentThermal == .critical { w.append("设备过热：已释放本地模型，降温后可重新加载") }
        if percent > 55 { w.append("当前进程占用超过物理内存 55%：可先释放本地模型或空闲 Python") }
        if freeBytes > 0 && freeBytes < 500 * 1024 * 1024 { w.append("设备可用存储不足 500 MB") }
        if let stamp = lastMemoryWarning, Date().timeIntervalSince(stamp) < 120 {
            w.append("最近收到系统内存警告：已请求释放本地模型与 KV（之后可重新加载）")
        }
        warnings = w

        // 热状态跃迁时释放可再生的模型/KV：
        // · critical：立即停止并释放（与 BackgroundProtection 的全局策略一致，重复调用是幂等的）；
        // · serious：不打断正在跑的生成，只在引擎空闲时释放，下次生成会按降档预算重载。
        if currentThermal != previousThermal {
            if currentThermal == .critical {
                GGUFEngine.shared.releaseMemory()
            } else if currentThermal == .serious {
                if !GGUFEngine.shared.busy && GGUFEngine.shared.loadedModel != nil {
                    GGUFEngine.shared.releaseMemory()
                }
            }
        }
    }

    /// 系统内存警告：只释放可再生的本地模型/KV，不删除任何文件，也不禁止之后重新下载或加载。
    private func handleMemoryWarning() {
        memoryWarningCount += 1
        lastMemoryWarning = Date()
        GGUFEngine.shared.releaseMemory()
        refresh()
    }

    private func readTaskMemory() {
        var vm = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let status = withUnsafeMutablePointer(to: &vm) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        if status == KERN_SUCCESS {
            footprintBytes = UInt64(vm.phys_footprint)
            residentBytes = UInt64(vm.resident_size)
            return
        }
        // 退化路径：老 SDK / 权限限制下读基础的 resident_size，不伪造占用量。
        var basic = mach_task_basic_info()
        var basicCount = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let basicStatus = withUnsafeMutablePointer(to: &basic) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) { rebound in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &basicCount)
            }
        }
        if basicStatus == KERN_SUCCESS {
            footprintBytes = UInt64(basic.resident_size)
            residentBytes = footprintBytes
        }
    }

    private func readFreeSpace() {
        let root = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        if let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage {
            freeBytes = UInt64(max(0, available))
            return
        }
        if let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let available = values.volumeAvailableCapacity {
            freeBytes = UInt64(max(0, available))
        }
    }

    static func format(_ n: UInt64) -> String {
        let value = Double(n)
        if value >= 1_073_741_824 { return String(format: "%.2f GB", value / 1_073_741_824) }
        if value >= 1_048_576 { return String(format: "%.1f MB", value / 1_048_576) }
        if value >= 1024 { return String(format: "%.0f KB", value / 1024) }
        return "\(n) B"
    }

    static func thermalText(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "正常"
        case .fair: return "温热"
        case .serious: return "较热 · 降档"
        case .critical: return "过热 · 释放模型"
        @unknown default: return "未知"
        }
    }
}
