import SwiftUI
import UIKit

private struct LocalChoice: Identifiable {
    let id = UUID()
    let url: URL
}
@MainActor struct LocalModelHub: View {
    @State private var model: LocalChoice?
    var body: some View {
        LocalModelMarket { url in model = LocalChoice(url:url) }
            .sheet(item:$model) { item in
                LocalPromptView(url:item.url)
            }
    }
}

@MainActor private struct LocalPromptView: View {
    let url: URL
    @ObservedObject private var engine = GGUFEngine.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lumo.eco") private var eco = true
    @State private var prompt = ""
    @State private var question = ""
    @State private var output = ""
    @State private var note = "尚未运行 · 仅在本机处理"
    @State private var failure = ""
    @State private var stopping = false
    @State private var working = false
    @State private var ticks = 0
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                VStack(alignment:.leading,spacing:5) {
                    Text(url.lastPathComponent).font(.subheadline.monospaced()).lineLimit(2)
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }.padding(14).frame(maxWidth:.infinity,alignment:.leading).background(Color(uiColor:.secondarySystemBackground))
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment:.leading,spacing:16) {
                            if question.isEmpty {
                                Label("本地模型测试", systemImage:"lock.shield").font(.headline)
                                Text("每次单独提问。不调用云端、工具或记忆。首次载入可能需要一段时间，导入的模型仍须兼容当前 llama.cpp。")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(question).font(.headline)
                                Text(verbatim:output).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                            }
                            if !failure.isEmpty { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
                            Color.clear.frame(height:1).id("tail")
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
                    }.onChange(of:ticks) { _,_ in proxy.scrollTo("tail",anchor:.bottom) }
                     .scrollDismissesKeyboard(.interactively)
                }
                Divider()
                HStack {
                    TextField("输入本地问题",text:$prompt,axis:.vertical).lineLimit(1...5).focused($focused)
                    if working { Button(stopping ? "正在停止" : "停止",role:.destructive) { stopping=true; engine.stop() }.disabled(stopping) }
                    else { Button("生成") { generate() }.disabled(prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || engine.busy) }
                }.padding(14)
            }.navigationTitle("离线推理").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) { Button("返回") { dismiss() } }
                ToolbarItem(placement:.topBarTrailing) { Button("复制") { UIPasteboard.general.string = output }.disabled(output.isEmpty) }
            }.onDisappear { engine.unload() }
        }
    }
    private func generate() {
        guard !working && !engine.busy else { return }
        let info = ProcessInfo.processInfo
        if info.thermalState == .critical { failure="设备温度过高，请降温后再试。"; return }
        if LocalModelStore.shared.isImporting { failure="正在导入模型，请等待复制校验结束。"; return }
        let bytes = LocalModelKit.fileSize(url) ?? 0
        let physical = Double(info.physicalMemory)
        guard Double(bytes) < physical * 0.50 else { failure = "模型文件超过本机物理内存一半，请先试较小的量化版本。"; return }
        var budget = GGUFBudget.adaptive()
        if eco || info.isLowPowerModeEnabled { budget.threads = min(2,budget.threads); budget.maxContextTokens = min(1536,budget.maxContextTokens) }
        if info.thermalState == .serious { budget.threads = 1; budget.maxContextTokens = 768; budget.maxNewTokens = 96 }
        if budget != engine.budget { engine.unload(); engine.budget = budget }
        let query = prompt
        focused=false; question=query; prompt=""; output=""; failure=""; working=true; stopping=false
        note="正在载入 · \(budget.threads) 线程 · \(budget.maxContextTokens) 上下文上限"
        Task { @MainActor in
            let began = Date()
            var collected = "", last = Date.distantPast
            defer { working=false; ticks += 1 }
            do {
                let answer = try await engine.generate(model:url,prompt:query) { chunk in
                    collected += chunk
                    if Date().timeIntervalSince(last) >= 0.10 {
                        last=Date(); output=collected; ticks += 1
                        note="正在本机生成 · \(Int(last.timeIntervalSince(began))) 秒"
                    }
                }
                output = answer
                note = (stopping ? "已停止" : "生成结束") + " · " + String(format:"%.1f 秒",Date().timeIntervalSince(began))
                if !stopping && answer.isEmpty { failure="模型未输出文本，请检查模板或更换模型。" }
            } catch { output=collected; failure=error.localizedDescription; note="本地推理失败 · 未转发到云端" }
        }
    }
}
