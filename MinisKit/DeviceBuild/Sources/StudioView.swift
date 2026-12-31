// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct StudioView: View {
    @ObservedObject private var studio = StudioSession.shared
    @State private var picker = false
    @State private var sdk = false
    @State private var confirmBuild = false
    @State private var projectPath = "work/MyApp"
    private var archive: UTType { UTType(filenameExtension:"xip") ?? .data }
    var body: some View {
        Form {
            Section {
                LabeledContent("编译器",value:"Swift 6.4.2 · arm64")
                LabeledContent("目标 SDK",value:studio.installed ? "iOS 27.2 已就绪" : "待导入")
                LabeledContent("运行库",value:StudioSDK.hasRuntime ? "已随 Studio 安装" : "缺少依赖")
                if let url = URL(string:"https://developer.apple.com/download/all/?q=Xcode%2027.2") {
                    Link("从 Apple 获取 Xcode 27.2",destination:url)
                }
                Button(studio.installed ? "重新导入 SDK" : "从 XIP 或 SDK 切片导入") { sdk = true; picker = true }
                    .disabled(studio.busy)
            } header: { Text("编译环境") } footer: {
                Text("在 Safari 用自己的 Apple 账号下载原始 Xcode_27.2.xip（27B52），在这里选择文件。只提取固定索引中的 SDK 文件，逐文件校验，不需要把账号或密钥交给 Lumo。")
            }
            Section {
                Button("载入 SwiftUI 示例") { studio.demo() }
                Button("选择文件夹、Swift 或项目 ZIP") { sdk = false; picker = true }
                TextField("work/MyApp",text:$projectPath).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("从 Lumo 工作区读取快照") { loadWork() }
                if let project = studio.project {
                    Text(studio.selection).font(.footnote).textSelection(.enabled)
                    DisclosureGroup("查看本次源码与资源") {
                        ForEach(project.sources,id:\.relative) { item in
                            NavigationLink(item.relative) {
                                ScrollView([.vertical,.horizontal]) {
                                    Text(verbatim:String(decoding:item.bytes,as:UTF8.self)).textSelection(.enabled)
                                        .font(.system(.footnote,design:.monospaced)).padding()
                                }.navigationTitle(item.relative)
                            }
                        }
                        ForEach(project.assets,id:\.relative) { item in
                            Text("Resources/\(item.relative) · \(item.bytes.count) B").font(.caption)
                        }
                    }
                    ForEach(project.warnings,id:\.self) { warning in Text(warning).font(.footnote).foregroundStyle(.orange) }
                    TextField("应用名称",text:$studio.title)
                    TextField("Bundle ID",text:$studio.identifier).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            } header: { Text("单目标项目") } footer: {
                Text("支持普通 Swift 源文件及 Resources/ 资源。重新编辑后需重新载入。暂不支持 Xcode 多目标、SwiftPM、外部宏、XCFramework 或构建脚本。")
            }.disabled(studio.busy)
            Section {
                if studio.busy {
                    if let value = studio.progress { ProgressView(value:value) } else { ProgressView() }
                    Button("停止后续步骤",role:.destructive) { studio.stop() }
                } else {
                    Button("只检查 Swift 类型") { studio.compile(checkOnly:true) }
                        .disabled(!studio.ready || studio.project == nil)
                    Button("本机编译并导出 IPA") { confirmBuild = true }
                        .disabled(!studio.ready || studio.project == nil)
                }
                Text(studio.stage).font(.headline).foregroundStyle(studio.failed ? Color.red : Color.primary)
                if !studio.detail.isEmpty { Text(verbatim:studio.detail).font(.footnote.monospaced()).textSelection(.enabled) }
                if let ipa = studio.product { ShareLink(item:ipa) { Label("保存或分享 IPA",systemImage:"square.and.arrow.up") } }
            } header: { Text("操作与结果") } footer: {
                Text("只编译可信源码。编译器与 Lumo 在同一进程，请关闭大型模型或虚拟机以释放内存。导出到文件 App 中的 Lumo/StudioExports，不会自动签署个人证书、安装或运行。")
            }
            Section("开源许可") {
                Link("Appwright · Blackpaw Studio",destination:URL(string:"https://github.com/blackpaw-studio/appwright/tree/1bc4ef31494c67aecc2c69fdc706c04ce4c3247a")!)
                NavigationLink("AGPLv3 与第三方声明") { StudioNotices() }
            }
        }.navigationTitle("本机打包台").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented:$picker,allowedContentTypes:sdk ? [archive,.zip] : [.folder,.swiftSource,.zip]) { result in
            do { studio.load(try result.get(),sdk:sdk) } catch { studio.message(error.localizedDescription) }
        }
        .alert("编译当前源码快照？",isPresented:$confirmBuild) {
            Button("开始编译") { studio.compile(checkOnly:false) }
            Button("取消",role:.cancel) {}
        } message: { Text(studio.selection + "\n" + studio.identifier + "\n仅本机生成 ad hoc IPA，不上传，不使用个人证书。") }
    }
    private func loadWork() {
        let path = ToolPath(projectPath)
        guard projectPath.hasPrefix("work/"), path.valid, path.area == "work", !path.parts.isEmpty, let url = path.url else {
            studio.message("请填写 work/ 内的具体项目路径。")
            return
        }
        studio.load(url,sdk:false)
    }
}

private struct StudioNotices: View {
    var files: [URL] {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Notices") else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    var body: some View {
        List {
            Text("Studio 移植部分遵循 AGPLv3；不提供任何担保。原 Lumo 源文件继续保留各自许可。对外分发 Studio 组合版本时请同时提供对应源代码及构建说明。")
            ForEach(files,id:\.self) { file in
                NavigationLink(file.lastPathComponent) {
                    ScrollView { Text(verbatim:(try? String(contentsOf:file,encoding:.utf8)) ?? "").font(.footnote).textSelection(.enabled).padding() }
                        .navigationTitle(file.lastPathComponent)
                }
            }
        }.navigationTitle("开源许可")
    }
}
