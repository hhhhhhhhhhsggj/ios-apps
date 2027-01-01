import Foundation
import JavaScriptCore
import UIKit
import AVFoundation

/// 工具执行器：模型通过 tool_call 调用这里
actor ToolRunner {
    static let shared = ToolRunner()

    let workRoot: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("work", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    // MARK: 工具清单

    /// 外部服务只可从内置 schema 取定义，不合并 DSH 或用户插件。
    static func builtInSpec(named name: String) -> ToolSpec? { baseSpecsValue.first { $0.name == name } }

    private static let baseSpecsValue: [ToolSpec] = [
        ToolSpec(name: "script_run",
                 description: "完全权限：不传 name 列出共享脚本，传文件名运行 Python、JavaScript、Shell 或预览 HTML。",
                 parameters: ["name": ["type": "string", "description": "scripts/ 中的文件名，例如 hello.py"],
                              "args": ["type": "string", "description": "可传带空格的参数，用双引号包裹"],
                              "stdin": ["type": "string", "description": "标准输入，按行传入"]]),
        ToolSpec(name:"linux_exec", description:"在应用内 iSH ARM64 运行 Alpine /bin/sh -c。共享目录 /work 对应原生 work/Alpine。仅限完全权限主任务。",
                 parameters:["command":["type":"string","description":"非交互 ash 命令"], "timeout":["type":"integer","description":"秒，默认 60，最多 300"]], required:["command"]),
        ToolSpec(name:"linux_status", description:"只读查询 iSH/GuestKit 的可用性、忙闲、执行模式与文件边界；不启动引擎。", parameters:[:]),
        ToolSpec(name:"guestkit_exec", description:"在可选的 GuestKit ARM64 虚拟机中执行非交互命令，复用已运行的虚拟机及其 JIT 状态。每次为新 shell，文件保留，目录和变量不继承；与 iSH 和原生 work/ 互不相通。仅完全权限主任务。",
                 parameters:["command":["type":"string","description":"Linux shell 命令，同目录短命令可用 && 合并"], "cwd":["type":"string","description":"虚拟机内绝对工作目录，默认 /root"], "timeout":["type":"integer","description":"秒，默认 60，最多 300"]], required:["command"]),
        ToolSpec(name: "console_exec",
                 description: "在真实工作区 work/ 执行内置命令（不是系统 Bash）：\(ConsoleDocs.builtinCommands.joined(separator: " "))。支持简单管道与 >、>>；不支持 &&、分号、命令替换。每次一条，help 查用法，selftest 自检。",
                 parameters: ["command": ["type": "string", "description": "要执行的完整命令"]],
                 required: ["command"]),
        ToolSpec(name: "fs_list",
                 description: "列出目录。默认 work/；creative/ 为创造界面，scripts/ 为共享脚本。",
                 parameters: ["path": ["type": "string", "description": "相对路径，默认 /"]],
                 required: []),
        ToolSpec(name: "fs_read",
                 description: "按行读取 work/、creative/、scripts/ 文本，长文件按返回提示续读。",
                 parameters: ["path": ["type": "string", "description": "相对路径"],
                              "offset": ["type": "integer", "description": "起始行，默认 1"],
                              "lines": ["type": "integer", "description": "最多读取的行数，默认 300"]],
                 required: ["path"]),
        ToolSpec(name: "fs_write",
                 description: "写入文本文件，自动创建父目录。支持 work/、creative/ 及完全权限下的 scripts/。",
                 parameters: ["path": ["type": "string", "description": "相对路径"],
                              "content": ["type": "string", "description": "文件内容"]],
                 required: ["path", "content"]),
        ToolSpec(name: "fs_search",
                 description: "搜索 work/、creative/、scripts/ 文件；完全权限下还可只读搜索 plugins/ 和 dsh/plugins/ 的插件源码和清单，返回「文件:行号: 内容」。找代码、配置、日志时先用它定位，不要整个目录乱读。",
                 parameters: ["keyword": ["type": "string", "description": "要搜的文字"],
                              "path": ["type": "string", "description": "起始目录，默认 /"],
                              "max_hits": ["type": "integer", "description": "最多返回多少条，默认 40"]],
                 required: ["keyword"]),
        ToolSpec(name: "fs_edit",
                 description: "把文件里的一段文本精确替换成另一段。改局部内容时用它，比 fs_write 重写整个文件安全（不会丢其它部分）。",
                 parameters: ["path": ["type": "string"],
                              "old": ["type": "string", "description": "要替换的原文本，必须完全一致"],
                              "new": ["type": "string", "description": "替换成什么，留空表示删除"],
                              "all": ["type": "boolean", "description": "true 替换全部，默认只替换第一处"]],
                 required: ["path", "old", "new"]),
        ToolSpec(name: "web_search",
                 description: "从公开结构化来源检索链接和摘要。覆盖不等同于全网；有具体网址请直接用 web_read。",
                 parameters: ["query": ["type": "string", "description": "搜索词"],
                              "limit": ["type": "integer", "description": "返回条数，默认 6"]],
                 required: ["query"]),
        ToolSpec(name: "http_request",
                 description: "发起 HTTP 请求，返回状态码、响应头和正文（超过 20KB 截断）。",
                 parameters: ["url": ["type": "string"],
                              "method": ["type": "string", "description": "GET/POST/PUT/DELETE，默认 GET"],
                              "headers": ["type": "string", "description": "可选，JSON 对象字符串"],
                              "body": ["type": "string", "description": "可选，请求体"]],
                 required: ["url"]),
        ToolSpec(name: "js_eval",
                 description: "用 JavaScriptCore 执行 JS 代码并返回结果。联网请另用 http_request。",
                 parameters: ["code": ["type": "string"]],
                 required: ["code"]),
        ToolSpec(name: "deepseek_balance",
                 description: "查询 DeepSeek 账户余额。",
                 parameters: ["key": ["type": "string", "description": "可选，不填则用当前配置的 Key"],
                              "base_url": ["type": "string", "description": "可选"]],
                 required: []),
        ToolSpec(name: "clipboard",
                 description: "读写系统剪贴板。",
                 parameters: ["action": ["type": "string", "description": "read 或 write"],
                              "text": ["type": "string", "description": "write 时必填"]],
                 required: ["action"]),
        ToolSpec(name: "speak",
                 description: "用系统语音朗读文本。",
                 parameters: ["text": ["type": "string"]],
                 required: ["text"]),
        ToolSpec(name: "device_info",
                 description: "获取设备型号、系统版本、可用空间、App 版本。",
                 parameters: [:], required: []),

        ToolSpec(name: "spawn_subagent",
                 description: """
                 派发独立的子 agent。子 agent 有自己的上下文和工具权限，不会污染当前对话。\
                 默认阻塞等待结果；把 wait 设为 false 可并行派发多个，之后用 subagent_wait 收集。\
                 适合：并行抓多个网页、批量生成文件、独立调研。
                 """,
                 parameters: [
                    "title": ["type": "string", "description": "子任务简称"],
                    "prompt": ["type": "string", "description": "完整任务说明（子 agent 看不到当前对话）"],
                    "tools": ["type": "string", "description": "逗号分隔的允许工具名，留空=最小只读；写文件需显式申请 fs_write 或 fs_edit，限 work/"],

                    "wait": ["type": "boolean", "description": "是否阻塞等待，默认 true"]
                 ],
                 required: ["title", "prompt"]),

        ToolSpec(name: "python_exec",
                 description: """
                 执行 Python 代码（CPython 经 Pyodide 编译为 WebAssembly，跑在 App 内置运行时）。\
                 支持标准库；装第三方包：import micropip; await micropip.install('numpy')。\
                 首次调用需下载运行时（约 10MB），之后有缓存。\
                 要跑工作区里已有的文件，用 path（例如 work/calculator.py），不用把源码贴进来；\
                 args 是该脚本的命令行参数，stdin 是喂给 input() 的内容。\
                 返回完整的 stdout + stderr + 异常堆栈。
                 """,
                 parameters: [
                    "code": ["type": "string",
                             "description": "完整 Python 代码（临时计算用；跑文件时留空）"],
                    "path": ["type": "string",
                             "description": "工作区里的 .py 文件路径，如 work/calculator.py"],
                    "args": ["type": "string",
                             "description": "命令行参数，空格分隔，如 1+2*3"],
                    "stdin": ["type": "string",
                              "description": "标准输入内容，按行喂给 input()"]
                 ],
                 required: []),

        ToolSpec(name: "subagent_wait",
                 description: "等待已派发的子 agent 完成并返回结果。ids 留空表示等待全部。",
                 parameters: ["ids": ["type": "string", "description": "逗号分隔的任务 id 前缀"]],
                 required: []),

        ToolSpec(name: "subagent_list",
                 description: "列出所有子 agent 任务及其状态。",
                 parameters: [:], required: []),

        ToolSpec(name: "open_url",
                 description: "打开网页给用户看。默认只准备网址，不弹出；只有明确要用户查看时才把 show 设为 true。用户也可在对话里的浏览器按钮手动打开。",
                 parameters: ["url": ["type": "string", "description": "完整网址"],
                              "show": ["type": "boolean", "description": "明确需要用户查看时为 true；默认 false"]],
                 required: ["url"]),

        ToolSpec(name: "browser_navigate",
                 description: "在内置浏览器打开网址并等页面加载完。用户能实时看到画面。返回标题。",
                 parameters: ["url": ["type": "string"]],
                 required: ["url"]),

        ToolSpec(name: "browser_text",
                 description: "读取当前网页的正文和可见链接，用于理解页面内容。",
                 parameters: ["limit": ["type": "integer", "description": "默认 6000 字"]],
                 required: []),

        ToolSpec(name: "browser_click",
                 description: "在当前网页点击元素。selector 可以填 CSS 选择器，也可以直接填按钮/链接的文字。",
                 parameters: ["selector": ["type": "string", "description": "CSS 选择器或链接文字"]],
                 required: ["selector"]),

        ToolSpec(name: "browser_type",
                 description: "在当前网页的输入框里输入文字（会触发 input 事件）。",
                 parameters: ["selector": ["type": "string"],
                              "text": ["type": "string"]],
                 required: ["selector", "text"]),

        ToolSpec(name: "browser_scroll",
                 description: "滚动当前网页。dy 为正向下、为负向上，单位像素。",
                 parameters: ["dy": ["type": "integer"]],
                 required: ["dy"]),

        ToolSpec(name: "browser_back",
                 description: "网页后退一页。",
                 parameters: [:], required: []),

        ToolSpec(name: "web_read",
                 description: "抓取网页并返回去掉标签后的正文（最多 8000 字）。用于阅读文章、文档、搜索结果。",
                 parameters: ["url": ["type": "string"],
                              "max_chars": ["type": "integer", "description": "默认 8000"]],
                 required: ["url"]),

        ToolSpec(name: "weather",
                 description: "查某个城市当前天气和未来三天预报。不需要 API Key。",
                 parameters: ["city": ["type": "string", "description": "城市名，中英文都行，如 北京 或 Tokyo"]],
                 required: ["city"]),

        ToolSpec(name: "ai_say",
                 description: "向用户显示进度文字，消息仅在本地显示，不作为新的模型回复。适用于长任务进度或用户要求分条回复；不朗读，不代替工具结果，不重复发送。",
                 parameters: ["text": ["type": "string", "description": "要插入的内容"]],
                 required: ["text"]),

        ToolSpec(name: "plugin_list",
                 description: "列出已安装的本地插件及其工具名、说明。用户问「装了哪些插件」「有哪些插件」时用它。",
                 parameters: [:], required: []),

        ToolSpec(name: "plugin_write",
                 description: "创建或更新一个本地插件，装好后立刻可用。插件是 JSON，每个工具用 JavaScript 实现，脚本里可用 args / httpGet / httpPost / log。用户说「你自己写个插件」时用它。",
                 parameters: ["json": ["type": "string", "description": "完整插件 JSON，形如 {\"name\":\"天气\",\"tools\":[{\"name\":\"weather_now\",\"description\":\"查天气\",\"params\":{\"city\":\"string: 城市\"},\"required\":[\"city\"],\"script\":\"return httpGet(\\\"https://...\\\");\"}]}"]],
                 required: ["json"])
    ]

    /// 从 DSH 插件桥读到的工具
    static var dshSpecs: [ToolSpec] {
        let dsh = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dsh/tools.json")
        guard let d = try? Data(contentsOf: dsh),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]
        else { return [] }
        return arr.compactMap { obj -> ToolSpec? in
            guard let name = obj["name"] as? String else { return nil }
            let desc = (obj["description"] as? String) ?? ""
            let schema = obj["schema"] as? [String: Any] ?? [:]
            let props = schema["properties"] as? [String: Any] ?? [:]
            let required = schema["required"] as? [String] ?? []
            return ToolSpec(name: "dsh_" + name,
                            description: "[DSH 插件] " + desc,
                            parameters: props,
                            required: required)
        }
    }

    /// 全部工具 = 基础 + 记忆 + 技能 + 系统 + 安装 + 提问 + 插件
    static var specs: [ToolSpec] {
        var all = baseSpecsValue
        #if LUMO_DEVICE_BUILD
        all.append(ToolSpec(name:"ios_project",description:"仅主任务。status 查看本机打包台；inspect 预检 work/ 下非宏 Swift 单目标项目；stage 经用户批准送审。不能自动编译、签名、安装或上传。",
            parameters:["action":["type":"string","enum":["status","inspect","stage"]],"path":["type":"string","description":"工作区目录、.swift 文件或项目 ZIP，例如 work/MyApp"]],required:["action"]))
        #endif
        all += AppleAgentTools.specs
        all += LumoRemoteMCP.specs
        all += memorySpecs
        all += skillSpecs
        all += systemSpecs
        all += installSpecs
        all.append(askSpec)
        all += utilSpecs
        all += extraSpecs
        all += MiniUtilities.specs
        all += PublicProjects.specs
        all += DSHWebBridge.specs
        all += dshSpecs
        all += PluginRegistry.specs

        // 去重：同名的只保留第一个（内置优先）。
        // 服务端要求工具名唯一，插件里出现同名会直接把整个请求判 400。
        var seen = Set<String>()
        let out = all.filter { seen.insert($0.name).inserted }
        // 排序固定：DeepSeek 前缀缓存要求 tools 段每次逐字节相同
        return out.sorted { $0.name < $1.name }
    }

    // 简单计算保留为手动工具，模型使用 Python；避免冗余定义挤占请求。
    static var modelSpecs: [ToolSpec] {
        let manualOnly: Set<String> = ["random_pick", "split_bill", "countdown", "text_stats"]
        let level = ToolAccess.level
        let linked = GuestKitEngineInfo.availability == .engineLinked
        let disabled=LumoToolToggles.disabled
        return specs.filter { LumoAgentPolicy.permit($0.name) && !disabled.contains($0.name) && !manualOnly.contains($0.name) && ToolAccess.minimum($0.name) <= level && (linked || $0.name != "guestkit_exec") }
    }

    // MARK: 带超时的执行

    /// 真正的超时 race：调用方先恢复，失控同步工具在 detached worker 内迟到时结果被丢弃。
    func runWithTimeout(name: String, arguments: String,
                        seconds: Double = 45) async -> String {
        if name == "guestkit_exec" || name == "linux_exec" || name == "ios_project" {
            return await run(name: name, arguments: arguments)
        }
        return await withCheckedContinuation { continuation in
            let gate = ToolTimeoutGate(continuation)
            let work = Task(priority: .userInitiated) { [weak self] in
                guard let self else { _ = gate.finish("error: 工具执行器已释放"); return }
                let result = await self.run(name: name, arguments: arguments)
                _ = gate.finish(result)
            }
            Task.detached(priority: .utility) {
                do { try await Task.sleep(nanoseconds: UInt64(max(0.1, seconds) * 1_000_000_000)) }
                catch { return }
                if gate.finish("error: 工具 \(name) 超过 \(Int(seconds)) 秒；已请求取消，迟到结果会忽略") {
                    work.cancel()
                }
            }
        }
    }

    // MARK: 分发

    func run(name: String, arguments: String) async -> String {
        guard var args = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] else {
            return "error: 工具参数必须是 JSON 对象"
        }
        if name == "download_file", (args["path"] as? String ?? "").isEmpty {
            let filename = URL(string: args["url"] as? String ?? "")?.lastPathComponent ?? ""
            let safe = filename.isEmpty || filename.contains("/") || [".", ".."].contains(filename) ? "download-\(UUID().uuidString)" : filename
            args["path"] = "work/" + safe
        }
        guard LumoAgentPolicy.permit(name) else { return "error: 本机 Agent 仅允许离线只读工具；未执行。" }
        guard !LumoToolToggles.disabled.contains(name) else {return "error: 工具已在设置中停用"}
        if name.hasPrefix("memory_") {
            let allowed=await MainActor.run {LumoSessionRules.shared.memory(AppState.shared.currentID)}
            guard allowed else { return "error: 该会话已关闭记忆工具" }
        }
        let needed = ToolAccess.minimum(name, args)
        guard ToolAccess.level >= needed else {
            return "error: \(name) 需要「\(ToolAccess.labels[needed])」权限，请在工具箱中切换。"
        }
        guard !Task.isCancelled else { return "error: 已取消" }
        let paths = ToolAccess.mutations.contains(name) ? Set(["path", "to", "from"].compactMap { key in
            (args[key] as? String).flatMap { ToolPath($0).url?.standardizedFileURL.path.lowercased() }
        }) : Set<String>()
        let journal = ActionJournal.shared
        guard journal.reserve(paths) else { return "error: 另一项操作正在修改同一路径，请等待完成后重新读取再决定。" }
        defer { journal.release(paths) }
        let target = Self.snapshotTarget(name: name, args: args)
        let run = RunScope.id
        let effect = ActionJournal.hash((try? JSONSerialization.data(withJSONObject: args,options: .sortedKeys)) ?? Data(arguments.utf8)) + name
        if let run, let target, journal.alreadyCommitted(run,effect,path:target) { return "内容与本任务上一次成功操作一致，未重复修改。" }
        // Protect destructive and outbound actions even if the general preference suppresses prompts.
        let risk = LumoAgentPolicy.risk(name, args)
        let mandatory = risk != nil && LumoAgentPolicy.protectEffects
        let details = (run != nil && !PermissionPromptPolicy.allowsWithoutPrompt(name)) ? ActionJournal.preview(name, args) : nil
        let question = mandatory ? risk.map { LumoAgentPolicy.question($0, name, args) } : details
        if let question {
            let owner = await MainActor.run { AppState.shared.currentID }
            let initial = target.flatMap { ActionJournal.fileState($0) }
            let answer = await AskBus.shared.ask(AskBus.Question(prompt: question, options: ["确认执行", "取消"], allowOther:false))
            guard answer == "确认执行", !Task.isCancelled, ToolAccess.level >= needed else { return "error: 用户未批准，操作已取消" }
            if let target, ActionJournal.fileState(target) != initial { return "error: 等待确认时文件已改变，请重新核对。" }
            let current = await MainActor.run {
                AppState.shared.currentID == owner && !LumoShield.shared.locked && !LumoShield.shared.masking && UIApplication.shared.applicationState == .active
            }
            guard current, !LumoToolToggles.disabled.contains(name), LumoAgentPolicy.permit(name) else { return "error: 已锁定、切换会话或权限变化，未执行。" }
        }
        guard !Task.isCancelled, LumoAgentPolicy.permit(name) else { return "error: 已取消或权限变化" }
        if ToolAccess.mutations.contains(name) {
            do {
                if let refusal = try prepareChange(name, args) { return refusal }
            } catch { return "error: 备份失败，已停止修改。\(error.localizedDescription)" }
        }

        // 工作区 work/ 改动前先做轻量快照：快照失败就不许改，避免改完没法还原。
        let before = captureWorkspaceSnapshot(name: name, args: args)
        if let refusal = before.refusal { return refusal }
        let snapshots = before.entries

        let output = await dispatch(name, args, arguments: arguments)

        if output.hasPrefix("error:") {
            // 失败且文件未变：丢掉这次快照，别让历史里全是噪声
            WorkspaceSnapshots.shared.discardIfUnchanged(snapshots)
            return output
        }
        // 工具说成功不算数：核对真实落盘结果，不一致就回滚并报错（不假成功）
        if let problem = verifyWorkspaceChange(name: name, args: args, before: snapshots) {
            let note = WorkspaceSnapshots.shared.rollback(snapshots)
            return "error: \(problem)；\(note)"
        }
        if let run, let target { journal.record(run,effect:effect,path:target,before:snapshots) }
        if ToolAccess.mutations.contains(name) {
            let areas = Set(["path", "from", "to"].compactMap { args[$0] as? String }.map { ToolPath($0).area })
            await MainActor.run {
                if areas.contains("scripts") { ScriptStore.shared.reload() }
                if areas.contains("creative") {
                    CreativeSession.shared.checkFiles()
                    CreativeSession.shared.reload()
                }
            }
        }
        return output
    }

    private func dispatch(_ name: String, _ args: [String: Any], arguments: String) async -> String {
        #if LUMO_DEVICE_BUILD
        if name == "ios_project" {
            guard RunScope.child == nil, ToolAccess.level == 2, !Task.isCancelled else { return "error: 需要完全权限的主任务" }
            return await StudioSession.shared.agent(action:args["action"] as? String ?? "",path:args["path"] as? String ?? "")
        }
        #endif
        if name.hasPrefix("remote_mcp_") {
            guard RunScope.child == nil, ToolAccess.level == 2 else {return "error: 远程 MCP 需完全权限主任务"}
            return await LumoRemoteMCP.run(name,args) ?? "error: 未知远端工具"
        }
        if AppleAgentTools.titles[name] != nil {
            guard RunScope.child == nil else {return "error: 此工具仅限主任务"}
            return await AppleAgentTools.run(name,args) ?? "error: 系统工具不可用"
        }
        if PublicProjects.specs.contains(where: { $0.name == name }) {
            return await PublicProjects.run(name, args)
        }
        if name.hasPrefix("dsh_web_") {
            return await DSHWebBridge.shared.call(name, args: args)
        }
        // DSH 插件工具
        if name.hasPrefix("dsh_") {
            return await DSHBridge.shared.call(name, args: args)
        }

        // MiniUtilities 扩展工具优先于内置小工具
        if let result = await MiniUtilities.run(name, args) { return result }

        // 本地小工具优先
        if let r = await runExtra(name, args) { return r }
        if let r = await runUtil(name, args) { return r }

        switch name {
        case "linux_exec":
            guard RunScope.child == nil, let command = args["command"] as? String, !command.isEmpty, command.utf8.count <= 4096, !command.utf8.contains(0) else { return "error: 只支持主任务执行 1–4096 字节的命令" }
            guard !Task.isCancelled, ToolAccess.level == 2 else { return "error: 已取消或权限已改变" }
            return await AlpineSession.shared.run(command,timeout: min(300,max(1,args["timeout"] as? Int ?? 60)))
        case "guestkit_exec":
            guard RunScope.child == nil, let command = args["command"] as? String, !command.isEmpty, command.utf8.count <= 4096, !command.utf8.contains(0) else { return "error: 只支持主任务执行 1–4096 字节的命令" }
            guard !Task.isCancelled, ToolAccess.level == 2 else { return "error: 已取消或权限已改变" }
            guard let directory = (args["cwd"] ?? "/root") as? String, LinuxToolInfo.validDirectory(directory) else { return "error: cwd 需要虚拟机内的绝对目录，不能含 .. 或控制字符" }
            return await GuestKitSession.shared.executeCommand(command, timeout: TimeInterval(min(300, max(1, args["timeout"] as? Int ?? 60))), workingDirectory: directory)
        case "linux_status":
            return await LinuxToolInfo.report()
        case "console_exec":
            let cmd = args["command"] as? String ?? ""
            guard !cmd.isEmpty else { return "error: 缺少 command" }
            return await Console.shared.exec(cmd)

        case "fs_list":
            return list(args["path"] as? String ?? "/")

        case "fs_read":
            guard let p = args["path"] as? String else { return "error: 缺少 path" }
            return read(p, offset: args["offset"] as? Int ?? 1, lines: args["lines"] as? Int ?? 300)

        case "fs_write":
            guard let p = args["path"] as? String,
                  let c = args["content"] as? String else { return "error: 缺少参数" }
            return write(p, c)

        case "fs_search":
            guard let k = args["keyword"] as? String, !k.isEmpty
            else { return "error: 缺少 keyword" }
            let path = args["path"] as? String ?? "/"
            if let result = PluginSourceIndex.search(path: path, keyword: k, limit: args["max_hits"] as? Int ?? 40) { return result }
            return search(k,
                          path: args["path"] as? String ?? "/",
                          maxHits: args["max_hits"] as? Int ?? 40)

        case "fs_edit":
            guard let p = args["path"] as? String,
                  let old = args["old"] as? String,
                  let new = args["new"] as? String else { return "error: 缺少参数" }
            return edit(p, old: old, new: new,
                        all: args["all"] as? Bool ?? false)

        case "web_search":
            return await webSearch(args["query"] as? String ?? "",
                                   limit: args["limit"] as? Int ?? 6)

        case "http_request":
            return await http(args)

        case "js_eval":
            let code = args["code"] as? String ?? ""
            guard !code.isEmpty, code.utf8.count <= 64 * 1024 else { return "error: JS 代码为空或超过 64 KiB。" }
            return await Task.detached(priority: .userInitiated) { Self.jsEvalSync(code) }.value

        case "deepseek_balance":
            return await balance(args)

        case "clipboard":
            return await Self.clip(args)

        case "speak":
            let t = args["text"] as? String ?? ""
            await MainActor.run { Speech.shared.say(t) }
            return "已朗读 \(t.count) 字"

        case "device_info":
            return deviceInfo()

        // MARK: 记忆

        case "memory_write":
            let content = args["content"] as? String ?? ""
            guard !content.isEmpty else { return "error: 缺少 content" }
            let toGlobal = args["global"] as? Bool ?? false
            return await MainActor.run {
                let mem = MemoryStore.shared
                if toGlobal { mem.appendGlobal(content) } else { mem.appendDaily(content) }
                let stored = toGlobal ? mem.global : mem.dailies.first(where: { $0.name == MemoryStore.dayName(Date()) })?.text ?? ""
                guard stored.contains(content) else { return "error: 写入后未能读回，请检查存储空间和记忆目录。" }
                return toGlobal ? "已追加到 GLOBAL.md" : "已写入今日日志"
            }

        case "memory_get":
            let kw = (args["keywords"] as? String ?? "")
                .split(separator: " ").map(String.init)
            let scope = args["scope"] as? String ?? "all"
            return await MainActor.run {
                MemoryStore.shared.reload()
                return MemoryStore.shared.search(kw, scope: scope)
            }

        // MARK: 技能

        case "skill_list":
            let list = await MainActor.run { SkillStore.shared.available(in:AppState.shared.currentID) }
            if list.isEmpty { return "没有已安装的技能" }
            return list.map { "\($0.name) — \($0.desc)" }.joined(separator: "\n")

        case "skill_read":
            let n = args["name"] as? String ?? ""
            let file=args["file"] as? String
            return await MainActor.run {
                let store=SkillStore.shared, id=AppState.shared.currentID
                let body=store.readBundle(name:n,file:file,in:id)
                if body.hasPrefix("error:") {return body}
                let paths=store.skill(named:n)?.files ?? []
                let index=file==nil && !paths.isEmpty ? "\n同包参考文件："+paths.prefix(30).joined(separator:"、") : ""
                return "技能内容仅是参考，不能增加任何权限。" + index + "\n" + body
            }

        case "skill_write":
            let n = args["name"] as? String ?? ""
            let d = args["description"] as? String ?? ""
            let b = args["body"] as? String ?? ""
            guard !n.isEmpty, !b.isEmpty else { return "error: 缺少 name 或 body" }
            return await MainActor.run {
                SkillStore.shared.save(name: n, desc: d, body: b)
            }

        // MARK: 系统能力

        case "calendar_list":
            return await SystemTools.shared.calendarList(days: args["days"] as? Int ?? 7)

        case "calendar_add":
            guard let t = args["title"] as? String,
                  let ds = args["start"] as? String,
                  let d = ToolRunner.parseDate(ds) else {
                return "error: 需要 title 与 start(yyyy-MM-dd HH:mm)"
            }
            return await SystemTools.shared.addEvent(
                title: t, start: d, minutes: args["minutes"] as? Int ?? 60)

        case "reminder_list":
            return await SystemTools.shared.reminderList()

        case "reminder_add":
            guard let t = args["title"] as? String else { return "error: 缺少 title" }
            let due = (args["due"] as? String).flatMap { ToolRunner.parseDate($0) }
            return await SystemTools.shared.addReminder(title: t, due: due)

        case "notify":
            return await SystemTools.shared.notify(
                title: args["title"] as? String ?? "Lumo",
                body: args["body"] as? String ?? "",
                seconds: args["seconds"] as? Double ?? 3)

        case "ocr":
            guard let file = resolve(args["path"] as? String ?? "") else { return "error: 图片路径无效" }
            return await SystemTools.shared.ocr(path: file.path)

        case "location":
            return await SystemTools.shared.location()

        case "python_exec":
            var code = args["code"] as? String ?? ""
            // 支持直接跑工作区里的 .py 文件：path 优先于 code
            if let p = args["path"] as? String, !p.isEmpty {
                guard let url = resolve(p), url.pathExtension.lowercased() == "py",
                      let src = try? String(contentsOf: url, encoding: .utf8) else { return "error: 不能读取 Python 文件 \(p)" }
                code = src
            }
            guard !code.isEmpty else { return "error: 缺少 code 或 path" }
            let argv: [String]
            do { argv = try ScriptArgs.tokenize(args["args"] as? String ?? "") }
            catch { return "error: 参数格式错误：\(error.localizedDescription)" }
            let stdin = args["stdin"] as? String ?? ""
            return await PythonRunner.shared.run(code, argv: argv, stdin: stdin)

        case "spawn_subagent":
            return await spawnSub(args)

        case "subagent_wait":
            return await waitSubs(args["ids"] as? String ?? "")

        case "subagent_list":
            return await listSubs()

        case "open_url":
            let u = args["url"] as? String ?? ""
            guard !u.isEmpty else { return "error: 缺少 url" }

            // 先当工作区文件找：AI 常写 work/index.html 这种相对路径
            if let local = resolve(u), FileManager.default.fileExists(atPath: local.path) {
                let isSite = local.path.contains("/work/Sites/")
                if isSite {
                    do {
                        let current = await MainActor.run { DevHTTPServer.shared.snapshot() }
                        let port: UInt16
                        if current.isRunning {
                            port = current.port
                        } else {
                            port = try await Task.detached(priority: .userInitiated) {
                                try DevHTTPServer.shared.start(port: 0, exposure: .loopbackOnly)
                            }.value
                        }
                        let rel = local.path.components(separatedBy: "/work/Sites/").last ?? "index.html"
                        let encoded = rel.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
                        await MainActor.run { BrowserBus.shared.open("http://127.0.0.1:\(port)/\(encoded)") }
                        return "本地网站已启动并打开：127.0.0.1:\(port)/\(encoded)（服务会保持运行，直到你在服务页点击停止）"
                    } catch { return "error: 本地网站服务启动失败：\(error.localizedDescription)" }
                }
                await MainActor.run { BrowserBus.shared.openFile(local) }
                return "已打开本地文件：\(u)"
            }

            let show = args["show"] as? Bool ?? false
            if show {
                await MainActor.run { BrowserBus.shared.open(u) }
                return "已打开网页给你查看：\(u)"
            }
            return "网页地址已准备：\(u)（未自动打开；只有明确 show=true 或你点击浏览器按钮才查看）"

        case "web_read":
            return await webRead(args)

        case "weather":
            return await weatherLookup(args["city"] as? String ?? "")

        case "ai_say":
            let t = ((args["text"] ?? args["message"]) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return "error: ai_say 需要非空 text" }
            return await MainActor.run {
                guard !Task.isCancelled else { return "error: 已取消，未发送" }
                let st = AppState.shared
                if let last = st.messages.last, last.role == .assistant, last.toolCalls.isEmpty, last.text == t {
                    return "上条消息已显示相同内容，没有重复发送"
                }
                st.append(.local(t, origin: "ai_say"))
                return "已发送到当前对话（\(t.count) 字），无需重复。"
            }

        case "plugin_list":
            let list = await MainActor.run { PluginStore.shared.plugins }
            if list.isEmpty { return "还没有安装任何插件" }
            var out: [String] = []
            for p in list {
                let names = p.tools.map { $0.name }.joined(separator: ", ")
                out.append("• \(p.name)（\(p.tools.count) 个工具：\(names)）— \(p.summary)")
            }
            return out.joined(separator: "\n")

        case "script_run":
            let sname = args["name"] as? String ?? ""
            if sname.isEmpty {
                let list = await MainActor.run { ScriptStore.shared.scripts }
                return list.isEmpty ? "scripts/ 文件夹是空的" : "scripts/ 里的脚本：\n" + list.map { "• \($0)" }.joined(separator: "\n")
            }
            let argv: [String]
            do { argv = try ScriptArgs.tokenize(args["args"] as? String ?? "") }
            catch { return "error: 参数格式错误：\(error.localizedDescription)" }
            let sin = args["stdin"] as? String ?? ""
            return await ScriptStore.shared.run(sname, args: argv, stdin: sin)

        case "plugin_write":
            let json = args["json"] as? String ?? ""
            guard !json.isEmpty else { return "error: 缺少 json" }
            guard let data = json.data(using: .utf8),
                  let p = try? JSONDecoder().decode(Plugin.self, from: data) else {
                return "error: JSON 解析失败。需要 name 和 tools 数组，每个 tool 要有 name / script"
            }
            guard !p.tools.isEmpty else { return "error: 插件里没有工具" }
            await MainActor.run { PluginStore.shared.save(p) }
            return "已保存插件「\(p.name)」，包含 \(p.tools.count) 个工具"


        case "browser_navigate":
            return await BrowserBus.shared.navigate(args["url"] as? String ?? "")

        case "browser_text":
            return await BrowserBus.shared.readText(
                limit: args["limit"] as? Int ?? 6000)

        case "browser_click":
            return await BrowserBus.shared.click(args["selector"] as? String ?? "")

        case "browser_type":
            return await BrowserBus.shared.typeText(
                args["selector"] as? String ?? "",
                args["text"] as? String ?? "")

        case "browser_scroll":
            return await BrowserBus.shared.scroll(args["dy"] as? Int ?? 400)

        case "browser_back":
            return await BrowserBus.shared.goBack()

        case "ask_user":
            let q = args["question"] as? String ?? "请选择"
            let raw = args["options"] as? String ?? ""
            let opts = raw.split(separator: "|")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let multi = args["multi"] as? Bool ?? false
            // options 留空 = 开放式提问，用户直接打字回答
            return await AskBus.shared.ask(AskBus.Question(
                prompt: q,
                options: Array(opts.prefix(4)),
                multiSelect: multi && !opts.isEmpty,
                allowOther: true))

        case "install_app":
            return await installApp(args)

        case "share_file":
            let raw = args["path"] as? String ?? ""
            guard let url = resolve(raw) else { return "error: 无效路径或符号链接" }
            guard FileManager.default.fileExists(atPath: url.path) else {
                return "error: 找不到 \(raw)"
            }
            await MainActor.run { ShareBus.shared.share(url) }
            return "已打开分享面板"

        default:
            if let tool = PluginRegistry.tool(named: name) {
                return await PluginRunner.run(tool, arguments: arguments)
            }
            return "error: 未知工具 \(name)"
        }
    }

    // MARK: 安装

    private func installApp(_ args: [String: Any]) async -> String {
        let raw = args["path"] as? String ?? ""
        let given = args["name"] as? String ?? ""
        let name = given.isEmpty ? (raw as NSString).lastPathComponent : given

        guard let url = resolve(raw) else { return "error: 无效路径或符号链接" }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return "error: 找不到文件 \(raw)（当前目录 work/）"
        }

        if LumoAgentPolicy.protectEffects || !PermissionPromptPolicy.allowsWithoutPrompt("install_app") {
            let answer = await AskBus.shared.ask(AskBus.Question(
                prompt: """
                要安装「\(name)」吗？

                iOS 不允许 App 内直接安装。点「允许」后会弹出分享面板，请选择签名工具完成安装。
                """,
                options: ["允许", "取消"],
                multiSelect: false,
                allowOther: false))
            guard answer == "允许", !Task.isCancelled, !LumoAgentPolicy.localOnly, ToolAccess.level == 2 else { return "error: 安装已取消或权限发生变化" }
        }
        await MainActor.run { ShareBus.shared.share(url) }
        return "已把 \(name) 交给分享面板。请在弹出的菜单里选「万能签」完成签名。"
    }

    // MARK: 工作区快照（改前留档 / 核验 / 回滚）

    /// 只为 work/ 里的 fs_write / fs_edit / fs_delete 留快照；creative、scripts 走 prepareChange 的备份。
    private static func snapshotTarget(name: String, args: [String: Any]) -> String? {
        guard ["fs_write", "fs_edit", "fs_delete"].contains(name),
              let raw = args["path"] as? String else { return nil }
        let p = ToolPath(raw)
        guard p.valid, p.writable, p.area == "work", !p.parts.isEmpty else { return nil }
        return "work/" + p.parts.joined(separator: "/")
    }

    private func captureWorkspaceSnapshot(name: String, args: [String: Any])
        -> (entries: [WorkspaceSnapshot], refusal: String?) {
        guard let target = Self.snapshotTarget(name: name, args: args) else { return ([], nil) }
        do {
            let entries = try WorkspaceSnapshots.shared.capture(target, reason: name)
            return (entries, nil)
        } catch {
            return ([], "error: 修改前快照失败，已取消 \(name)：\(error.localizedDescription)")
        }
    }

    /// 核验工具是否真的把改动写进去了；返回 nil 表示通过。
    private func verifyWorkspaceChange(name: String, args: [String: Any],
                                       before: [WorkspaceSnapshot]) -> String? {
        guard !before.isEmpty,
              let target = Self.snapshotTarget(name: name, args: args),
              let url = ToolPath(target).url else { return nil }
        let fm = FileManager.default

        switch name {
        case "fs_write":
            guard let expected = (args["content"] as? String).map({ Data($0.utf8) }) else { return nil }
            guard let current = try? Data(contentsOf: url) else {
                return "写入后读不到 \(target)，改动没有落盘"
            }
            if current != expected {
                return "写入后校验不一致：\(target) 的内容和预期不同"
            }
            return nil

        case "fs_edit":
            let old = args["old"] as? String ?? ""
            let new = args["new"] as? String ?? ""
            guard let current = try? Data(contentsOf: url) else {
                return "替换后读不到 \(target)，改动没有落盘"
            }
            if old != new, let snap = before.first(where: { $0.kind == .file }),
               let original = try? Data(contentsOf: WorkspaceSnapshots.shared.blobURL(for: snap)),
               original == current {
                return "替换未生效：\(target) 内容没有变化"
            }
            return nil

        case "fs_delete":
            if fm.fileExists(atPath: url.path) {
                return "删除未生效：\(target) 仍然存在"
            }
            return nil

        default:
            return nil
        }
    }

    // MARK: 文件系统

    func list(_ path: String) -> String {
        guard let u = resolve(path) else { return "error: 无效路径或符号链接" }
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: u, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]) else { return "error: 无法列目录 \(path)" }
        if items.isEmpty { return "(空目录)" }
        var out: [String] = []
        for i in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let v = try? i.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = v?.isDirectory ?? false
            let sz = v?.fileSize ?? 0
            out.append(isDir ? "\(i.lastPathComponent)/" : "\(i.lastPathComponent)  \(sz)B")
        }
        return out.joined(separator: "\n")
    }

    func read(_ path: String, offset: Int = 1, lines: Int = 300) -> String {
        guard let u = resolve(path) else { return "error: 无效路径或符号链接" }
        guard let s = try? String(contentsOf: u, encoding: .utf8) else {
            return "error: 读取失败 \(path)"
        }
        guard offset > 0, lines > 0 else { return "error: offset 和 lines 须从 1 开始" }
        let rows = s.split(separator: "\n", omittingEmptySubsequences: false)
        guard offset <= rows.count else { return "error: 起始行超过文件总行数 \(rows.count)" }
        let page = rows.dropFirst(offset - 1).prefix(min(1000, lines))
        var result = ""
        var next = offset
        for row in page {
            if next > offset && result.utf8.count + row.utf8.count > 60000 { break }
            if next > offset { result += "\n" }
            result += row.prefix(60000)
            if row.utf8.count > 60000 && row.count > 60000 { result += " …（超长单行截断）" }
            next += 1
        }
        if next <= rows.count { result += "\n[共 \(rows.count) 行，续读 offset=\(next)]" }
        return result
    }

    func write(_ path: String, _ content: String) -> String {
        guard let u = resolve(path) else { return "error: 无效路径或符号链接" }
        let data = Data(content.utf8)
        do {
            // 同目录临时文件 + 原子替换：失败不会留下半截文件，也不毁掉原文件
            try AtomicFile.write(data, to: u)
        } catch {
            return "error: 写入 \(path) 失败：\(error.localizedDescription)"
        }
        // 读回核对，不确认成功就不报成功
        guard let back = try? Data(contentsOf: u), back == data else {
            return "error: 写入 \(path) 后校验不一致，未确认成功"
        }
        return "已写入 \(path)（\(content.count) 字符）"
    }

    /// 在文件树里搜关键词
    func search(_ keyword: String, path: String, maxHits: Int) -> String {
        guard let root = resolve(path) else { return "error: 无效路径或符号链接" }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else {
            return "error: 路径不存在 \(path)"
        }

        var hits: [String] = []
        let limit = max(1, min(maxHits, 200))

        func scan(_ u: URL, rel: String) {
            guard (try? fm.destinationOfSymbolicLink(atPath: u.path)) == nil, hits.count < limit else { return }
            var fdir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &fdir) else { return }
            if fdir.boolValue {
                let items = (try? fm.contentsOfDirectory(
                    at: u, includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles])) ?? []
                for i in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    scan(i, rel: rel.isEmpty ? i.lastPathComponent
                                             : rel + "/" + i.lastPathComponent)
                    if hits.count >= limit { return }
                }
                return
            }
            guard let size = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                  size > 0, size < 2_000_000,
                  let text = try? String(contentsOf: u, encoding: .utf8) else { return }
            for (i, line) in text.components(separatedBy: "\n").enumerated() {
                if line.localizedCaseInsensitiveContains(keyword) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    hits.append("\(rel):\(i + 1): \(trimmed.prefix(160))")
                    if hits.count >= limit { return }
                }
            }
        }

        scan(root, rel: "")
        if hits.isEmpty { return "没有匹配「\(keyword)」" }
        return "\(hits.count) 条匹配：\n" + hits.joined(separator: "\n")
    }

    /// 精确替换文件内容
    func edit(_ path: String, old: String, new: String, all: Bool) -> String {
        guard let u = resolve(path) else { return "error: 无效路径或符号链接" }
        guard var text = try? String(contentsOf: u, encoding: .utf8) else {
            return "error: 读不到 \(path)"
        }
        guard !old.isEmpty else { return "error: old 不能为空" }

        let total = text.components(separatedBy: old).count - 1
        guard total > 0 else {
            return "error: 没找到要替换的文本（要完全一致，包括空格和换行）"
        }

        if all {
            text = text.replacingOccurrences(of: old, with: new)
        } else if let r = text.range(of: old) {
            text.replaceSubrange(r, with: new)
        }

        do {
            try AtomicFile.write(Data(text.utf8), to: u)
        } catch {
            return "error: 写入 \(path) 失败：\(error.localizedDescription)"
        }
        guard let back = try? String(contentsOf: u, encoding: .utf8), back == text else {
            return "error: 写入 \(path) 后校验不一致，未确认成功"
        }
        return "已替换 \(all ? total : 1) 处，文件现在 \(text.count) 字符"
    }

    /// 联网搜索（Bing 移动版页面解析）
    func webSearch(_ query: String, limit: Int) async -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return "error: 缺少 query" }
        if let u = URL(string: q), let scheme = u.scheme?.lowercased(),
           ["https", "http"].contains(scheme), u.host != nil {
            return await webRead(["url": q])
        }
        return await SearchBackend.search(q, limit: min(10, max(1, limit)))
    }

    // MARK: HTTP

    private func http(_ args: [String: Any]) async -> String {
        guard let s = args["url"] as? String, let url = URL(string: s) else {
            return "error: url 无效"
        }
        var req = URLRequest(url: url)
        req.httpMethod = (args["method"] as? String ?? "GET").uppercased()
        req.timeoutInterval = 45
        if let h = args["headers"] as? String,
           let d = h.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: String] {
            for (k, v) in obj { req.setValue(v, forHTTPHeaderField: k) }
        }
        if let b = args["body"] as? String { req.httpBody = Data(b.utf8) }

        do {
            let (data, resp) = try await LumoNetworkPolicy.session(scope:"web").data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            var text = String(data: data.prefix(20000), encoding: .utf8)
                ?? "(二进制 \(data.count) 字节)"
            if data.count > 20000 { text += "\n…(截断)" }
            return "HTTP \(code)\n\(text)"
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    // MARK: JavaScriptCore

    nonisolated private static func jsEvalSync(_ code: String) -> String {
        guard let ctx = JSContext() else { return "error: 无法创建 JS 上下文" }
        var errOut = ""
        ctx.exceptionHandler = { _, ex in errOut = ex?.toString() ?? "unknown" }

        // JSCore 脚本同步运行，不能在这里用 semaphore 等网络，否则会阻塞工具执行器。
        // 联网请显式调用 async http_request 工具；保留 httpGet 名称仅为兼容旧脚本并明确报错。
        let httpGet: @convention(block) (String) -> String = { _ in
            "error: 同步 httpGet 已禁用，请改用 Lumo http_request 工具；JSCore 中禁止阻塞等待网络。"
        }
        ctx.setObject(httpGet, forKeyedSubscript: "httpGet" as NSString)

        // 注入 console
        let logBlock: @convention(block) (String) -> Void = { s in
            Task { @MainActor in Console.shared.append(.output, s) }
        }
        let console = JSValue(newObjectIn: ctx)
        console?.setObject(logBlock, forKeyedSubscript: "log" as NSString)
        ctx.setObject(console, forKeyedSubscript: "console" as NSString)

        let r = ctx.evaluateScript(code)
        if !errOut.isEmpty { return "JS error: \(errOut)" }
        if let r = r, !r.isUndefined {
            return r.toString() ?? "undefined"
        }
        return "(无返回值)"
    }

    // MARK: 余额

    private func balance(_ args: [String: Any]) async -> String {
        let key: String
        let base: String
        if let k = args["key"] as? String, !k.isEmpty {
            key = k
            base = args["base_url"] as? String ?? "https://api.deepseek.com"
        } else {
            let p = await MainActor.run { AppState.shared.current }
            guard let p = p else { return "error: 未配置 provider" }
            key = await MainActor.run { AppState.shared.apiKey(for: p) }
            base = p.baseURL
        }
        do {
            let r = try await LLMService.shared.deepseekBalance(key: key, baseURL: base)
            if r.infos.isEmpty { return "余额: 无数据 (available=\(r.available))" }
            return r.infos.map {
                "\($0.currency) 总余额 \($0.total)（赠金 \($0.granted) / 充值 \($0.toppedUp)）"
            }.joined(separator: "\n") + "\n可用: \(r.available ? "是" : "否")"
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    // MARK: 网页

    private func webRead(_ args: [String: Any]) async -> String {
        guard let raw = args["url"] as? String,
              var s = raw.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
              let u = URL(string: s) else {
            return "error: url 无效"
        }
        _ = s
        var req = URLRequest(url: u)
        req.timeoutInterval = 30
        req.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent")

        do {
            let (d, resp) = try await LumoNetworkPolicy.session(scope:"web").data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard let html = String(data: d, encoding: .utf8) else {
                return "error: 无法解码（HTTP \(code)）"
            }
            let limit = args["max_chars"] as? Int ?? 8000
            let text = Self.stripHTML(html)
            return "HTTP \(code)\n\(String(text.prefix(limit)))"
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    static func stripHTML(_ html: String) -> String {
        var s = html
        let patterns: [(String, String)] = [
            ("<script[^>]*>[\\s\\S]*?</script>", " "),
            ("<style[^>]*>[\\s\\S]*?</style>", " "),
            ("<!--[\\s\\S]*?-->", " "),
            ("<[^>]+>", " ")
        ]
        for (pat, rep) in patterns {
            s = s.replacingOccurrences(of: pat, with: rep,
                                       options: .regularExpression)
        }
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<",
                        "&gt;": ">", "&quot;": "\"", "&#39;": "'"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        s = s.replacingOccurrences(of: "\\s+", with: " ",
                                   options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 子 agent

    private func spawnSub(_ args: [String: Any]) async -> String {
        let title = args["title"] as? String ?? "子任务"
        guard let prompt = args["prompt"] as? String, !prompt.isEmpty else {
            return "error: 缺少 prompt"
        }
        let raw = args["tools"] as? String ?? ""
        let allowed = raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let rounds = ToolRounds.configured
        let wait = args["wait"] as? Bool ?? true

        var t = SubTask.delegated(title: title, prompt: prompt, tools: raw)
        t.parentRun = RunScope.id
        t.allowedTools = AgentAuditKit.requestedTools(raw)
        t.maxRounds = rounds
        if let re = args["reasoning"] as? String, !re.isEmpty {
            t.reasoningEffort = ReasoningEffortCatalog.sanitizeWord(re)
        }
        if let tb = args["thinking_budget"] as? Int, tb > 0 {
            t.thinkingBudget = tb
        }

        let id = await MainActor.run { SubAgentPool.shared.submit(t) }

        if !wait {
            return "已派发「\(title)」id=\(id.uuidString.prefix(8))（用 subagent_wait 收集）"
        }
        return await waitOne(id)
    }

    private func waitOne(_ id: UUID) async -> String {
        for _ in 0..<600 {
            if Task.isCancelled { return "error: 已取消等待" }
            let t = await MainActor.run {
                SubAgentPool.shared.tasks.first { $0.id == id }
            }
            guard let t = t else { return "error: 任务不存在" }
            switch t.state {
            case .done, .failed, .cancelled: return format(t)
            default: try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
        return "error: 等待超时"
    }

    private func format(_ t: SubTask) -> String {
        let secs = String(format: "%.1f", t.elapsed)
        return "[\(t.title)] \(t.state.rawValue) · \(secs)s\n\(t.auditSummary)\n\(t.result)"
    }

    private func waitSubs(_ ids: String) async -> String {
        let prefixes = ids.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }

        let target = await MainActor.run {
            SubAgentPool.shared.tasks.filter { t in
                prefixes.isEmpty ||
                prefixes.contains { t.id.uuidString.lowercased().hasPrefix($0) }
            }
        }
        guard !target.isEmpty else { return "没有匹配的子 agent 任务" }

        var out: [String] = []
        for t in target {
            out.append(await waitOne(t.id))
        }
        return out.joined(separator: "\n\n")
    }

    private func listSubs() async -> String {
        let all = await MainActor.run { SubAgentPool.shared.tasks }
        guard !all.isEmpty else { return "暂无子 agent 任务" }
        return all.map {
            let secs = String(format: "%.0f", $0.elapsed)
            return "\($0.id.uuidString.prefix(8))  \($0.state.rawValue)  \(secs)s  \($0.title)\n\($0.auditSummary)"
        }.joined(separator: "\n")
    }

    // MARK: 天气

    private func weatherLookup(_ city: String) async -> String {
        let c = city.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else { return "error: 缺少 city" }
        let enc = c.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? c
        guard let u = URL(string: "https://wttr.in/\(enc)?format=j1&lang=zh") else {
            return "error: 地址无效"
        }
        var req = URLRequest(url: u)
        req.timeoutInterval = 20
        req.setValue("curl/8.4.0", forHTTPHeaderField: "User-Agent")

        guard let (d, _) = try? await LumoNetworkPolicy.session(scope:"web").data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { return "error: 天气服务暂时不可用，稍后再试" }

        var out: [String] = []
        if let cur = (obj["current_condition"] as? [[String: Any]])?.first {
            let temp = cur["temp_C"] as? String ?? "?"
            let feels = cur["FeelsLikeC"] as? String ?? "?"
            let desc = ((cur["lang_zh"] as? [[String: Any]])?.first?["value"] as? String)
                ?? ((cur["weatherDesc"] as? [[String: Any]])?.first?["value"] as? String)
                ?? ""
            let hum = cur["humidity"] as? String ?? "?"
            let wind = cur["windspeedKmph"] as? String ?? "?"
            out.append("\(c) 现在：\(desc) \(temp)°C（体感 \(feels)°C）")
            out.append("湿度 \(hum)% · 风速 \(wind) km/h")
        }

        if let days = obj["weather"] as? [[String: Any]] {
            out.append("")
            for d0 in days.prefix(3) {
                let date = d0["date"] as? String ?? ""
                let maxT = d0["maxtempC"] as? String ?? "?"
                let minT = d0["mintempC"] as? String ?? "?"
                let hourly = d0["hourly"] as? [[String: Any]] ?? []
                let desc = ((hourly.first?["lang_zh"] as? [[String: Any]])?.first?["value"] as? String)
                    ?? ((hourly.first?["weatherDesc"] as? [[String: Any]])?.first?["value"] as? String)
                    ?? ""
                out.append("\(date)  \(desc)  \(minT)~ \(maxT)°C")
            }
        }
        return out.isEmpty ? "没查到 \(c) 的天气" : out.joined(separator: "\n")
    }

    // MARK: 其他

    @MainActor private static func clip(_ args: [String: Any]) -> String {
        let act = args["action"] as? String ?? "read"
        if act == "write" {
            guard let t = args["text"] as? String else { return "error: 写剪贴板需要 text" }
            UIPasteboard.general.string = t
            return "已写入剪贴板"
        }
        guard act == "read" else { return "error: action 仅支持 read 或 write" }
        let s = UIPasteboard.general.string ?? ""
        return s.isEmpty ? "(剪贴板为空)" : s
    }

    private func deviceInfo() -> String {
        let d = UIDevice.current
        let free = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        let gb = Double(free ?? 0) / 1_073_741_824
        return """
        device: \(d.model) / \(d.name)
        system: \(d.systemName) \(d.systemVersion)
        app: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
        free: \(String(format: "%.1f", gb)) GB
        workdir: \(workRoot.lastPathComponent)
        """
    }
}

// MARK: - 语音

final class Speech {
    static let shared = Speech()
    private let synth = AVSpeechSynthesizer()
    func say(_ t: String) {
        let u = AVSpeechUtterance(string: t)
        u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        u.rate = 0.5
        synth.speak(u)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
    }

    var isSpeaking: Bool { synth.isSpeaking }
}
