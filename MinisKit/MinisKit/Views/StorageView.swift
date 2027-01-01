import SwiftUI

@MainActor
struct StorageView: View {
    @EnvironmentObject var ai: AppState
    @EnvironmentObject var sideload: SideloadStore
    @ObservedObject private var plugins = PluginStore.shared
    @ObservedObject private var stats = TokenStats.shared

    @State private var sizes: [String: Int] = [:]
    @State private var confirmAll = false
    @State private var measuring = false
    @State private var measureTask: Task<Void,Never>?
    @State private var cleaning = false
    @State private var target: String?
    @State private var confirmSingle = false
    @State private var toast: String?

    private var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var items: [(id: String, name: String, path: URL?, detail: String)] {
        [
            ("work", "工作区文件", docs.appendingPathComponent("work"),
             "AI 生成的文件、脚本"),
            ("ipa", "导入的 IPA", docs.appendingPathComponent("ipa"),
             "侧载列表里的安装包"),
            ("signed", "签名产物", docs.appendingPathComponent("signed"),
             "签名后的临时包"),
            ("plugins", "插件", docs.appendingPathComponent("plugins"),
             "\(plugins.plugins.count) 个"),
            ("memory", "记忆", docs.appendingPathComponent("memory"),
             "GLOBAL.md 与日志"),
            ("icons", "缓存图标", docs.appendingPathComponent("icons"),
             "App 图标缓存")
        ]
    }

    var body: some View {
        Form {
            if ai.isRunningContext { Text("任务运行中，请先停止任务再清理。").foregroundStyle(.secondary) }
            Section {
                Button(role: .destructive) {
                    target="work";confirmSingle=true
                } label: {
                    Label("重置工作区", systemImage: "arrow.counterclockwise.circle")
                }
            } footer: {
                Text("删掉 work/ 里的全部文件并重建目录。工作区出现读不出的坏文件（os error 31）时用它。")
            }

            Section {
                ForEach(items, id: \.id) { item in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                            Text(item.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(sizeText(sizes[item.id] ?? 0))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Button("清理") {
                            target=item.id;confirmSingle=true
                        }
                        .font(.footnote)
                        .buttonStyle(.bordered)
                        .disabled((sizes[item.id] ?? 0) == 0)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                HStack {
                    Text("占用")
                    Spacer()
                    Text("共 \(sizeText(sizes.values.reduce(0, +)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                if let t = toast {
                    Text(t).foregroundStyle(.green)
                }
            }

            Section {
                Button(role: .destructive) {
                    confirmAll = true
                } label: {
                    Label("一键清理全部", systemImage: "trash.circle")
                }
            } footer: {
                Text("会删除工作区、导入的 IPA、插件、记忆和缓存。对话记录和模型配置保留。不可恢复。")
            }
        }
        .navigationTitle("存储与清理")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { LumoMetrics.shared.start("存储"); measure() }
        .onDisappear { measureTask?.cancel() }
        .disabled(cleaning || ai.isRunningContext)
        .overlay(alignment:.topTrailing) { if measuring || cleaning { ProgressView().padding(12) } }
        .confirmationDialog("确认清理所选内容？",isPresented:$confirmSingle,titleVisibility:.visible) {
            Button("清理（不能撤销）",role:.destructive) { if let target { performClear([target]) } }
            Button("取消",role:.cancel) { target=nil }
        } message: { Text("不会清理挂载的外部目录。正在运行的任务请先停止。") }
        .alert("确定全部清理？", isPresented: $confirmAll) {
            Button("全部清理", role: .destructive) { clearAll() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("工作区文件、IPA、插件、记忆都会被删除。")
        }
    }

    // MARK: 统计

    private func measure() {
        measureTask?.cancel(); measuring=true
        let paths=items.compactMap { i in i.path.map { (i.id,$0) } }
        measureTask=Task {
            let work=Task.detached(priority:.utility) { () -> [String:Int] in
                var out=[String:Int]()
                for (id,url) in paths where !Task.isCancelled { out[id]=Self.folderSize(url) }
                return out
            }
            let result=await withTaskCancellationHandler(operation:{await work.value},onCancel:{work.cancel()})
            guard !Task.isCancelled else { return }
            sizes=result;measuring=false
        }
    }

    private nonisolated static func folderSize(_ url: URL) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        var total = 0
        if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in en {
                if Task.isCancelled { break }
                total += (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            }
        }
        return total
    }

    private func sizeText(_ bytes: Int) -> String {
        if bytes == 0 { return "—" }
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
    }

    private func clearAll() { performClear(items.map(\.id)) }
    private func performClear(_ ids:[String]) {
        guard !cleaning,!ai.isRunningContext else { toast="任务进行中，不能清理"; return }
        let jobs=items.filter{ids.contains($0.id)}.compactMap{item in item.path.map{ (item.id,$0) }}
        cleaning=true;measureTask?.cancel();measuring=false
        Task {
            let result=await Task.detached(priority:.utility) { () -> ([String],[String]) in
                var ok=[String](),errors=[String]()
                for (id,url) in jobs {
                    let fm=FileManager.default
                    do {
                        try fm.createDirectory(at:url,withIntermediateDirectories:true)
                        guard try url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink==false else { throw CocoaError(.fileWriteNoPermission) }
                        for file in try fm.contentsOfDirectory(at:url,includingPropertiesForKeys:nil) { try fm.removeItem(at:file) }
                        ok.append(id)
                    } catch { errors.append(id+"："+error.localizedDescription) }
                }
                return (ok,errors)
            }.value
            result.0.forEach(afterClear);cleaning=false;measure()
            toast=result.1.isEmpty ? "已清理所选目录" : "部分清理失败："+result.1.joined(separator:"；")
        }
    }

    /// 清理后同步内存状态
    private func afterClear(_ id: String) {
        switch id {
        case "ipa":
            sideload.apps.removeAll { $0.ipaPath.hasPrefix("ipa/") }
            sideload.save()
        case "plugins":
            plugins.load()
        case "memory":
            MemoryStore.shared.reload()
        default:
            break
        }
    }
}
