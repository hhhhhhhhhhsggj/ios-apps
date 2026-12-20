import Foundation

// MARK: - 审计模型

/// 审计结论只有三种口径：静态能看出来的（可检测到）、静态看确实没有的（未检测到）、
/// 静态看不出来的（未知）。没有依据的能力一个都不写。
enum AuditLevel: String, Codable {
    case detected
    case none
    case unknown

    var label: String {
        switch self {
        case .detected: return "可检测到"
        case .none: return "未检测到"
        case .unknown: return "未知"
        }
    }

    /// 给界面用的符号
    var symbol: String {
        switch self {
        case .detected: return "exclamationmark.triangle.fill"
        case .none: return "checkmark.circle"
        case .unknown: return "questionmark.circle"
        }
    }
}

struct AuditItem: Identifiable, Hashable {
    var id: String { title + "|" + detail }
    var title: String
    var level: AuditLevel
    var detail: String
}

/// 一个插件工具静态扫出来的事实
struct ToolCapability: Identifiable, Hashable {
    var id: String { toolName }
    var toolName: String
    /// httpGet / httpPost 调用次数（静态）
    var networkCallCount: Int = 0
    /// 调用参数以字面量开头的次数
    var literalCallCount: Int = 0
    /// 参数里用 + 拼字符串的次数（运行时 URL 不是固定值）
    var dynamicCallCount: Int = 0
    /// 静态可见主机
    var hosts: [String] = []
    /// 用了变量/参数拼 URL（运行时主机看不到全貌）
    var dynamicHost: Bool = false
    /// 浏览器联网接口（环境没注入，只会报错）
    var undeclaredNetwork: [String] = []
    /// 文件读写相关字样（环境没注入，只会报错）
    var fileAPI: [String] = []
    /// 动态代码/定时器
    var dynamicCode: [String] = []
    /// 系统 API 字样
    var systemAPI: [String] = []
    /// 脚本是否为空
    var emptyScript: Bool = false
}

/// 审计输入：只要名字和脚本文本，不依赖 Plugin 模型，方便独立编译与测试。
struct AuditToolInput: Hashable {
    var name: String
    var script: String
}

struct PluginAuditReport {
    var pluginName: String
    var version: String
    /// 向模型暴露的工具（插件级）
    var exposure: AuditItem
    var tools: [ToolCapability]
    var hosts: [String]
    var dynamicHosts: Bool
    /// JS 超时看门狗的实际状态（不是「理论上应该有」）
    var watchdog: AuditItem
}

// MARK: - 插件能力审计

enum PluginAudit {

    /// PluginRunner 真实注入给脚本的东西。这里必须和 Plugin.swift 里 ctx.setObject 对得上。
    static let injected: [String] = ["args", "httpGet(url)",
                                     "httpPost(url, body, contentType)",
                                     "toBase64(s)", "fromBase64(s)",
                                     "console.log(s)"]

    static let sandboxFact = "插件脚本跑在 JavaScriptCore（JSContext）里，不挂任何原生桥。注入的只有："
        + injected.joined(separator: "、") + "。没有文件、套接字、剪贴板、定位、通知或系统 API。"

    /// 本地插件的权限边界（写实，不夸大也不缩小）
    static let boundary = "本地插件不是「受限权限」，而是「能力很窄」：它读不到也写不了本机文件（运行环境里根本没有文件 API），不发 DNS/套接字请求以外的网络动作——联网只有 httpGet/httpPost 两个同步入口（只允许 http/https，file:// 等其它 scheme 直接拒绝，返回空）。单向限制之外别无所加：只要 URL 是它自己拼的，它就能把 args 里的内容发到任意主机。插件不能调内置工具、不能改 App 设置；超时后该次调用被中止，连续失败 3 次会被本次运行暂停交给模型。"

    /// DSH 插件与 Lumo 本地插件不在同一个边界里
    static let dshBoundary = "DSH 插件与本地插件不是一套边界：DSH 插件由 Node 宿主（dsh-host.mjs）在同一个 Node 进程里 require，是真实 Node 模块——能读写 App 沙盒内的文件、发起任意网络请求、加载 npm 依赖，Lumo 不做系统调用拦截。我们只能核对静态可见的部分：安装包清单（package.json 的 exports / dsh.client）、浏览器入口文件是否存在、宿主注册了哪些 dsh_ 工具名。包内动态 require、子进程、运行时网络目标都看不到，属于未知。这不是权限系统，只是能力登记。"

    // MARK: 正则扫描

