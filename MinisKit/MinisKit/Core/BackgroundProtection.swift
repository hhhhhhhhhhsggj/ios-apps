import Foundation
import UIKit
import CoreLocation
import Combine

/// Background execution is best effort. Never start location without a foreground user action.
@MainActor final class BackgroundProtection: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = BackgroundProtection()
    private let location = CLLocationManager()
    private var requested = false
    private var watches = Set<AnyCancellable>()
    private var foreground = true
    private var startup = false
    @Published private(set) var locationRunning = false
    @Published private(set) var note = "定位未启用"
    @Published private(set) var audioRunning = false
    @Published private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published private(set) var thermal = ProcessInfo.processInfo.thermalState
    @Published private(set) var work = false
    /// 最近一次内存警告/过热释放的说明；没有发生过时为空。
    @Published private(set) var lastRelief = ""
    @Published private(set) var lastReliefAt: Date?
    @Published private(set) var memoryPressure = false
    @Published private(set) var foregroundNow = true
    @Published private(set) var positionEnabled = false
    @Published private(set) var audioEnabled = UserDefaults.standard.bool(forKey: "pref.keepAlive")
    @Published private(set) var audioDetail = "未请求静音音频"
    var mayPlayAudio:Bool {
        work && thermal != .critical && !memoryPressure && !lowPower && audioEnabled && UserDefaults.standard.bool(forKey:"pref.keepAlive")
    }
    func reportAudio(running:Bool,text:String){
        if audioRunning != running {audioRunning=running}
        if audioDetail != text {audioDetail=text}
    }
    private override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        location.distanceFilter = 1000
        location.pausesLocationUpdatesAutomatically = true
        location.showsBackgroundLocationIndicator = true
    }
    func configure() {
        guard !startup else { return }; startup = true
        let env = ProcessInfo.processInfo
        for n in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange, UIApplication.didReceiveMemoryWarningNotification] {
            NotificationCenter.default.publisher(for:n).receive(on:RunLoop.main).sink { [weak self] event in
                guard let self else { return }
                self.lowPower = env.isLowPowerModeEnabled; self.thermal = env.thermalState
                self.relieve(event.name == UIApplication.didReceiveMemoryWarningNotification)
                self.refresh()
            }.store(in:&watches)
        }
        Publishers.CombineLatest4(AppState.shared.$busy, AlpineSession.shared.$busy, GGUFEngine.shared.$busy, PythonSession.shared.$phase)
            .map { $0.0 || $0.1 || $0.2 || $0.3.isBusy }.removeDuplicates().receive(on:RunLoop.main)
            .sink { [weak self] busy in self?.work = busy; self?.refresh() }.store(in:&watches)
        // 前后台切换：进入后台时若没有任务就停止保护；有任务则只申请系统允许的收尾时间，不硬撑。
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification).receive(on:RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.activate(false)
            }.store(in:&watches)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).receive(on:RunLoop.main)
            .sink { [weak self] _ in self?.activate(true) }.store(in:&watches)
        refresh()
    }
    func audio(_ on:Bool) {
        guard audioEnabled != on else {return}
        audioEnabled = on
        if UserDefaults.standard.bool(forKey:"pref.keepAlive") != on {UserDefaults.standard.set(on, forKey:"pref.keepAlive")}
        refresh()
    }
    func locationMode(_ on:Bool) {
        requested = on; positionEnabled = on
        if on && location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        refresh()
    }
    func activate(_ active:Bool) {
        guard active != foreground else {return}
        foreground = active
        foregroundNow = active
        KeepAlive.shared.foregroundChanged(active)
        if !active {
            if work {KeepAlive.shared.extendOnBackground()}
            if !GGUFEngine.shared.busy { GGUFEngine.shared.unload() }
            PythonRunner.shared.releaseIfIdle()
        }
        refresh()
    }
    /// 内存警告 / 过热时的释放策略：只让出可再生的内存，绝不删除用户数据。
    /// · 内存警告或过热：先停掉本地生成并释放模型 + KV（最大且可重载），再截断 Alpine 转录缓存，
    ///   空闲的 Python 运行器一并让出；
    /// · 较热：只裁界面缓存；本地生成正在跑就不打断（下一次会按降档预算重新加载），空闲时才释放。
    private func relieve(_ memoryWarning: Bool) {
        if memoryWarning { memoryPressure = true }
        if memoryWarning || thermal == .critical {
            GGUFEngine.shared.releaseMemory()
            AlpineSession.shared.releaseMemory()
            PythonRunner.shared.releaseIfIdle()
            lastRelief = memoryWarning ? "内存警告：已释放本地模型与缓存，未删除任何用户数据"
                                       : "过热（critical）：已暂停高负载并释放本地模型"
            lastReliefAt = Date()
            return
        }
        if thermal == .serious {
            AlpineSession.shared.releaseMemory()
            if !GGUFEngine.shared.busy { GGUFEngine.shared.releaseMemory() }
            PythonRunner.shared.releaseIfIdle()
            lastRelief = "较热（serious）：已降载，生成任务不打断"
            lastReliefAt = Date()
        }
    }
    func refresh() {
        // 保护只在有 Lumo 自己的任务在跑、且系统没有过热/内存告急时工作；任务结束立即停止。
        let allowed = work && thermal != .critical && !memoryPressure && !lowPower
        if allowed && audioEnabled { KeepAlive.shared.start() }
        else if KeepAlive.shared.wantsRunning || KeepAlive.shared.running { KeepAlive.shared.stop() }
        if !work {KeepAlive.shared.endBackgroundTask()}
        let auth = location.authorizationStatus
        let canUse = auth == .authorizedWhenInUse || auth == .authorizedAlways
        if allowed && requested && canUse && (foreground || locationRunning) {
            if !locationRunning {
                location.activityType = .other
                location.allowsBackgroundLocationUpdates = true
                location.startUpdatingLocation(); locationRunning = true
            }
            note = "已请求低精度更新 · 不保存坐标"
        } else {
            if locationRunning { location.stopUpdatingLocation(); location.allowsBackgroundLocationUpdates = false; locationRunning = false }
            if !requested { note = "定位已关闭" }
            else if auth == .denied || auth == .restricted { note = "未获得定位权限，可在系统设置中更改" }
            else if !canUse { note = "等待定位授权" }
            else if memoryPressure { note = "内存告急 · 已停止定位，待内存恢复后重新按需请求" }
            else { note = work ? "等待前台启动或设备降温" : "待机 · 有任务时才请求定位" }
        }
    }

    /// 内存警告解除（下一次任务或前台恢复时调用）：重新按任务评估，而不是一直停着。
    func clearMemoryPressure() {
        memoryPressure = false
        refresh()
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { refresh() }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { /* No coordinates stored. */ }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        note = "定位服务未就绪：" + error.localizedDescription
        location.stopUpdatingLocation(); locationRunning = false
    }
    func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        locationRunning = false; note = "iOS 已暂停定位"
    }
    var state: String {
        if thermal == .critical { return "高温暂停" }
        if memoryPressure { return "内存告急 · 已降载" }
        if lowPower {return "低电量模式 · 暂停保护"}
        if audioRunning && locationRunning { return "音频 + 定位" }
        if audioRunning { return "音频运行中" }
        if locationRunning { return "低精度定位中" }
        return work ? "任务中 · 未开启保护" : ((audioEnabled || positionEnabled) ? "待机" : "未开启")
    }

    var thermalText: String {
        switch thermal {
        case .nominal: return "正常"
        case .fair: return "温热"
        case .serious: return "较热 · 降载"
        case .critical: return "过热 · 已暂停高负载功能"
        @unknown default: return "未知"
        }
    }

    var taskText: String { work ? "进行中" : "空闲" }
}
