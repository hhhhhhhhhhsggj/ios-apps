import SwiftUI

@MainActor
struct UsageView: View {
    @ObservedObject private var stats = TokenStats.shared

    private func fmt(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000)
        : n >= 1_000 ? String(format: "%.1fk", Double(n) / 1_000)
        : "\(n)"
    }

    var body: some View {
        List {
            NavigationLink { RunLedgerView() } label: { Label("预算与路由", systemImage: "chart.bar") }
            Section("总计") {
                row("输入", fmt(stats.total.prompt))
                row("输出", fmt(stats.total.completion))
                row("缓存命中", fmt(stats.total.cached))
                HStack {
                    Text("命中率")
                    Spacer()
                    Text(String(format: "%.0f%%", stats.cacheRate * 100))
                        .foregroundStyle(.secondary)
                }
            }

            Section("今天") {
                row("输入", fmt(stats.today.prompt))
                row("输出", fmt(stats.today.completion))
                row("请求", "\(stats.entries.filter { Calendar.current.isDateInToday($0.date) }.count) 次")
            }

            Section {
                let byModel = stats.byModel()
                if byModel.isEmpty {
                    Text("还没有记录").foregroundStyle(.secondary)
                }
                ForEach(byModel.map { ModelUsageRow(name: $0.0, usage: $0.1) }) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.name).font(.system(size: 13, weight: .medium))
                        HStack(spacing: 10) {
                            Text("入 \(fmt(r.usage.prompt))")
                            Text("出 \(fmt(r.usage.completion))")
                            if r.usage.cached > 0 {
                                Text("缓存 \(fmt(r.usage.cached))")
                            }
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("按模型")
            }

            Section {
                Button(role: .destructive) {
                    stats.clear()
                } label: {
                    Label("清空统计", systemImage: "trash")
                }
            } footer: {
                Text("只记录 token 数量，不保存对话内容。")
            }
        }
        .navigationTitle("用量统计")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
            Spacer()
            Text(v)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}


/// 按模型汇总的一行
struct ModelUsageRow: Identifiable {
    var id: String { name }
    let name: String
    let usage: Usage
}