    private static func regexMatches(_ pattern: String, in text: String, group: Int = 0) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let ns = text as NSString
        let all = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [String] = []
        for m in all {
            let r = m.range(at: group)
            guard r.location != NSNotFound else { continue }
            out.append(ns.substring(with: r))
        }
        return out
    }

    private static func uniqueSorted(_ a: [String]) -> [String] {
        Array(Set(a)).sorted()
    }

    /// 数出参数里用 `+` 拼 URL 的调用（按括号配对扫，不会被 encodeURIComponent(...) 里的右括号骗到）
    static func concatenatedCallCount(in script: String) -> Int {
        guard let re = try? NSRegularExpression(pattern: #"\b(?:httpGet|httpPost)\s*\("#) else { return 0 }
        let ns = script as NSString
        var count = 0
        for m in re.matches(in: script, range: NSRange(location: 0, length: ns.length)) {
            var i = m.range.location + m.range.length
            var depth = 1
            var segment = ""
            while i < ns.length && depth > 0 {
                let ch = ns.character(at: i)
                if ch == 40 { depth += 1 } else if ch == 41 { depth -= 1 }
                if depth > 0 { segment += ns.substring(with: NSRange(location: i, length: 1)) }
                i += 1
            }
            if segment.contains("+") { count += 1 }
        }
        return count
    }

    /// 静态扫一个工具的脚本
    static func capability(name: String, script: String) -> ToolCapability {
        var cap = ToolCapability(toolName: name)
        if script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cap.emptyScript = true
            return cap
        }

        let calls = regexMatches(#"\b(?:httpGet|httpPost)\s*\("#, in: script)
        cap.networkCallCount = calls.count
        cap.literalCallCount = regexMatches(#"\b(?:httpGet|httpPost)\s*\(\s*['"]"#, in: script).count
        cap.dynamicCallCount = concatenatedCallCount(in: script)
        cap.dynamicHost = cap.dynamicCallCount > 0

        var hosts: [String] = []
        for raw in regexMatches(#"https?://[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]+"#, in: script) {
            var url = raw.trimmingCharacters(in: CharacterSet(charactersIn: "'\",;.)"))
            while url.hasSuffix(")") || url.hasSuffix("'") || url.hasSuffix("\"") {
                url.removeLast()
            }
            if let h = URL(string: url)?.host, !h.isEmpty { hosts.append(h) }
        }
        cap.hosts = uniqueSorted(hosts)

        cap.undeclaredNetwork = uniqueSorted(
            regexMatches(#"\b(fetch|XMLHttpRequest|WebSocket|EventSource|importScripts|sendBeacon)\b"#, in: script))
        cap.fileAPI = uniqueSorted(
            regexMatches(#"\b(fs_read|fs_write|fs_edit|fs_list|fs_delete|readFile|readFileSync|writeFile|writeFileSync|require|FileManager|NSFileManager|localStorage|sqlite3)\b"#, in: script))
        cap.dynamicCode = uniqueSorted(
            regexMatches(#"\b(eval|Function|setTimeout|setInterval)\b"#, in: script))
        cap.systemAPI = uniqueSorted(
            regexMatches(#"\b(clipboard|navigator|geolocation|Notification|webkit|UIApplication)\b"#, in: script))
        return cap
    }

    // MARK: 把一份扫描结果说成人话

    static func items(for cap: ToolCapability) -> [AuditItem] {
        var out: [AuditItem] = []

        if cap.emptyScript {
            out.append(AuditItem(title: "脚本", level: .none,
                                 detail: "这个工具的 script 是空的，调用时只会返回「插件没有返回值」，什么都不会做。"))
            return out
        }

        // 联网
        var netDetail: [String] = []
        var netLevel: AuditLevel = .none
        if cap.networkCallCount > 0 {
            netLevel = .detected
            netDetail.append("脚本里有 \(cap.networkCallCount) 处 httpGet/httpPost 调用。")
            if !cap.hosts.isEmpty {
                netDetail.append("出现在脚本里的字面量主机：" + cap.hosts.joined(separator: "、") + "。")
            }
            if cap.dynamicHost {
                netDetail.append("其中 \(cap.dynamicCallCount) 处用变量/参数拼 URL，运行时真正访问哪个主机、带什么参数，静态看不出来（未知）。")
                out.append(AuditItem(title: "联网目标（动态）", level: .unknown,
                                     detail: "URL 由变量或参数拼接，静态只能证明「会联网」，不能列出目标主机。"))
            }
        }
        if !cap.undeclaredNetwork.isEmpty {
            netLevel = .detected
            netDetail.append("脚本里还出现了 " + cap.undeclaredNetwork.joined(separator: "、")
                             + "：这些浏览器接口沙盒没有注入，调用会直接抛 ReferenceError，不会真的联网。")
        }
        if cap.networkCallCount == 0 && cap.undeclaredNetwork.isEmpty {
            netDetail.append("没有出现 httpGet/httpPost/fetch/XMLHttpRequest 等联网调用（静态扫描）。")
        }
        out.append(AuditItem(title: "联网", level: netLevel, detail: netDetail.joined(separator: "")))

        // 读
        if cap.fileAPI.isEmpty {
            out.append(AuditItem(title: "读本地文件", level: .none,
                                 detail: "运行环境没有注入任何文件 API，这个工具读不到 work/、Documents 或 App 沙盒里的任何文件。"))
        } else {
            out.append(AuditItem(title: "读本地文件", level: .detected,
                                 detail: "脚本里出现了 " + cap.fileAPI.joined(separator: "、")
                                 + " 这类字样，但环境没有注入对应 API，这些调用只会报错失败——它依然读不到本机文件。字样本身说明作者以为能读写文件，按不可信处理。"))
        }

        // 写
        out.append(AuditItem(title: "写 / 副作用", level: .none,
                             detail: "没有文件、剪贴板、通知、系统设置写入接口。脚本能对外留下的东西只有返回值（超过 20000 字符会截断并注明）和 console.log 里那几行 [plugin] 文本。"))

        // 动态代码
        if cap.dynamicCode.isEmpty {
            out.append(AuditItem(title: "动态代码", level: .none,
                                 detail: "没有出现 eval / Function / setTimeout / setInterval 字样（只能证明字面上没有，不能证明运行时行为）。"))
        } else {
            out.append(AuditItem(title: "动态代码", level: .unknown,
                                 detail: "脚本里出现了 " + cap.dynamicCode.joined(separator: "、")
                                 + "：运行时拼出来的代码能做什么，静态看不出来。"))
        }

        // 系统 API
        if !cap.systemAPI.isEmpty {
            out.append(AuditItem(title: "系统能力", level: .detected,
                                 detail: "脚本里出现了 " + cap.systemAPI.joined(separator: "、")
                                 + "：沙盒没有注入，调用只会失败。"))
        }
        return out
    }

    // MARK: 插件级报告

    static func report(name: String, version: String, tools: [AuditToolInput],
                       canAbortScript: Bool = false,
                       timeoutSeconds: Double = 45) -> PluginAuditReport {
        let caps = tools.map { capability(name: $0.name, script: $0.script) }
        var hosts: [String] = []
        for c in caps { hosts += c.hosts }
        let dynamic = caps.contains { $0.dynamicHost }
        let exposure: AuditItem
        if tools.isEmpty {
            exposure = AuditItem(title: "暴露给模型的工具", level: .none,
                                 detail: "没有工具：这个插件不会被注册，模型看不到它。")
        } else {
            exposure = AuditItem(title: "暴露给模型的工具",
                                 level: .detected,
                                 detail: "\(tools.count) 个：" + tools.map { $0.name }.joined(separator: "、")
                                 + "。开关打开且未被暂停时，模型可以直接调用它们；每个调用都按插件工具默认权限（只读模式下不执行）。")
        }
        let wd: AuditItem
        if canAbortScript {
            wd = AuditItem(title: "脚本超时保护", level: .detected,
                           detail: "已启用：单次执行超过 \(Int(timeoutSeconds)) 秒由 JavaScriptCore 中止，返回超时错误，不影响其它插件。httpGet/httpPost 各自另有 30 秒等待上限。")
        } else {
            wd = AuditItem(title: "脚本超时保护", level: .unknown,
                           detail: "只有调用方超时：单次执行超过 \(Int(timeoutSeconds)) 秒，这次调用立刻返回超时错误，对话和其它插件不被拖住；但本机没有可用的 JS 中止接口（JavaScriptCore 公开 API 没这个能力），被丢下的脚本线程要自己跑完才退——死循环会占着一个后台线程直到 App 退出，重启 App 才能清掉。httpGet/httpPost 各自另有 30 秒等待上限。")
        }
        return PluginAuditReport(pluginName: name, version: version,
                                 exposure: exposure, tools: caps, hosts: uniqueSorted(hosts),
                                 dynamicHosts: dynamic, watchdog: wd)
    }
}

// MARK: - 技能审计

/// 技能是纯 Markdown 提示词包：它自己不执行任何东西，只能「让模型去做」。
/// 因此这里只报「正文里提到了哪些工具」，提到 ≠ 会执行；没提到 ≠ 不会用（未知）。
enum SkillAudit {

    static let readTools: [String] = ["fs_read", "fs_list", "fs_search", "fs_tree", "fs_stat",
                                      "web_read", "web_search", "web_to_markdown",
                                      "github_search", "github_file", "github_project",
                                      "memo_find", "todo_list", "reminder_list", "calendar_list",
                                      "plugin_list", "skill_read", "skill_list", "memory_get",
                                      "browser_text", "image_info", "ocr", "http_request",
                                      "device_info", "cli_list", "cli_run", "fs_read_many"]

    static let writeTools: [String] = ["fs_write", "fs_edit", "fs_delete", "fs_move", "fs_copy", "fs_mkdir",
                                       "skill_write", "plugin_write", "memo_save",
                                       "todo_add", "todo_done", "calendar_add", "reminder_add",
                                       "notify", "speak", "ai_say", "share_file", "install_app",
                                       "script_run", "console_exec", "python_exec", "js_eval",
                                       "browser_click", "browser_type", "spawn_subagent",
                                       "clipboard", "download_file", "open_url",
                                       "weather", "location", "deepseek_balance", "currency"]

    static func mentioned(_ names: [String], in text: String) -> [String] {
        var out: [String] = []
        for n in names {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: n) + "\\b"
            if let re = try? NSRegularExpression(pattern: pattern),
               re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil {
                out.append(n)
            }
        }
        return out.sorted()
    }

    static func items(body: String, desc: String = "") -> [AuditItem] {
        let text = desc + "\n" + body
        let reads = mentioned(readTools, in: text)
        let writes = mentioned(writeTools, in: text)
        let isExternal = desc.lowercased().contains("http://") || desc.lowercased().contains("https://")

        var out: [AuditItem] = []
        out.append(AuditItem(title: "执行方式", level: .detected,
                             detail: "技能是纯文本提示词包（SKILL.md），自己不跑代码、不联网。模型用 skill_read 读到它之后，由模型按里面的文字去调工具——能不能调、调到哪一步由当时的工具权限等级决定。"))

        if reads.isEmpty {
            out.append(AuditItem(title: "读到本机/网络数据", level: .none,
                                 detail: "正文里没有出现读类工具名（如 fs_read、web_read、http_request）。"))
        } else {
            out.append(AuditItem(title: "读到本机/网络数据", level: .detected,
                                 detail: "正文提到：" + reads.joined(separator: "、") + "。说明它会引导模型用这些工具读内容。"))
        }

        if writes.isEmpty {
            out.append(AuditItem(title: "写入 / 对外发送", level: .none,
                                 detail: "正文里没有出现写类工具名（如 fs_write、fs_edit、script_run、python_exec）。"))
        } else {
            out.append(AuditItem(title: "写入 / 对外发送", level: .detected,
                                 detail: "正文提到：" + writes.joined(separator: "、") + "。这些工具会改文件、跑代码或对外发内容，实际执行仍受权限等级约束。"))
        }

        out.append(AuditItem(title: "正文外的行为", level: .unknown,
                             detail: "文字没提到的工具也可能被模型「视情况」选用；技能目录里附带的其它文件（脚本、模板）也只在模型主动读它们时才起作用，这里不逐个判定。"))
        if isExternal {
            out.append(AuditItem(title: "外部链接", level: .detected,
                                 detail: "说明里带 http(s) 链接，打开时是浏览器访问，不是技能自己在联网。"))
        }
        return out
    }

    static let boundary = "技能和插件的边界不同：技能只是提示词文本，没有运行环境也没有额外能力；它能做的事完全等于「模型拿现有工具能做到的事」。所以技能的风险是「绕不过权限等级，但可能诱导模型做多余操作」，不是越权。"
}

// MARK: - 使用说明汇总（界面用）

enum CapabilityReadme {
    static let detectable = "能静态看到并写进这里的：插件脚本里出现的 httpGet/httpPost 调用与字面量主机、有没有文件/系统 API 字样、有没有 eval 之类动态代码、向模型暴露了哪些工具名、技能正文里提到哪些工具名、DSH 包的清单/入口文件/宿主注册的工具名。"
    static let unknown = "看不到、一律写「未知」的：变量拼出来的 URL 主机、eval 拼出来的代码、DSH 包内动态 require 与子进程、以及脚本在运行时按返回值临时决定的行为。"
    static let noAutoDelete = "空草稿和失败文件都只列出来，删不删、删哪个由你点；任何删除前都会先把原文件存进版本记录，回滚/恢复也在同一处。"
}
