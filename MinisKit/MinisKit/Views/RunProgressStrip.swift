import SwiftUI

@MainActor struct RunProgressStrip: View {
    @EnvironmentObject private var st: AppState
    @ObservedObject private var pool = SubAgentPool.shared
    @ObservedObject private var engine = ChatEngine.shared
    @State private var expanded = false
    var body: some View {
        if let p = st.checkpoint {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 9) {
                    Image(systemName: p.isPaused ? "pause.circle.fill" : "waveform.path.ecg").foregroundStyle(p.isPaused ? Color.orange : Color.indigo)
                    Button { expanded.toggle() } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.isPaused ? (p.phase == "failed" ? "上次请求失败 · 进度已保留" : "已暂停 · 进度已保留") : (st.statusText.isEmpty ? "正在准备" : st.statusText)).font(.subheadline.weight(.medium)).lineLimit(1)
                            HStack(spacing: 6) {
                                Text("已返回 \(p.completed) 步")
                                if p.isPaused { Text(Self.duration(p.elapsed)) }
                                else { TimelineView(.periodic(from: .now, by: 1)) { t in
                                    Text(Self.duration(p.elapsed + t.date.timeIntervalSince(p.started)))
                                } }
                                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                    if p.isPaused {
                        Button("继续") { engine.resume(st) }.buttonStyle(.borderedProminent).disabled(st.isRunningContext)
                    } else {
                        Button { engine.stop(st) } label: { Image(systemName: "stop.circle.fill").font(.title2).foregroundStyle(.red) }.accessibilityLabel("停止并保留进度")
                    }
                }
                if !p.uncertain.isEmpty {
                    Text("结果待核实：" + p.uncertain.joined(separator: "、") + "。恢复时不会自动重放这些调用。")
                        .font(.caption).foregroundStyle(.orange).lineLimit(expanded ? nil : 2)
                }
                if expanded {
                    if !p.last.isEmpty { Text("上一步：" + p.last) }
                    ForEach(p.pending.indices, id: \.self) { i in Text("执行中 · " + ToolGuide.title(p.pending[i])) }
                    ForEach(pool.tasks.filter { $0.state == .running || $0.state == .queued }.prefix(4)) { child in
                        Text("子任务 · \(child.title) · \(child.state.rawValue)").lineLimit(1)
                    }
                    if p.isPaused { Button("结束此任务，保留对话") { st.savePoint(nil) } }
                }
            }.font(.footnote).padding(12).background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16)).padding(.horizontal, 12).padding(.vertical, 4)
        }
    }
    private static func duration(_ t: Double) -> String {
        let s = max(0, Int(t)); return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
