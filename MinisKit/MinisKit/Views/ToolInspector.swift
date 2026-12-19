import SwiftUI

@MainActor
struct ToolInspector: View {
    let spec: ToolSpec
    @AppStorage("pref.permLevel") private var level = 1
    @State private var fields: [String: String] = [:]
    @State private var output: String?
    @State private var running = false
    @State private var confirm = false
    @State private var copied = false
    @State private var promptCopied = false
    @AppStorage("tools.pinned") private var pins = ""
    private var pinned: Bool { pins.split(separator: ",").contains(Substring(spec.name)) }
    private var examples: [String: String] { ToolGuide.example(spec.name) }

    private var needed: Int { ToolAccess.minimum(spec.name, fields) }
    private var keys: [String] {
        let required = Set(spec.required)
        return required.sorted() + spec.parameters.keys.filter { !required.contains($0) }.sorted()
    }
    private var chatOnly: Bool { ["ask_user", "install_app", "share_file", "ai_say"].contains(spec.name) }

    var body: some View {
        Form {
            Section {
                Text(spec.name).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Text(spec.description).textSelection(.enabled)
                Label("最低权限：\(ToolAccess.labels[needed])", systemImage: "shield")
                    .foregroundStyle(needed > level ? Color.orange : Color.secondary)
            }
            Section("在对话里这样说") {
                Text(ToolGuide.prompt(spec)).font(.callout).textSelection(.enabled)
                Button { UIPasteboard.general.string = ToolGuide.prompt(spec); promptCopied = true } label: {
                    Label(promptCopied ? "已复制，回到对话粘贴" : "复制指令", systemImage: promptCopied ? "checkmark" : "doc.on.doc")
                }
                if spec.name == "ai_say" {
                    Text("它是发给你看的文字消息，不是语音；朗读请用 speak。请选标准或完全权限，工具轮数不能为 0。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !examples.isEmpty {
                    Button("填入示例参数", systemImage: "text.badge.plus") { fields = examples; output = nil }
                        .disabled(running)
                }
            }
            if !keys.isEmpty {
                Section("参数") {
                    ForEach(keys, id: \.self) { key in
                        field(key)
                    }
                }.disabled(running)
            }
            Section {
                if chatOnly {
                    Text("此工具需要对话中的系统弹窗或消息通道，请在对话里调用。")
                } else {
                    Button {
                        if needed > 0 || spec.name == "deepseek_balance" { confirm = true } else { run() }
                    } label: {
                        if running { ProgressView() } else { Label("运行工具", systemImage: "play.fill") }
                    }.disabled(running || needed > level)
                    if needed > level { Text("返回工具箱，点击右上角盾牌调整权限。").font(.footnote) }
                }
            }
            if let output {
                Section("结果") {
                    Text(output.isEmpty ? "（无文本返回）" : String(output.prefix(30000)))
                        .font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    if output.count > 30000 { Text("预览已截断，复制可获取完整内容。") }
                    Button(copied ? "已复制" : "复制结果") {
                        UIPasteboard.general.string = output
                        copied = true
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    var names = Set(pins.split(separator: ",").map(String.init))
                    if pinned { names.remove(spec.name) } else { names.insert(spec.name) }
                    pins = names.sorted().joined(separator: ",")
                } label: { Label(pinned ? "取消常用" : "加入常用", systemImage: pinned ? "star.fill" : "star") }
            }
        }
        .navigationTitle(ToolGuide.title(spec.name)).navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .confirmationDialog("确定执行 \(spec.name)？", isPresented: $confirm, titleVisibility: .visible) {
            Button("执行", role: spec.name == "fs_delete" ? .destructive : nil) { run() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(spec.name == "fs_delete" ? "删除后不可恢复：\(fields["path"] ?? "")" : "此操作将真实调用工具，可能修改数据、运行代码或访问网络。")
        }
    }

    private func field(_ key: String) -> some View {
        let schema = spec.parameters[key] as? [String: Any] ?? [:]
        let kind = schema["type"] as? String ?? "string"
        let binding = Binding<String>(get: { fields[key] ?? "" }, set: { fields[key] = $0 })
        let options = schema["enum"] as? [String] ?? (kind == "boolean" ? ["true", "false"] : [])
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(key).font(.system(.body, design: .monospaced))
                if spec.required.contains(key) { Text("必填").font(.caption).foregroundStyle(.orange) }
            }
            if let note = schema["description"] as? String { Text(note).font(.caption).foregroundStyle(.secondary) }
            if options.isEmpty {
                TextField(kind, text: binding, axis: .vertical).lineLimit(1...8)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } else {
                Picker(key, selection: binding) {
                    Text("未指定").tag("")
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }.labelsHidden()
            }
        }
    }

    private func run() {
        guard !running else { return }
        copied = false
        var args: [String: Any] = [:]
        for key in keys {
            let value = fields[key] ?? ""
            if value.isEmpty {
                if spec.required.contains(key) { output = "请填写 \(key)"; return }
                continue
            }
            let schema = spec.parameters[key] as? [String: Any]
            let kind = schema?["type"] as? String ?? "string"
            switch kind {
            case "integer": args[key] = Int(value)
            case "number": args[key] = Double(value)
            case "boolean": args[key] = Bool(value)
            case "object", "array":
                let json = try? JSONSerialization.jsonObject(with: Data(value.utf8))
                if kind == "object" { args[key] = json as? [String: Any] }
                else { args[key] = json as? [Any] }
            default: args[key] = value
            }
            if args[key] == nil { output = "\(key) 需要 \(kind) 类型"; return }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: args) else { output = "参数无法编码"; return }
        output = nil
        running = true
        Task {
            output = await ToolRunner.shared.run(name: spec.name, arguments: String(decoding: data, as: UTF8.self))
            running = false
        }
    }
}
