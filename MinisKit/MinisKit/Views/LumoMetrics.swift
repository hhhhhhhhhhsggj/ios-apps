import SwiftUI
import UIKit
import QuartzCore

/// Diagnostic display-link cadence, not GPU presentation or OS process launch.
/// No message content, URLs, identities or telemetry leave this process.
@MainActor final class LumoMetrics: NSObject, ObservableObject {
    static let shared = LumoMetrics()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var count = 0
    private var dropped = 0
    private var seconds: Double = 0
    private var taps: [TimeInterval] = []
    private var screens: [String: [TimeInterval]] = [:]
    private var pending: [(String,CFTimeInterval)] = []
    private var foreground = true
    private(set) var enabled = UserDefaults.standard.bool(forKey:"diagnostics.ui.enabled")
    private override init() { super.init() }
    func enable(_ value:Bool) {
        enabled = value
        UserDefaults.standard.set(value,forKey:"diagnostics.ui.enabled")
        activate(UIApplication.shared.applicationState == .active)
    }
    func activate(_ active:Bool) {
        foreground = active
        link?.invalidate(); link = nil; last = 0; pending.removeAll()
        guard enabled && active else { return }
        let next = CADisplayLink(target:self,selector:#selector(tick(_:)))
        next.add(to:.main,forMode:.common); link = next
    }
    func tap() { start("tap") }
    func start(_ label:String) {
        guard enabled,foreground,pending.count < 24 else { return }
        pending.append((label,CACurrentMediaTime()))
    }
    @objc private func tick(_ sender:CADisplayLink) {
        let time = sender.timestamp
        if last > 0 {
            let delta = time-last
            if delta > 0 {
                seconds += delta; count += 1
                if delta > max(0.001, sender.targetTimestamp-time)*1.5 { dropped += 1 }
            }
        }
        last = time
        if pending.isEmpty { return }
        let now = CACurrentMediaTime()
        for (name,begin) in pending {
            let ms = (now-begin)*1000
            if name == "tap" { taps = Array((taps+[ms]).suffix(200)) }
            else { screens[name] = Array(((screens[name] ?? [])+[ms]).suffix(60)) }
        }
        pending.removeAll(keepingCapacity:true)
    }
    func clear() { count = 0; dropped = 0; seconds = 0; taps = []; screens = [:]; pending = []; last = 0 }
    func report() -> String {
        func stats(_ source:[TimeInterval]) -> String {
            let list = source.sorted(); guard !list.isEmpty else { return "未采集" }
            let p95 = list[max(0,Int(ceil(Double(list.count)*0.95))-1)]
            return String(format:"%d 次 · 中位 %.1f ms · P95 %.1f ms", list.count,list[list.count/2],p95)
        }
        var lines = [count > 0 ? String(format:"显示回调 %.1f Hz · %d 帧间隔 · %d 次长帧",Double(count)/seconds,count,dropped) : "尚无显示采样", "点击 → 下次刷新：" + stats(taps)]
        lines += screens.keys.sorted().map { $0 + "：" + stats(screens[$0] ?? []) }
        return lines.joined(separator:"\n")
    }
}

@MainActor struct LumoMetricsView: View {
    @State private var on = LumoMetrics.shared.enabled
    @State private var report = ""
    var body: some View {
        Form {
            Section {
                Toggle("本机 UI 采样",isOn:$on).onChange(of:on) { _,v in LumoMetrics.shared.enable(v); refresh() }
                Text(report).font(.callout.monospacedDigit()).textSelection(.enabled)
                Button("刷新结果") { refresh() }
                ShareLink(item:report) { Label("分享报告",systemImage:"square.and.arrow.up") }
                Button("重新计数") { LumoMetrics.shared.clear(); refresh() }
            } footer: {
                Text("默认关闭，仅本次进程内计数。清零后返回聊天，滚动 15 秒，点开菜单和侧栏，再回来刷新。Hz 是前台显示回调频率，不是 GPU 实际帧率；页面为出现到下次刷新，非进程冷启动。长帧为超过目标间隔 1.5 倍。")
            }
        }.navigationTitle("流畅度诊断").onAppear { refresh() }
    }
    private func refresh() { report = LumoMetrics.shared.report() }
}
