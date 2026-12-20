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
    @Published private(set) var positionEnabled = false
    @Published private(set) var audioEnabled = UserDefaults.standard.bool(forKey: "pref.keepAlive")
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
                if self.thermal == .critical || event.name == UIApplication.didReceiveMemoryWarningNotification {
                    GGUFEngine.shared.unload(); PythonRunner.shared.releaseIfIdle()
                }
                self.refresh()
            }.store(in:&watches)
        }
        Publishers.CombineLatest4(AppState.shared.$busy, AlpineSession.shared.$busy, GGUFEngine.shared.$busy, PythonSession.shared.$phase)
            .map { $0.0 || $0.1 || $0.2 || $0.3.isBusy }.removeDuplicates().receive(on:RunLoop.main)
            .sink { [weak self] busy in self?.work = busy; self?.refresh() }.store(in:&watches)
        refresh()
    }
    func audio(_ on:Bool) {
        audioEnabled = on
        UserDefaults.standard.set(on, forKey:"pref.keepAlive")
        refresh()
    }
    func locationMode(_ on:Bool) {
        requested = on; positionEnabled = on
        if on && location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        refresh()
    }
    func activate(_ active:Bool) {
        foreground = active
        if active { KeepAlive.shared.endBackgroundTask() }
        else {
            if !GGUFEngine.shared.busy { GGUFEngine.shared.unload() }
            PythonRunner.shared.releaseIfIdle()
        }
        refresh()
    }
    func refresh() {
        let allowed = work && thermal != .critical
        if allowed && audioEnabled { KeepAlive.shared.start() } else if KeepAlive.shared.running { KeepAlive.shared.stop() }
        audioRunning = KeepAlive.shared.running
        let auth = location.authorizationStatus
        let canUse = auth == .authorizedWhenInUse || auth == .authorizedAlways
        if allowed && requested && canUse && (foreground || locationRunning) {
            if !locationRunning {
                location.allowsBackgroundLocationUpdates = true
                location.startUpdatingLocation(); locationRunning = true
            }
            note = "已请求低精度更新 · 不保存坐标"
        } else {
            if locationRunning { location.stopUpdatingLocation(); location.allowsBackgroundLocationUpdates = false; locationRunning = false }
            if !requested { note = "定位已关闭" }
            else if auth == .denied || auth == .restricted { note = "未获得定位权限，可在系统设置中更改" }
            else if !canUse { note = "等待定位授权" }
            else { note = work ? "等待前台启动或设备降温" : "待机 · 有任务时才请求定位" }
        }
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
        if audioRunning && locationRunning { return "音频 + 定位" }
        if audioRunning { return "音频运行中" }
        if locationRunning { return "低精度定位中" }
        return (audioEnabled || positionEnabled) ? "待机" : "未开启"
    }
}
