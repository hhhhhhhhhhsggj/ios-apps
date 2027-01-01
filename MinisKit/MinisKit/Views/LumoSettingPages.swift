import SwiftUI
import UIKit

struct LumoToolSettings:View {
    @State private var disabled = LumoToolToggles.disabled
    @State private var specs:[ToolSpec]=[]
    @State private var query=""
    var body:some View {
        List {
            Section {
                NavigationLink("工具说明与手动测试"){ToolCatalogView()}
                Picker("执行权限",selection:Binding(get:{level},set:{level=$0})) {
                    ForEach(ToolAccess.labels.indices,id:\.self){i in Text(ToolAccess.labels[i]).tag(i)}
                }
            } footer:{Text("关闭会阻止新调用。打开不代表获得设备系统权限，运行前仍会校验。")}
            Section("工具") {
                ForEach(specs.filter{query.isEmpty || ToolGuide.title($0.name).localizedCaseInsensitiveContains(query) || $0.name.localizedCaseInsensitiveContains(query)},id:\.name){ tool in
                    Toggle(isOn:Binding(get:{!disabled.contains(tool.name)},set:{v in
                        if v {disabled.remove(tool.name)} else {disabled.insert(tool.name)}
                        UserDefaults.standard.set(Array(disabled).sorted(),forKey:LumoToolToggles.key)
                    })) {
                        VStack(alignment:.leading) {
                            Text(ToolGuide.title(tool.name))
                            Text(tool.name+" · "+ToolAccess.labels[ToolAccess.minimum(tool.name)]).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.navigationTitle("可用工具").searchable(text:$query,prompt:"工具名称或标识").task { specs=ToolRunner.specs }
    }
    @AppStorage("pref.permLevel") private var level=1
}

@MainActor struct LumoLogPage:View {
    @ObservedObject private var audit=LumoAudit.shared
    @State private var ask=false
    var body:some View {
        List {
            Section{NavigationLink("流畅度诊断"){LumoMetricsView()}}
            Section("本次运行 · 对话工具调用") {
                if audit.entries.isEmpty {Text("暂无调用记录").foregroundStyle(.secondary)}
                ForEach(audit.entries){ entry in
                    HStack {
                        Image(systemName:entry.success ? "checkmark.circle":"exclamationmark.circle").foregroundStyle(entry.success ? Color.green:Color.orange)
                        VStack(alignment:.leading){Text(ToolGuide.title(entry.tool));Text(entry.time,style:.time).font(.caption).foregroundStyle(.secondary)}
                        Spacer(); Text("\(entry.ms) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            Section { Button("清空记录",role:.destructive){ask=true}.disabled(audit.entries.isEmpty) } footer:{ Text("仅在内存保留最近 200 项，不记录提示词、参数或返回正文。") }
        }.navigationTitle("日志").confirmationDialog("确认清空本次记录？",isPresented:$ask,titleVisibility:.visible){Button("清空",role:.destructive){audit.clear()}}
    }
}

@MainActor struct LumoLockSettings:View {
    @ObservedObject private var lock=LumoShield.shared
    var body:some View {
        Form {
            Section {
                Toggle("使用 Face ID 或系统密码",isOn:Binding(get:{lock.enabled},set:{lock.request($0)})).disabled(lock.verifying)
                if lock.verifying {ProgressView()}
                if !lock.hint.isEmpty {Text(lock.hint).foregroundStyle(.secondary)}
            } footer:{Text("启动或退到后台后重新打开需要设备验证。只保护应用界面，不代替文件加密，不停止已授权的本机服务。")}
        }.navigationTitle("Face ID 保护")
    }
}

@MainActor struct LumoLockCover:View {
    @ObservedObject var lock=LumoShield.shared
    var body:some View {
        ZStack {
            Color(uiColor:.systemBackground).ignoresSafeArea()
            VStack(spacing:18){
                Image(systemName:"lock.fill").font(.largeTitle)
                Text("Lumo 已锁定").font(.title3.bold())
                if lock.verifying {ProgressView()}
                else {Button("验证并解锁",systemImage:"faceid"){ lock.request() }.buttonStyle(.borderedProminent)}
                if !lock.hint.isEmpty {Text(lock.hint).font(.footnote).foregroundStyle(.secondary)}
            }
        }.interactiveDismissDisabled()
    }
}

struct LumoSoulView:View {
    @AppStorage("assistant.soul.text") private var text=""
    @AppStorage("assistant.soul.name") private var name="Lumo"
    var body:some View {
        Form {
            Section("助手名称") {TextField("Lumo",text:$name).onChange(of:name){_,v in if v.count>24{name=String(v.prefix(24))}}}
            Section {TextEditor(text:$text).frame(minHeight:180)} header: {Text("风格与协作偏好")} footer:{Text("自动保存，下一次主对话生效。前 4000 字会发给当前模型，请不要在这里保存密钥。")}
            Section("角色预设") { ForEach(PersonaStore.shared.list){ role in Button(role.name){text=role.prompt} } }
        }.navigationTitle("灵魂")
    }
}

@MainActor struct LumoTeamView:View {
    @EnvironmentObject var st:AppState
    @ObservedObject private var store=LumoTeams.shared
    @State private var selected=[UUID]()
    @State private var name=""
    @State private var editing: UUID?
    @State private var message=""
    var body:some View {
        Form {
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            Section {
                ForEach(store.groups){team in
                    VStack(alignment:.leading,spacing:8){
                        Text(team.name).font(.headline)
                        Text(team.members.compactMap {id in st.providers.first{$0.id==id}?.name}.joined(separator:" → ")).font(.caption).foregroundStyle(.secondary)
                        HStack{
                            Button("切换到下一项") {
                                let p=store.next(team,state:st);message=p.map{"当前服务商："+$0.name} ?? "没有可用成员或任务仍在运行"
                            }.disabled(st.isRunningContext || st.isCodeConversation)
                            Spacer()
                            Button("编辑"){name=team.name;selected=team.members;editing=team.id}
                        }.buttonStyle(.borderless)
                    }
                }.onDelete { indices in store.groups.remove(atOffsets:indices) }
            } header:{Text("模型分组")} footer: {Text("按你勾选的顺序手动轮换，每项使用该服务商所选模型。不会在失败后把会话自动转发给另一家。")}
            Section(editing == nil ? "新建分组":"编辑分组") {
                TextField("组名",text:$name)
                ForEach(st.providers) {p in
                    Button {
                        if selected.contains(p.id) {selected.removeAll{$0==p.id}} else {selected.append(p.id)}
                    } label:{HStack{Text(p.name+" · "+p.model).foregroundStyle(.primary);Spacer();if let i=selected.firstIndex(of:p.id){Text(String(i+1)).foregroundStyle(.blue)}}}
                }
                if st.providers.isEmpty {NavigationLink("先添加 AI 服务商") {SettingsView()}}
                Button("保存分组") {
                    let group=LumoModelTeam(id:editing ?? UUID(),name:name.trimmingCharacters(in:.whitespaces),members:selected)
                    if let i=store.groups.firstIndex(where:{$0.id==group.id}) {store.groups[i]=group}else{store.groups.append(group)}
                    message="已保存「"+group.name+"」";name="";selected=[];editing=nil
                }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || selected.isEmpty)
            }
        }.navigationTitle("模型分组")
    }
}

struct LumoVariableView:View {
    @EnvironmentObject var st:AppState
    @State private var names=LumoVariable.names
    @State private var key=""
    @State private var secret=""
    @State private var status=""
    @State private var drop=""
    @State private var replace=false
    @State private var bindings=[UUID:String]()
    var body:some View {
        Form {
            Section {
                TextField("变量名，例如 MODEL_API_KEY",text:$key).autocorrectionDisabled().textInputAutocapitalization(.characters)
                SecureField("值（保存后不可回显）",text:$secret)
                Button("保存到钥匙串"){if names.contains(key) {replace=true}else{save()}}.disabled(!LumoVariable.valid(key) || secret.isEmpty || st.isRunningContext)
                if !status.isEmpty { Text(status).font(.footnote) }
            } header: {Text("新建或更新")} footer:{Text("仅作模型密钥引用，不会注入 Linux 环境、记录到日志或发送给模型正文。请勿选择不可信的 API 地址。")}
            Section("已保存的变量") {
                ForEach(names,id:\.self){ item in HStack{Text(item);Spacer();Button("删除",role:.destructive){drop=item}.disabled(st.isRunningContext)} }
            }
            Section("服务商密钥引用") {
                ForEach(st.providers.filter{$0.kind != .localGGUF}){ provider in
                    Picker(provider.name,selection:Binding(get:{bindings[provider.id] ?? ""},set:{value in
                        bindings[provider.id]=value; UserDefaults.standard.set(value,forKey:"lumo.binding."+provider.id.uuidString);status="已更新密钥引用"
                    })) {
                        Text("原有配置").tag("")
                        ForEach(names,id:\.self){Text($0).tag($0)}
                        if let old=bindings[provider.id],!old.isEmpty,!names.contains(old){Text("已失效 · "+old).tag(old)}
                    }.disabled(st.isRunningContext)
                }
            }
        }.navigationTitle("环境变量").onAppear{for p in st.providers { bindings[p.id]=UserDefaults.standard.string(forKey:"lumo.binding."+p.id.uuidString) ?? "" }}
        .confirmationDialog("替换这个变量的值？",isPresented:$replace,titleVisibility:.visible){Button("替换",role:.destructive){save()}}
        .alert("删除变量？",isPresented:Binding(get:{!drop.isEmpty},set:{if !$0{drop=""}})){
            Button("取消",role:.cancel){}
            Button("删除",role:.destructive){status=LumoVariable.drop(drop) ? "已删除，引用它的配置需重新选择":"删除失败";names=LumoVariable.names;drop=""}
        }
    }
    private func save(){
        guard !st.isRunningContext else {return}
        if LumoVariable.save(key,secret) {names=LumoVariable.names;key="";secret="";status="已保存"} else {status="保存失败：请检查名称、值长度或钥匙串访问权限"}
    }
}
