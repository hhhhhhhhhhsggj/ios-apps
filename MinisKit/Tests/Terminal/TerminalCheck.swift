import Foundation

// AI 终端小窗的纯 Foundation 自检（不依赖 SwiftUI / UIKit）。
// 只覆盖 Core/TerminalTrace.swift 的投影、引擎识别、默认脱敏与实时键规则。
//
//   xcrun --sdk macosx swiftc -parse-as-library \
//     MinisKit/Core/Models.swift MinisKit/Core/RunCheckpoint.swift \
//     MinisKit/Core/TerminalTrace.swift Tests/Terminal/TerminalCheck.swift \
//     -o /tmp/lumo-terminal && /tmp/lumo-terminal

@main struct TerminalCheck {

    static func expect(_ cond: Bool, _ msg: String) {
        precondition(cond, msg)
    }

    static func main() async throws {
        // MARK: 1. 实时通道键：owner + ":" + call，TaskLocal 只在本任务树里可见

        let owner = UUID()
        let key = LiveTraceScope.key(owner, "call_1")
        expect(key == owner.uuidString + ":call_1", "键格式应为 owner:call")
        expect(LiveTraceScope.key == nil, "没有设置时 TaskLocal 应为 nil")

        await LiveTraceScope.$key.withValue("outer") {
            expect(LiveTraceScope.key == "outer", "withValue 内应读到自己的键")
            await Task { expect(LiveTraceScope.key == "outer", "子任务应继承父任务的键") }.value
            await LiveTraceScope.$key.withValue("inner") {
                expect(LiveTraceScope.key == "inner", "嵌套内层应读到自己的键")
            }
            expect(LiveTraceScope.key == "outer", "退出内层应恢复外层")
        }
        expect(LiveTraceScope.key == nil, "退出 withValue 后应恢复 nil")

        // 两个并发子任务各自带键，互不覆盖（ToolBatch.run 就是这样并行下发）
        await withTaskGroup(of: String.self) { group in
            group.addTask { await LiveTraceScope.$key.withValue("worker-a") { LiveTraceScope.key ?? "" } }
            group.addTask { await LiveTraceScope.$key.withValue("worker-b") { LiveTraceScope.key ?? "" } }
            var seen = Set<String>()
            for await v in group { seen.insert(v) }
            expect(seen == ["worker-a", "worker-b"], "并发调用的键必须各自独立：\(seen)")
        }

        // MARK: 2. 工具识别：linux_exec = iSH · Alpine Linux；console_exec = 内置终端

        expect(TerminalTrace.executables.contains("linux_exec"), "linux_exec 必须算终端工具")
        expect(TerminalTrace.executables.contains("console_exec"), "console_exec 仍是终端工具")
        expect(TerminalTrace.executables.contains("python_exec"), "python_exec 仍是终端工具")

        let linux = ToolCall(id: "c1", name: "linux_exec", arguments: #"{"command":"apk add jq"}"#)
        let console = ToolCall(id: "c2", name: "console_exec", arguments: #"{"command":"ls work/"}"#)
        let py = ToolCall(id: "c3", name: "python_exec", arguments: #"{"code":"print(1+1)"}"#)
        let clip = ToolCall(id: "c4", name: "clipboard",
                            arguments: #"{"action":"write","text":"银行卡 6222 0000 1234"}"#)

        expect(TerminalTrace.display(linux) == "$ apk add jq", "linux_exec 应识别并显示 command 参数")
        expect(TerminalTrace.display(console) == "$ ls work/", "console_exec 应显示 command 参数")
        expect(TerminalTrace.display(py) == ">>> print(1+1)", "python_exec 没有 path 时显示代码")
        expect(!TerminalTrace.display(clip).contains("6222"), "剪贴板写入内容不能出现在请求摘要里")
        expect(TerminalTrace.display(clip).contains("已折叠"), "剪贴板请求只写动作")

        expect(TerminalTrace.isPrivate("clipboard"), "clipboard 必须按私有工具处理")
        expect(TerminalTrace.isPrivate("speak"), "speak 必须按私有工具处理")
        expect(TerminalTrace.isPrivate("read_token"), "名称带 token 的工具默认按私有处理")
        expect(!TerminalTrace.isPrivate("linux_exec"), "linux_exec 不是私有工具")
        expect(!TerminalTrace.isPrivate("fs_read"), "fs_read 不是私有工具")

        // MARK: 3. 会话投影：已返回 / 失败 / 执行中 / 已中断

        var assistant = ChatMessage.assistant("先看下环境")
        assistant.toolCalls = [linux, console, py, clip]

        var shell = ChatMessage(role: .tool, text: "\u{1B}[32mAlpine 3.20\u{1B}[0m\nOK",
                                toolName: "linux_exec", toolCallID: "c1")
        shell.elapsedMS = 420
        var con = ChatMessage(role: .tool, text: "error: command not found: foo",
                              toolName: "console_exec", toolCallID: "c2")
        con.elapsedMS = 12
        var secret = ChatMessage(role: .tool,
                                 text: "sk-1234567890abcdefghijklmnop 卡号 6222000012345678",
                                 toolName: "clipboard", toolCallID: "c4")
        secret.elapsedMS = 3

        // py (c3) 没有回执，但检查点里仍 pending → 执行中
        var point = RunCheckpoint()
        point.messageID = assistant.id
        point.pendingIDs = ["c3"]
        point.pending = ["python_exec"]

        let rows = TerminalTrace.rows([.user("你好"), assistant, shell, con, secret], point: point)
        expect(rows.count == 4, "四条调用都应成行，实际 \(rows.count)")
        expect(rows.map { $0.callID } == ["c1", "c2", "c3", "c4"], "行顺序应与调用顺序一致")

        expect(rows[0].phase == .done, "linux_exec 有正常回执应为已返回")
        expect(rows[0].terminal, "linux_exec 应该是终端行")
        expect(rows[0].engine == "iSH · Alpine Linux", "linux_exec 引擎应为 iSH · Alpine Linux")
        expect(rows[0].elapsed == 420, "耗时来自回执")
        expect(rows[0].owner == assistant.id, "owner 必须是 assistant 消息 ID")
        expect(rows[0].key == LiveTraceScope.key(assistant.id, "c1"), "实时键必须与 LiveTraceScope 对齐")
        expect(rows[0].cleanResult == "Alpine 3.20\nOK", "ANSI 应被清掉，实际 \(rows[0].cleanResult)")
        expect(rows[0].request == "$ apk add jq", "请求应显示真实命令")

        expect(rows[1].phase == .failed, "error: 开头应为失败")
        expect(rows[1].engine == "内置终端", "console_exec 仍是内置终端")

        expect(rows[2].phase == .running, "仍在 pendingIDs 且没有回执应为执行中")
        expect(rows[2].engine == "Python · Pyodide", "python_exec 引擎保持 Pyodide")
        expect(rows[2].elapsed == nil, "执行中没有耗时")
        expect(rows[2].result.isEmpty, "执行中没有落库结果")

        expect(rows[3].secret, "剪贴板行必须标记为私有")
        expect(!rows[3].terminal, "剪贴板不是终端行，默认不进小窗")
        expect(!rows[3].safeResult.contains("sk-123"), "私有工具结果不能进安全文本")
        expect(!rows[3].safeResult.contains("6222"), "私有工具结果不能进安全文本")
        expect(rows[3].safeResult == rows[3].secretNote, "私有工具只给占位说明")

        // 暂停的检查点不算执行中
        var paused = point
        paused.phase = "paused"
        let pausedRows = TerminalTrace.rows([assistant, shell, con, secret], point: paused)
        expect(!pausedRows.contains(where: { $0.phase == .running }), "暂停后不能还显示执行中")

        // 没有回执又不在执行中的调用不能凭空出现
        var orphan = ChatMessage.assistant("")
        orphan.toolCalls = [ToolCall(id: "c9", name: "linux_exec", arguments: #"{"command":"sleep 99"}"#)]
        expect(TerminalTrace.rows([orphan], point: nil).isEmpty, "没有回执的调用不能凭空成行")

        // 用户停止 → 已中断
        let cancelled = TerminalTrace.rows(
            [orphan, ChatMessage(role: .tool, text: "error: 已取消", toolName: "linux_exec", toolCallID: "c9")],
            point: nil)
        expect(cancelled.count == 1 && cancelled[0].phase == .interrupted, "用户停止应标为已中断")

        // 正文里的密钥也要在展示层脱敏
        var leakRun = ChatMessage.assistant("")
        leakRun.toolCalls = [linux]
        let leakRows = TerminalTrace.rows(
            [leakRun, ChatMessage(role: .tool, text: "API_KEY=sk-abcdefghijklmnop123456\nok",
                                  toolName: "linux_exec", toolCallID: "c1")], point: nil)
        expect(leakRows.count == 1, "应有一条记录")
        expect(!leakRows[0].safeResult.contains("sk-abcdefghijklmnop123456"), "终端输出里的密钥也要脱敏")
        expect(leakRows[0].safeResult.contains("[已隐藏"), "脱敏应留标记")
        expect(leakRows[0].cleanResult.contains("sk-abcdefghijklmnop123456"), "原文只留给用户手动展开")

        // 多轮对话：只取 assistant 之后紧跟的 tool 回执（c3 没有回执又不在执行中，跳过）
        let multi = TerminalTrace.rows([assistant, shell, con, secret, leakRun,
                                        ChatMessage(role: .tool, text: "ok", toolName: "linux_exec", toolCallID: "c1")],
                                       point: nil)
        expect(multi.count == 4, "第一轮 3 条（c3 无回执）+ 第二轮 1 条，实际 \(multi.count)")
        expect(multi[0].owner == assistant.id && multi[0].result == shell.text, "第一轮必须保留第一条命令的原始回执")
        expect(multi[0].cleanResult == "Alpine 3.20\nOK", "第一轮终端可见文本应去除 ANSI 控制码")
        expect(multi[3].owner == leakRun.id && multi[3].result == "ok", "第二轮回执属于第二条 assistant")

        // MARK: 4. 默认脱敏

        let maskedKey = TerminalTrace.redact("export DEEPSEEK_API_KEY=sk-1234567890abcdefghijklmnop")
        expect(!maskedKey.contains("1234567890abcdefghijklmnop"), "sk- 密钥必须脱敏")
        expect(maskedKey.contains("已隐藏"), "脱敏后应留下标记")

        let header = TerminalTrace.redact(#"curl -H "Authorization: Bearer abcdefghijklmnop123456" https://api.example.com"#)
        expect(!header.contains("abcdefghijklmnop123456"), "Bearer 令牌必须脱敏")

        let pass = TerminalTrace.redact("password=hunter2\n密码：Lumo@2024")
        expect(!pass.contains("hunter2") && !pass.contains("Lumo@2024"), "口令必须脱敏")

        let url = TerminalTrace.redact("postgres://admin:sup3rs3cret@db.local:5432/app")
        expect(!url.contains("sup3rs3cret"), "URL 里的口令必须脱敏")
        expect(url.contains("db.local"), "URL 主机名保留")

        let pem = TerminalTrace.redact("-----BEGIN RSA PRIVATE KEY-----\nMIIEow\n-----END RSA PRIVATE KEY-----")
        expect(!pem.contains("MIIEow"), "私钥块必须折叠")
        expect(pem.contains("PRIVATE KEY"), "私钥边界保留，方便看出这里有内容被折叠")

        let gh = TerminalTrace.redact("token: ghp_abcdefghijklmnopqrstuvwxyz0123")
        expect(!gh.contains("ghp_abcdefghijklmnopqrstuvwxyz0123"), "ghp_ 令牌必须脱敏")

        let normal = "total 48\ndrwxr-xr-x 3 root root 4096 Jan 1 00:00 work\nAlpine Linux 3.20"
        expect(TerminalTrace.redact(normal) == normal, "普通输出不应被改动")
        let git = "commit 3f2a9c1d5e6b7a8c9d0e1f2a3b4c5d6e7f8a9b0c\nAuthor: Lumo"
        expect(TerminalTrace.redact(git) == git, "普通 git 输出不应被改动")

        // MARK: 5. 清洗与缩略图行

        let dirty = "\u{1B}]0;title\u{07}\u{1B}[1;32mready\u{1B}[0m\r\nline2\t4000\rline3"
        let cleaned = TerminalTrace.clean(dirty)
        expect(cleaned == "ready\nline2\t4000\nline3", "清洗结果不对：\(cleaned)")

        let lines = TerminalTrace.tailLines("one\ntwo\nthree\nfour", count: 3, width: 12)
        expect(lines == ["two", "three", "four"], "末尾三行不对：\(lines)")

        let long = TerminalTrace.tailLines("echo " + String(repeating: "x", count: 40), count: 1, width: 10)
        expect(long.count == 1 && long[0].count == 10 && long[0].hasSuffix("…"), "超宽行应截断成 width 字符：\(long)")

        expect(TerminalTrace.firstLine("\n\n  hello   world  \nnext") == "hello world", "首行压缩空白不对")
        expect(TerminalTrace.redact(TerminalTrace.clean("token=abcdef123456")).contains("[已隐藏]"), "清洗后仍要脱敏")
        expect(TerminalTrace.tailLines("", count: 3, width: 12).isEmpty, "空文本没有行")

        // 缩略图只用脱敏文本：终端输出里的密钥不会出现在小窗屏幕上
        let screen = TerminalTrace.tailLines(TerminalTrace.redact(TerminalTrace.clean("export TOKEN=abcdef987654321\nready")),
                                             count: 3, width: 40)
        expect(!screen.joined(separator: "\n").contains("abcdef987654321"), "缩略图不能出现令牌")

        print("TerminalCheck OK")
    }
}
