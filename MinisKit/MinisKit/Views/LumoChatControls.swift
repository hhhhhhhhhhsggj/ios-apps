import SwiftUI
import UIKit

@MainActor final class LumoSessionRules: ObservableObject {
    static let shared = LumoSessionRules()
    private let defaults=UserDefaults.standard
    func memory(_ id:UUID) -> Bool { !defaults.bool(forKey:"chat.noMemory."+id.uuidString) }
    func setMemory(_ value:Bool, id:UUID) {
        objectWillChange.send();defaults.set(!value,forKey:"chat.noMemory."+id.uuidString)
    }
    func awake(_ id:UUID)->Bool { defaults.bool(forKey:"chat.awake."+id.uuidString) }
    func setAwake(_ value:Bool,id:UUID) {
        objectWillChange.send();defaults.set(value,forKey:"chat.awake."+id.uuidString)
    }
    func reading(_ id:UUID) ->Bool { defaults.bool(forKey:"chat.speech."+id.uuidString) }
    func setSpeech(_ value:Bool,id:UUID){
        objectWillChange.send();defaults.set(value,forKey:"chat.speech."+id.uuidString)
        if !value { Speech.shared.stop() }
    }
}

struct LumoTranscriptGroup:Identifiable {
    let id:UUID
    let index:Int
    var end:Int
    var toolCount:Int=0
    static func rows(_ list:[ChatMessage],limit:Int)->[Self] {
        let start=max(0,list.count-limit)
        var result=[Self]()
        for i in start..<list.count {
            let m=list[i]
            if m.role == .tool, let last=result.last, list[last.index].role == .assistant,
               let call=m.toolCallID, list[last.index].toolCalls.contains(where:{$0.id==call}) {
                result[result.count-1].end=i
                result[result.count-1].toolCount+=1
            } else { result.append(Self(id:m.id,index:i,end:i)) }
        }
        return result
    }
}

@MainActor struct LumoMessageSearch: View {
    var messages:[ChatMessage]
    var select:(UUID)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var query=""
    @State private var hits=[ChatMessage]()
    @State private var searching=false
    var body:some View {
        NavigationStack {
            List(hits) { item in
                Button { select(item.id);dismiss() } label:{
                    VStack(alignment:.leading,spacing:5){
                        Text(item.speaker ?? (item.role == .user ? "你" : item.toolName ?? "Lumo")).font(.caption).foregroundStyle(.secondary)
                        Text(verbatim:String(item.text.prefix(260))).lineLimit(3).foregroundStyle(.primary)
                    }
                }
            }.listStyle(.plain).navigationTitle("在会话中搜索").navigationBarTitleDisplayMode(.inline)
            .searchable(text:$query,prompt:"搜索文字或发言人")
            .toolbar{ToolbarItem(placement:.cancellationAction){Button("关闭"){dismiss()}}}
            .overlay { if searching {ProgressView()} else if hits.isEmpty {Text(query.isEmpty ? "输入想查找的文字" : "未找到匹配消息").foregroundStyle(.secondary)} }
            .task(id:query){
                let k=query.trimmingCharacters(in:.whitespacesAndNewlines),items=messages
                guard !k.isEmpty else {hits=[];searching=false;return}
                searching=true
                do {try await Task.sleep(for:.milliseconds(170))}catch{return}
                let task=Task.detached(priority:.userInitiated){
                    items.reversed().filter { !Task.isCancelled && ($0.text.localizedCaseInsensitiveContains(k) || ($0.speaker ?? "").localizedCaseInsensitiveContains(k)) }
                }
                let next=await withTaskCancellationHandler(operation:{await task.value},onCancel:{task.cancel()})
                guard !Task.isCancelled else {return};hits=next;searching=false
            }
        }
    }
}

struct LumoActionPanel<Content:View>:View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let content:()->Content
    var body:some View {
        NavigationStack { content().toolbar { ToolbarItem(placement:.confirmationAction){ Button("完成"){dismiss()} } } }
    }
}

@MainActor struct LumoRunningChildren:View {
    @ObservedObject var pool=SubAgentPool.shared
    @EnvironmentObject var st:AppState
    @State private var list=false
    var body:some View {
        if let key=st.checkpoint?.runKey, let task=pool.tasks.first(where: { $0.parentRun==key && ($0.state == .running || $0.state == .queued) }) {
            HStack(spacing:10){
                ProgressView().tint(.indigo)
                Button {list=true} label:{
                    VStack(alignment:.leading,spacing:3){
                        Text(task.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        HStack(spacing:4) {Text(task.toolAudit.last?.name ?? task.state.rawValue); Text(task.startedAt,style:.timer).monospacedDigit()}.font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.buttonStyle(.plain)
                Button {pool.cancel(task.id)} label:{Image(systemName:"stop.circle.fill").foregroundStyle(.red).font(.title2).frame(width:44,height:44)}.accessibilityLabel("停止子任务")
            }.padding(.horizontal,12).padding(.vertical,5).background(Color.indigo.opacity(0.07),in:RoundedRectangle(cornerRadius:15)).padding(.horizontal,14)
            .sheet(isPresented:$list) {LumoActionPanel {SubAgentList()}}
        }
    }
}

struct LumoReceiptGroup:View {
    let messages:[ChatMessage]
    @Binding var expanded:Bool
    var body:some View {
        let total=messages.reduce(0){$0+($1.elapsedMS ?? 0)}
        let failed=messages.contains{ToolFailure.looksFailed(String($0.text.prefix(600)))}
        VStack(alignment:.leading,spacing:6) {
            Button { expanded.toggle() } label:{
                HStack(spacing:6){
                    Image(systemName:expanded ? "chevron.down":"chevron.right").font(.caption2)
                    Text("已返回 \(messages.count) 个工具结果")
                    if total>0 {Text(String(format:"· %.1f 秒",Double(total)/1000)).monospacedDigit()}
                    if failed {Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange)}
                }.font(.subheadline).foregroundStyle(.secondary).frame(maxWidth:.infinity,minHeight:36,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded { ForEach(messages) { value in ToolReceipt(message:value).id(value.id) } }
        }
    }
}

@MainActor struct LumoChatMemoryView: View {
    @ObservedObject var rules=LumoSessionRules.shared
    let id:UUID
    var body:some View {
        Form {
            Section {
                Toggle("允许本会话使用记忆工具",isOn:Binding(get:{rules.memory(id)},set:{rules.setMemory($0,id:id)}))
            } footer:{Text("关闭会禁止本会话后续的 memory_get 和 memory_write；不删除已有记忆，也不抹掉已经进入历史的内容。")}
            NavigationLink("管理全局记忆与日志") {MemoryPanel()}
        }.navigationTitle("会话中的记忆")
    }
}

enum LumoTranscriptExport {
    static func write(_ rows:[ChatMessage],title:String) throws -> URL {
        let visible=rows.filter{($0.role == .assistant || $0.role == .user) && !$0.text.isEmpty && $0.localOrigin == nil}
        guard !visible.isEmpty else {throw CocoaError(.fileReadCorruptFile)}
        let out=FileManager.default.temporaryDirectory.appendingPathComponent("Lumo-\(UUID().uuidString).md")
        var body="# \(title)\n\n"
        for row in visible {
            body += "**" + (row.role == .user ? "你" : row.speaker ?? "Lumo") + "**\n\n" + row.text + "\n\n"
        }
        try body.write(to:out,atomically:true,encoding:.utf8); return out
    }
}
