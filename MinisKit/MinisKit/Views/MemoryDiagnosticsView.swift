import SwiftUI
import Foundation

@MainActor struct MemoryDiagnosticsView: View {
    @ObservedObject private var memory = MemoryDiagnostics.shared
    @ObservedObject private var engine = GGUFEngine.shared
    @AppStorage("lumo.eco") private var eco = true
    @State private var ctx = 2048.0
    @State private var output = 256.0
    @State private var threads = 2.0
    @State private var appliedNote = ""

    var body: some View {
        Form {
            Section("当前资源") {
                LabeledContent("物理内存", value: MemoryDiagnostics.format(memory.physicalBytes))
                LabeledContent("Lumo 进程占用", value: MemoryDiagnostics.format(memory.footprintBytes))
                if memory.residentBytes > 0 && memory.residentBytes != memory.footprintBytes {
                    LabeledContent("进程常驻", value: MemoryDiagnostics.format(memory.residentBytes))
                }
                LabeledContent("设备可用存储", value: MemoryDiagnostics.format(memory.freeBytes))
                LabeledContent("进程占用 / 物理内存", value: memory.pressure)
                LabeledContent("热状态", value: MemoryDiagnostics.thermalText(memory.thermal))
                LabeledContent("低电量模式", value: memory.lowPower ? "开 · 已降档" : "关")
                LabeledContent("系统内存警告", value: warningSummary)
                ForEach(memory.warnings, id: \.self) { warning in
                    Text(warning)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("立即刷新") { memory.refresh() }
            }

            Section("本地模型预算") {
                Toggle("节能优先", isOn: $eco)
                    .onChange(of: eco) { _, enabled in
                        if enabled {
                            ctx = min(ctx, 1536)
                            output = min(output, 256)
                            threads = min(threads, 2)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text("上下文：\(Int(ctx)) tokens")
                    Slider(value: $ctx, in: 512...8192, step: 256)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("最多输出：\(Int(output)) tokens")
                    Slider(value: $output, in: 64...1024, step: 64)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("计算线程：\(Int(threads))")
                    Slider(value: $threads, in: 1...4, step: 1)
                }
                Toggle("Metal 加速（有 GPU 才生效）", isOn: Binding(
                    get: { engine.budget.useMetal },
                    set: { engine.budget.useMetal = $0; appliedNote = "开关已记录，点「应用预算」后卸载重载生效" }
                ))
                Toggle("mmap 权重映射（文件页可回收）", isOn: Binding(
                    get: { engine.budget.useMmap },
                    set: { engine.budget.useMmap = $0; appliedNote = "开关已记录，点「应用预算」后卸载重载生效" }
                ))
                Toggle("量化 KV 缓存（Q8_0，约省一半 KV）", isOn: Binding(
                    get: { engine.budget.quantizedKVCache },
                    set: { engine.budget.quantizedKVCache = $0; appliedNote = "开关已记录，点「应用预算」后卸载重载生效" }
                ))
                Toggle("强制 Flash Attention", isOn: Binding(
                    get: { engine.budget.flashAttention },
                    set: { engine.budget.flashAttention = $0; appliedNote = "开关已记录，点「应用预算」后卸载重载生效" }
                ))
                Button("应用预算并重载") { applyBudget() }
                Button("恢复按设备自动预算") { restoreAdaptive() }
                if !appliedNote.isEmpty {
                    Text(appliedNote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text("上下文、线程、Metal、mmap 与 KV 缓存在打开会话时固化，改动后会先释放当前模型再按新预算加载。预算只能降低本地推理的资源峰值，不能突破 iOS 的 jetsam 上限。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("调试工具") {
                Button("释放本地模型与 KV") {
                    engine.releaseMemory()
                    appliedNote = "已请求释放；后台队列会在当前推理结束后关闭会话。"
                    memory.refresh()
                }
                Button("释放空闲 Python") {
                    PythonRunner.shared.releaseIfIdle()
                    memory.refresh()
                }
                Text("收到系统内存警告或设备过热时会自动释放本地模型与 KV（只让出可再生内存，不删用户文件），之后仍可重新加载；这里是进程占用读数，不是系统给应用的可申请内存。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("内存与性能")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { syncFromEngine() }
    }

    private var warningSummary: String {
        if memory.memoryWarningCount == 0 { return "本次启动未收到" }
        let time = memory.lastMemoryWarning?.formatted(date: .omitted, time: .standard) ?? "—"
        return "\(memory.memoryWarningCount) 次 · 最近 \(time)"
    }

    private func syncFromEngine() {
        ctx = Double(engine.budget.maxContextTokens)
        output = Double(engine.budget.maxNewTokens)
        threads = Double(max(1, engine.budget.threads))
    }

    private func applyBudget() {
        var next = engine.budget
        next.maxContextTokens = Int(ctx)
        next.maxNewTokens = Int(output)
        next.threads = Int(threads)
        engine.budget = next
        engine.unload()
        appliedNote = "已应用并卸载当前模型；下次生成会按新预算重新加载。"
        memory.refresh()
    }

    private func restoreAdaptive() {
        engine.budget = GGUFBudget.adaptive()
        engine.unload()
        syncFromEngine()
        appliedNote = "已恢复按设备内存 / 核心数 / 热状态自动收敛的预算。"
        memory.refresh()
    }
}
