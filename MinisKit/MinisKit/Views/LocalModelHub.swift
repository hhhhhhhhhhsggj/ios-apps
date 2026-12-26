import SwiftUI
import UIKit
import Combine

private struct LocalChoice: Identifiable {
    let id = UUID()
    let url: URL
}
@MainActor struct LocalModelHub: View {
    @State private var model: LocalChoice?
    @State private var showAPI = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        LocalModelMarket(open: { url in model = LocalChoice(url:url) }, useInChat: { entry in
            guard case .installed = entry.status else { return }
            let st = AppState.shared
            let provider: Provider
            if let existing = st.providers.first(where: { $0.kind == .localGGUF && $0.localModelID == entry.id }) {
                provider = existing
            } else {
                var created = Provider(kind: .localGGUF,
                                       name: "本地 · \(entry.title)",
                                       baseURL: "local://gguf",
                                       model: entry.title)
                created.localModelID = entry.id
                st.addProvider(created)
                provider = created
            }
            st.currentProviderID = provider.id
            // 同一份模型也作为子 Agent 的明确路由；随后可在「预算与路由」改回云模型。
            UserDefaults.standard.set(provider.id.uuidString, forKey: "lumo.routeChild")
            st.save()
            dismiss()
        })
            .toolbar {
                ToolbarItem(placement:.topBarTrailing) {
                    Button { showAPI = true } label: { Label("给其它 AI 使用",systemImage:"point.3.connected.trianglepath.dotted") }
                }
            }
            .sheet(isPresented:$showAPI) { LocalModelAPISheet() }
            .sheet(item:$model) { item in LocalPromptView(url:item.url) }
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
    @State private var releasedExternally = false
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
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                // 内存警告不强行阻止重试：释放可再生的模型/KV 并如实告知，之后可重新点「生成」。
                releasedExternally = true
                engine.releaseMemory()
                note = "收到系统内存警告：已停止生成并释放模型，可重新点「生成」。"
            }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                // 热状态变化时由引擎释放模型：critical 立即停止并释放；serious 若正在生成则等本次结束再释放。
                let state = ProcessInfo.processInfo.thermalState
                if state == .critical {
                    releasedExternally = true
                    engine.releaseMemory()
                    note = "设备过热：已释放本地模型，请降温后再试。"
                } else if state == .serious && !engine.busy {
                    engine.releaseMemory()
                    note = "设备较热：已释放本地模型，下次生成会自动降档。"
                }
            }
        }
    }
    private func generate() {
        guard !working && !engine.busy else { return }
        let info = ProcessInfo.processInfo
        if LocalModelStore.shared.isImporting { failure="正在导入模型，请等待复制校验结束。"; return }
        let query = prompt
        focused=false; question=query; prompt=""; output=""; failure=""; working=true; stopping=false; releasedExternally=false
        note="正在检查模型文件…"
        let target = url
        Task { @MainActor in
            let began = Date()
            // 文件属性检查放到主线程之外：目录偶发卡顿不该冻结界面。
            let bytes = await Task.detached(priority: .userInitiated) { LocalModelKit.fileSize(target) ?? 0 }.value
            let physical = Double(info.physicalMemory)
            if Double(bytes) >= physical * 0.50 {
                failure = "警告：模型文件约占物理内存一半以上，仍会继续尝试；若加载失败请换更小量化。"
            }
            var budget = GGUFBudget.adaptive()
            if eco || info.isLowPowerModeEnabled { budget.threads = min(2,budget.threads); budget.maxContextTokens = min(1536,budget.maxContextTokens) }
            if info.thermalState == .serious { budget.threads = 1; budget.maxContextTokens = 768; budget.maxNewTokens = 96 }
            if budget != engine.budget {
                // 上下文/线程/采样参数在打开会话时就固化进 session，预算变了必须先卸载再重载。
                engine.unload(); engine.budget = budget
            } else if let current = engine.loadedModel, current != target.path {
                // 切换模型：先释放旧模型，别让两个模型的权重与 KV 同时占着内存。
                engine.unload()
            }
            note="正在载入 · \(budget.threads) 线程 · \(budget.maxContextTokens) 上下文上限"
            var collected = "", last = Date.distantPast
            defer {
                working=false; ticks += 1
                // 高温期间不把模型留在内存里：生成一结束就释放，下次按降档预算重载。
                let state = ProcessInfo.processInfo.thermalState
                if state == .serious || state == .critical {
                    engine.releaseMemory()
                }
            }
            do {
                let answer = try await engine.generate(model:url,prompt:query) { chunk in
                    collected += chunk
                    // 50–100ms 节流：一次推理可能吐出上百个片段，界面每 80ms 才更新一次。
                    if Date().timeIntervalSince(last) >= 0.08 {
                        last=Date(); output=collected; ticks += 1
                        note="正在本机生成 · \(Int(last.timeIntervalSince(began))) 秒"
                    }
                }
                output = answer
                if releasedExternally {
                    note = "已释放模型 · " + String(format:"%.1f 秒",Date().timeIntervalSince(began))
                } else {
                    note = (stopping ? "已停止" : "生成结束") + " · " + String(format:"%.1f 秒",Date().timeIntervalSince(began))
                }
                if !stopping && !releasedExternally && answer.isEmpty { failure="模型未输出文本，请检查模板或更换模型。" }
            } catch { output=collected; failure=error.localizedDescription; note="本地推理失败 · 未转发到云端" }
        }
    }
}
