// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Combine
import UIKit
import ToolchainKit

@MainActor final class StudioSession: ObservableObject {
    static let shared = StudioSession()
    @Published private(set) var installed = StudioSDK.installed
    @Published private(set) var project: StudioProject?
    @Published private(set) var origin = ""
    @Published private(set) var stage = "未选择项目"
    @Published private(set) var detail = ""
    @Published private(set) var progress: Double?
    @Published private(set) var busy = false
    @Published private(set) var failed = false
    @Published private(set) var product: URL?
    @Published var title = "Pocket Demo"
    @Published var identifier = "dev.lumo.pocketdemo"
    private var job: Task<Void,Never>?
    private var generation = UUID()
    private init() {}
    var ready: Bool { installed && StudioSDK.hasRuntime && otc_link_can_run_again() != 0 }
    var selection: String {
        guard let project else { return "没有已载入的项目" }
        return "\(origin) · \(project.sources.count) 个 Swift 文件 · \(project.assets.count) 个资源"
    }
    func status() -> String {
        "Studio：Swift 6.4.2 / ARM64。iOS 27.2 SDK：\(installed ? "已验证安装" : "未安装")，编译器：\(ready ? "就绪" : "不可用")。\(selection)。\(stage)。仅支持单目标 Swift；工具只可送审，实际编译、导出和分享须用户在本机打包页操作。"
    }
    func message(_ value:String) { if !busy { stage = "操作未完成"; detail = value; failed = true } }
    private func begin(_ label:String) -> UUID {
        let ticket = UUID(); generation = ticket; busy = true; stage = label; detail = ""; product = nil; failed = false; progress = nil
        return ticket
    }
    private func finish(_ token:UUID) {
        guard generation == token else { return }
        busy = false; progress = nil; job = nil; installed = StudioSDK.installed
    }
    private func error(_ cause:Error) {
        failed = true
        if cause is CancellationError { stage = "操作已停止"; return }
        stage = "操作未完成"
        if let issue = cause as? StudioFailure { detail = issue.message }
        else if cause is AWStagingError || cause is AWSDKIndexError || cause is AWPBZXRunDecoder.Failure || cause is AWCPIOExtractor.Failure || cause is AWSliceZipImporter.Failure {
            detail = "SDK 校验不通过，请确认是 Xcode 27.2（27B52）的完整文件或匹配的切片。以前的版本未主动删除。"
        } else { detail = String(cause.localizedDescription.prefix(850)) }
    }
    func stop() {
        guard busy else { return }
        job?.cancel(); stage = "停止中 · 当前编译阶段返回后生效"
    }
    func demo() {
        guard !busy else { return }
        product = nil; project = .demoProject; origin = "内置示例"; failed = false; detail = ""; stage = "示例已载入"
        title = "Pocket Demo"; identifier = "dev.lumo.pocketdemo"
    }
    func load(_ file:URL, sdk:Bool) {
        guard !busy else { return }
        let token = begin(sdk ? "正在验证并安装 SDK" : "检查项目")
        if !sdk { project = nil; origin = "" }
        job = Task { @MainActor in
            defer { finish(token) }
            do {
                if sdk {
                    let operation = Task.detached(priority:.userInitiated) {
                        try await StudioSDK.install(from:file) { progress in
                            Task { @MainActor in
                                let s = StudioSession.shared
                                if s.generation == token && s.busy { s.progress = max(s.progress ?? 0,progress) }
                            }
                        }
                    }
                    try await withTaskCancellationHandler(operation:{ try await operation.value },onCancel:{ operation.cancel() })
                    stage = "SDK 已验证安装"
                } else {
                    let input = try await Self.snapshot(file)
                    try Task.checkCancellation()
                    project = input; origin = file.lastPathComponent; stage = "已载入源码快照"
                }
            } catch { self.error(error) }
        }
    }
    private nonisolated static func snapshot(_ file:URL) async throws -> StudioProject {
        let accessed = file.startAccessingSecurityScopedResource()
        defer { if accessed { file.stopAccessingSecurityScopedResource() } }
        return try StudioProject.scan(file)
    }
    func compile(checkOnly:Bool) {
        guard !busy, let input = project, ready else { return }
        guard UIApplication.shared.applicationState == .active, !GGUFEngine.shared.busy, !GuestKitSession.shared.commandRunning,
              !AlpineSession.shared.busy, !AppState.shared.busy else {
            message("请等 AI、Linux 或本地推理结束，并保持 Lumo 在前台。")
            return
        }
        let name = title, id = identifier, token = begin("准备构建")
        job = Task { @MainActor in
            defer { finish(token) }
            do {
                let operation = Task.detached(priority:.userInitiated) {
                    try StudioCompiler.run(input,name:name,id:id,checkOnly:checkOnly) { label in
                        Task { @MainActor in
                            let s = StudioSession.shared
                            if s.generation == token && s.busy { s.stage = label }
                        }
                    }
                }
                let result = try await withTaskCancellationHandler(operation:{ try await operation.value },onCancel:{ operation.cancel() })
                product = result.ipa; stage = checkOnly ? "检查通过" : "导出完成"; detail = result.message
            } catch { self.error(error) }
        }
    }

    /// Main agent only. No default build action and no RPC, signing or installation path.
    func agent(action:String,path:String) async -> String {
        guard RunScope.child == nil, ToolAccess.level == 2, !Task.isCancelled else { return "error: 只允许完全权限主任务。" }
        if action == "status" { return status() }
        guard ["inspect","stage"].contains(action), path.hasPrefix("work/"), !path.contains("\\"),
              !path.split(separator:"/").contains(where:{ $0.hasPrefix(".") }), path.rangeOfCharacter(from:.controlCharacters) == nil else {
            return "error: action 仅支持 status/inspect/stage。请指定 work/ 下项目路径。"
        }
        let candidate = ToolPath(path)
        guard candidate.area == "work", candidate.valid, !candidate.parts.isEmpty, let url = candidate.url else { return "error: 不是有效工作区路径。" }
        guard !busy else { return "error: Studio 正忙。" }
        do {
            let input = try await Self.snapshot(url)
            let report = "\(input.sources.count) 个 Swift 文件，\(input.assets.count) 个资源。" + input.warnings.joined(separator:"；")
            guard action == "stage" else { return "项目结构预检完成，未调用编译器。" + report }
            guard !busy, !Task.isCancelled, ToolAccess.level == 2 else { return "error: 状态已改变。" }
            let before = generation
            let answer = await AskBus.shared.ask(.init(prompt:"将 \(path) 的只读快照送到本机打包台，替换当前预览？\n\(report)\n不会编译、安装或上传。",options:["送到打包台","取消"],allowOther:false))
            guard answer == "送到打包台", generation == before, !busy, !Task.isCancelled, ToolAccess.level == 2 else { return "error: 未授权或项目状态已改变。" }
            generation = UUID(); project = input; product = nil; origin = path; failed = false; stage = "AI 已送审，等待手动操作"; detail = ""
            return "已送审，未编译。请用户在设置 → 私有运行区 → 本机打包台检查快照并确认。" + report
        } catch { return "error: " + String(error.localizedDescription.prefix(550)) }
    }
}
