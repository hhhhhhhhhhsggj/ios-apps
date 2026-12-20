import Foundation

// 子任务最小授权 / 审计 / 记忆精确删除的行为自检。
// 只依赖 Foundation，CI 里可单独编译：
//   xcrun --sdk macosx swiftc -parse-as-library \
//     MinisKit/Core/AgentAudit.swift MinisKit/Core/MemoryEdit.swift \
//     Tests/Agents/AgentAuditCheck.swift -o /tmp/lumo-agent-audit && /tmp/lumo-agent-audit

@main struct AgentAuditCheck {

    static func entryID(scope: String, heading: String, text: String, seq: Int) -> String {
        let key = scope + "\u{1}" + heading + "\u{1}" + text
        return "\(scope)#\(MemoryEdit.fnv1a(key))#\(seq)"
    }

    static func expect(_ cond: Bool, _ msg: String) {
        precondition(cond, msg)
    }

    static func main() throws {
        // MARK: 1. 默认最小只读白名单
        let all = AgentAuditKit.defaultReadOnly + [
                   "fs_write", "fs_edit", "fs_delete", "spawn_subagent", "subagent_wait",
                   "python_exec", "console_exec", "script_run", "install_app", "ask_user", "dsh_web_open",
                   "plugin_call", "browser_navigate", "http_request", "download_file"]
        let permitted = Set(all)
        let readOnlyPlan = AgentAuditKit.plan(requested: [], candidates: all, permitted: permitted)
        expect(readOnlyPlan.tools == AgentAuditKit.defaultReadOnly,
               "未申请工具时应恰好是默认最小只读白名单")
        expect(readOnlyPlan.tools.allSatisfy { !AgentAuditKit.isBlocked($0) }, "白名单里不能有禁用工具")
        expect(readOnlyPlan.policy.contains("最小只读"), "策略应说明最小只读")
        expect(!readOnlyPlan.tools.contains("fs_write") && !readOnlyPlan.tools.contains("fs_edit"),
               "默认不能写文件")
        expect(Set(AgentAuditKit.defaultReadOnly).count == AgentAuditKit.defaultReadOnly.count, "白名单不能重复")
        for n in ["fs_write", "fs_edit", "fs_delete", "fs_move", "fs_copy", "fs_mkdir", "download_file",
                  "spawn_subagent", "subagent_wait", "subagent_list", "ask_user", "install_app"] {
            expect(!AgentAuditKit.defaultReadOnly.contains(n), "默认白名单不能包含 \(n)")
        }

        // MARK: 2. 递归与绕权一律禁用
        for n in ["spawn_subagent", "subagent_wait", "subagent_list", "ask_user", "install_app", "ai_say",
                  "open_url", "python_exec", "js_eval", "script_run", "console_exec", "download_file",
                  "fs_delete", "fs_move", "fs_copy", "fs_mkdir", "clipboard", "http_request",
                  "memory_write", "skill_write", "plugin_write", "notify", "speak",
                  "dsh_web_open", "plugin_anything", "browser_navigate", "browser_click", "pub_x"] {
            expect(AgentAuditKit.isBlocked(n), "\(n) 必须被禁用")
        }
        expect(!AgentAuditKit.isBlocked("fs_read") && !AgentAuditKit.isBlocked("fs_write")
               && !AgentAuditKit.isBlocked("fs_edit"), "读工具与 work/ 写工具不应被禁用")

        // 只申请禁用工具 → 没有工具，绝不回落成白名单或扩大权限
        let blockedOnly = AgentAuditKit.plan(requested: ["spawn_subagent", "python_exec", "dsh_web_open"],
                                             candidates: all, permitted: permitted)
        expect(blockedOnly.tools.isEmpty, "申请的全是禁用工具时应为空")
        expect(blockedOnly.policy.contains("不自动扩大权限"), "策略要写明不扩大权限")

        // MARK: 3. 请求 ∩ 用户权限，无交集不扩大
        let lvl0 = Set(["fs_read", "web_read", "memory_get"])   // 只读档：没有 fs_read 以外的写工具
        let writeAttempt = AgentAuditKit.plan(requested: ["fs_write"], candidates: all, permitted: lvl0)
        expect(writeAttempt.tools.isEmpty, "只读档下申请 fs_write 必须无工具")
        expect(writeAttempt.policy.contains("用户权限不足"), "要说明是权限不足")

        let mixed = AgentAuditKit.plan(requested: ["fs_write", "web_read"],
                                       candidates: ["fs_read", "fs_write", "web_read", "spawn_subagent"],
                                       permitted: ["fs_read", "web_read"])
        expect(mixed.tools == ["web_read"], "交集后只应剩 web_read，实际：\(mixed.tools)")
        expect(!mixed.tools.contains("fs_write"), "用户没权限时不能因为申请了就放行")

        let partly = AgentAuditKit.plan(requested: ["fs_write", "fs_delete", "fs_edit"],
                                        candidates: ["fs_write", "fs_edit", "fs_delete", "fs_read"],
                                        permitted: ["fs_write", "fs_edit", "fs_delete", "fs_read"])
        expect(partly.tools == ["fs_write", "fs_edit"], "fs_delete 必须被剔除，只剩 work/ 写工具")
        expect(partly.policy.contains("work/"), "策略应写明写入仅限 work/")

        let unknown = AgentAuditKit.plan(requested: ["fs_write", "not_a_tool"], candidates: all, permitted: permitted)
        expect(unknown.tools == ["fs_write"], "不存在的工具必须剔除")
        expect(unknown.policy.contains("not_a_tool"), "策略要列出被剔除的工具")

        // 请求空字符串解析
        expect(AgentAuditKit.requestedTools("").isEmpty, "空请求")
        expect(AgentAuditKit.requestedTools(" fs_read ， web_read ,, fs_read ") == ["fs_read", "web_read"],
               "解析要去空去重保序")

        // MARK: 4. workRelative 去敏与边界
        expect(AgentAuditKit.workRelative("work/report.md") == "work/report.md", "work 前缀保留")
        expect(AgentAuditKit.workRelative("report.md") == "work/report.md", "裸路径按 work 处理")
        expect(AgentAuditKit.workRelative("/work/a/b.json") == "work/a/b.json", "前导斜杠忽略")
        expect(AgentAuditKit.workRelative("work//a") == "work/a", "重复斜杠折叠")
        expect(AgentAuditKit.workRelative("work/./a") == "work/a", "单点忽略")
        expect(AgentAuditKit.workRelative("scripts/x.py") == nil, "scripts 不属于 work")
        expect(AgentAuditKit.workRelative("creative/index.html") == nil, "creative 不属于 work")
        expect(AgentAuditKit.workRelative("work/../scripts/x.py") == nil, "越权路径拒绝")
        expect(AgentAuditKit.workRelative("../../etc/passwd") == nil, "越界路径拒绝")
        expect(AgentAuditKit.workRelative("") == nil && AgentAuditKit.workRelative("work/") == nil, "空路径拒绝")

        // MARK: 5. 写工具目标校验
        let good = AgentAuditKit.writeTarget(for: "fs_write", arguments: ["path": "work/a.md"])
        expect(good.ok && good.path == "work/a.md", "work/ 写入应通过")
        let bare = AgentAuditKit.writeTarget(for: "fs_edit", arguments: ["path": "notes/b.md"])
        expect(bare.ok && bare.path == "work/notes/b.md", "裸路径归到 work/ 后应通过")
        let badScript = AgentAuditKit.writeTarget(for: "fs_write", arguments: ["path": "scripts/a.py"])
        expect(!badScript.ok && badScript.reason.contains("work/"), "scripts/ 必须拒绝并说明")
        let badCreative = AgentAuditKit.writeTarget(for: "fs_edit", arguments: ["path": "creative/index.html"])
        expect(!badCreative.ok, "creative/ 必须拒绝")
        let badEscape = AgentAuditKit.writeTarget(for: "fs_write", arguments: ["path": "work/../../x"])
        expect(!badEscape.ok, "越界路径必须拒绝")
        let badTool = AgentAuditKit.writeTarget(for: "fs_delete", arguments: ["path": "work/a.md"])
        expect(!badTool.ok, "非 work 写工具一律拒绝")
        let missing = AgentAuditKit.writeTarget(for: "fs_write", arguments: [:])
        expect(!missing.ok && missing.reason.contains("空路径"), "缺 path 必须拒绝")

        // MARK: 6. 去敏
        let raw = "写入成功 /Users/alice/Library/Developer/CoreSimulator/Devices/ABC/data/Containers/Data/Application/XYZ/Documents/work/a.md 共 12 字"
        let clean = AgentAuditKit.desensitize(raw)
        expect(!clean.contains("/Users/") && !clean.contains("/Containers/") && !clean.contains("alice"),
               "绝对路径必须去敏：\(clean)")
        expect(AgentAuditKit.desensitize("已写入 work/a.md 共 12 字").contains("work/a.md"),
               "work 相对路径应保留")
        expect(AgentAuditKit.desensitize("file:///private/var/mobile/Containers/x.md").contains("mobile") == false,
               "file URL 也要去敏")
        expect(AgentAuditKit.desensitize(String(repeating: "字", count: 400), limit: 20).count <= 21, "限长生效")
        expect(AgentAuditKit.desensitize("a\nb\tc").contains("\n") == false, "换行压平")

        // MARK: 7. 交付核验
        let present = AgentFileStamp(exists: true, isDirectory: false, size: 12, mtime: 2)
        let gone = AgentFileStamp()
        let dir = AgentFileStamp(exists: true, isDirectory: true, size: 0, mtime: 1)
        let v1 = AgentAuditKit.verify([("work/a.md", .present, gone, present)])
        expect(v1.files == ["work/a.md"] && v1.notes.isEmpty, "真的落盘应通过")
        let v2 = AgentAuditKit.verify([("work/a.md", .present, gone, gone)])
        expect(v2.files.isEmpty && v2.notes.first?.contains("未落盘") == true, "没落盘必须报出来")
        let v3 = AgentAuditKit.verify([("work/a.md", .present, present, dir)])
        expect(v3.files.isEmpty, "目录不能当成文件交付")
        let v4 = AgentAuditKit.verify([("work/a.md", .directory, gone, dir)])
        expect(v4.files == ["work/a.md"], "目录交付")
        let v5 = AgentAuditKit.verify([("work/a.md", .absent, present, gone)])
        expect(v5.files.isEmpty && v5.notes.isEmpty, "删除确认后不算交付文件")
        let v6 = AgentAuditKit.verify([("work/a.md", .absent, present, present)])
        expect(v6.notes.first?.contains("未删除") == true, "没删掉必须报出来")

        // MARK: 8. 审计摘要
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let ok = AgentToolAudit(round: 1, name: "fs_read", startedAt: t0, finishedAt: t0 + 0.4,
                                files: [], status: .ok, note: "")
        let denied = AgentToolAudit(round: 1, name: "spawn_subagent", startedAt: t0 + 1, finishedAt: t0 + 1.01,
                                    files: [], status: .denied, note: "禁止递归派发")
        let wrote = AgentToolAudit(round: 2, name: "fs_write", startedAt: t0 + 2, finishedAt: t0 + 2.3,
                                   files: ["work/report.md"], status: .ok, note: "")
        let liars = AgentToolAudit(round: 2, name: "fs_write", startedAt: t0 + 3, finishedAt: t0 + 3.1,
                                   files: [], status: .failed, note: "工具声称成功但交付核验失败：未落盘：work/b.md")
        let rounds = [AgentRoundUsage(round: 1, prompt: 800, completion: 120, cached: 200, at: t0),
                      AgentRoundUsage(round: 2, prompt: 900, completion: 60, cached: 0, at: t0 + 2)]
        let summary = AgentAuditKit.summary(title: "抓取并整理", state: "完成", elapsed: 7.5,
                                            policy: "请求工具 ∩ 用户权限，写入仅限 work/",
                                            allowed: ["fs_read", "fs_write"],
                                            tools: [ok, denied, wrote, liars], rounds: rounds)
        for needle in ["[审计]", "抓取并整理", "fs_read", "spawn_subagent", "未授权", "禁止递归派发",
                       "work/report.md", "模型 2 轮", "输入 1700", "输出 180", "缓存命中 200",
                       "R1 800+120", "R2 900+60", "交付文件（已核验，1）", "未落盘"] {
            expect(summary.contains(needle), "摘要缺少：\(needle)\n\(summary)")
        }
        expect(!summary.contains("/Users/") && !summary.contains("/var/"), "摘要不能带绝对路径")
        expect(!summary.contains("已经取消了"), "摘要不夹带无关内容")
        expect(AgentAuditKit.uniqueDeliverables([ok, wrote, wrote]) == ["work/report.md"], "交付去重保序")

        let compact = AgentAuditKit.compactLine(tools: [ok, denied, wrote, liars], rounds: rounds)
        expect(compact.contains("工具 4") && compact.contains("交付 1") && compact.contains("2 轮"), "紧凑行：\(compact)")

        let truncated = AgentAuditKit.summary(title: String(repeating: "长", count: 80), state: "完成",
                                              elapsed: 1, policy: "最小只读白名单", allowed: [],
                                              tools: Array(repeating: ok, count: 40), rounds: rounds,
                                              maxTools: 40, limit: 200)
        expect(truncated.count <= 230, "摘要限长，实际 \(truncated.count)")
        expect(truncated.contains("截断"), "截断要有标记")
        expect(truncated.contains("[审计]") && truncated.contains("最小只读白名单"), "截断保留开头信息")
        expect(AgentAuditKit.summary(title: "t", state: "取消", elapsed: 0, policy: "p", allowed: [],
                                     tools: [], rounds: []).contains("模型 0 轮"), "零轮也要说明")

        // MARK: 9. 委派模板与系统提示
        let templated = AgentAuditKit.fillDelegation(title: "整理笔记", prompt: "把三个网页整理成报告",
                                                     tools: ["fs_read", "fs_write"])
        expect(templated.contains("整理笔记") && templated.contains("把三个网页整理成报告"), "模板要带上标题与任务")
        expect(templated.contains("fs_read") && templated.contains("fs_write"), "模板要列出可用工具")
        expect(templated.contains("work/ 内"), "有写工具时要写明只写 work/")
        expect(!templated.contains("{{"), "模板占位符必须全部替换")
        let readOnlyTemplate = AgentAuditKit.fillDelegation(title: "x", prompt: "y", tools: ["fs_read"])
        expect(readOnlyTemplate.contains("没有写权限"), "只读时要明确说没有写权限")
        let sys = AgentAuditKit.systemPrompt(title: "整理笔记", tools: ["fs_read"], policy: "最小只读白名单")
        expect(sys.contains("最小只读白名单") && sys.contains("不能派发子任务"), "系统提示要写明边界")
        expect(AgentAuditKit.systemPrompt(title: "x", tools: ["fs_write"], policy: "p").contains("只能写 work/"),
               "有写权限时要提示只在 work/ 写")

        // MARK: 10. 格式化
        expect(AgentAuditKit.bytes(512) == "512B" && AgentAuditKit.bytes(2048) == "2.0KB", "字节格式化")
        expect(AgentAuditKit.seconds(0.456) == "0.46s" && AgentAuditKit.seconds(12.34) == "12.3s", "耗时格式化")
        expect(AgentAuditKit.tokens(999) == "999" && AgentAuditKit.tokens(1500) == "1.5k", "token 格式化")

        // MARK: 11. 记忆精确删除（与 MemoryStore 相同的指纹规则）
        // 11.1 每日日志：同一条文字写了两遍（## 14:03 时间戳相同），只删第二条
        let scope = "2026-01-02"
        let dup = "## 14:03\n周五下午不排会\n\n## 14:03\n周五下午不排会\n\n## 15:10\n用户喜欢简洁回答\n\n"
        let dupSlots = MemoryEdit.slots(in: dup, scope: scope)
        expect(dupSlots.count == 3, "三条记忆，实际 \(dupSlots.count)")
        expect(dupSlots[0].id == entryID(scope: scope, heading: "## 14:03", text: "周五下午不排会", seq: 1), "第一条指纹")
        expect(dupSlots[1].id == entryID(scope: scope, heading: "## 14:03", text: "周五下午不排会", seq: 2), "第二条指纹带序号")
        expect(dupSlots[0].text == dupSlots[1].text && dupSlots[0].id != dupSlots[1].id, "相同文字指纹不同")
        let afterDup = MemoryEdit.removingEntry(id: dupSlots[1].id, from: dup, scope: scope)
        expect(afterDup == "## 14:03\n周五下午不排会\n\n## 15:10\n用户喜欢简洁回答\n\n",
               "只应删掉第二条，实际：\(String(describing: afterDup))")
        // 再删同文字的第一条（现在它的序号已经变成 1）
        let remaining = MemoryEdit.slots(in: afterDup!, scope: scope)
        expect(remaining.count == 2 && remaining[0].id == dupSlots[0].id, "剩下的条目序号不变（仍是 seq 1）")
        let afterDup2 = MemoryEdit.removingEntry(id: remaining[0].id, from: afterDup!, scope: scope)
        expect(afterDup2 == "## 15:10\n用户喜欢简洁回答\n\n", "第二条相同文字也能删干净")
        // 删中间一段
        let mid = MemoryEdit.removingEntry(id: dupSlots[2].id, from: dup, scope: scope)
        expect(mid == "## 14:03\n周五下午不排会\n\n## 14:03\n周五下午不排会\n\n", "删最后一段保留前两段")
        // 指纹不存在 → 不动文件
        expect(MemoryEdit.removingEntry(id: "\(scope)#deadbeef#1", from: dup, scope: scope) == nil, "未知指纹返回 nil")
        expect(MemoryEdit.removingEntry(id: dupSlots[0].id, from: dup, scope: "2026-01-03") == nil,
               "指纹带 scope，换范围不匹配")

        // 11.2 用户手写的小标题段落：删中间一段，前后两段逐字符保留
        let g = "## 偏好\n喜欢简洁回答\n\n## 项目\n用 Swift 写 MinisKit\n\n## 备注\n不要删除这段。\n"
        let gSlots = MemoryEdit.slots(in: g, scope: "GLOBAL")
        expect(gSlots.count == 3, "三节，实际 \(gSlots.count)")
        expect(gSlots.map(\.heading) == ["## 偏好", "## 项目", "## 备注"], "小标题顺序")
        let gMid = MemoryEdit.removingEntry(id: gSlots[1].id, from: g, scope: "GLOBAL")
        expect(gMid == "## 偏好\n喜欢简洁回答\n\n## 备注\n不要删除这段。\n",
               "删中间一节，前后逐字符保留，实际：\(String(describing: gMid))")
        let gFirst = MemoryEdit.removingEntry(id: gSlots[0].id, from: g, scope: "GLOBAL")
        expect(gFirst == "## 项目\n用 Swift 写 MinisKit\n\n## 备注\n不要删除这段。\n",
               "删第一节，实际：\(String(describing: gFirst))")
        let gLast = MemoryEdit.removingEntry(id: gSlots[2].id, from: g, scope: "GLOBAL")
        expect(gLast == "## 偏好\n喜欢简洁回答\n\n## 项目\n用 Swift 写 MinisKit\n",
               "删最后一节，实际：\(String(describing: gLast))")

        // 11.3 没有小标题的 GLOBAL.md：相同段落出现两次，只删点中的那一段
        let h = "我是产品经理，平时用中文。\n\n重复段落。\n\n重复段落。\n\n不要删除这段。\n"
        let hSlots = MemoryEdit.slots(in: h, scope: "GLOBAL")
        expect(hSlots.count == 4, "四段，实际 \(hSlots.count)")
        let dupParas = hSlots.filter { $0.text == "重复段落。" }
        expect(dupParas.count == 2 && dupParas[0].id != dupParas[1].id, "相同段落指纹不同（序号区分）")
        expect(dupParas[0].id.hasSuffix("#1") && dupParas[1].id.hasSuffix("#2"), "指纹序号")
        let h2 = MemoryEdit.removingEntry(id: dupParas[1].id, from: h, scope: "GLOBAL")
        expect(h2 == "我是产品经理，平时用中文。\n\n重复段落。\n\n不要删除这段。\n",
               "删第二段相同文字，第一段和其它内容都在，实际：\(String(describing: h2))")
        let h1 = MemoryEdit.removingEntry(id: dupParas[0].id, from: h, scope: "GLOBAL")
        expect(h1 == "我是产品经理，平时用中文。\n\n重复段落。\n\n不要删除这段。\n",
               "删第一段相同文字，结果同样是剩下 3 段，实际：\(String(describing: h1))")
        let hHead = MemoryEdit.removingEntry(id: hSlots[0].id, from: h, scope: "GLOBAL")
        expect(hHead == "重复段落。\n\n重复段落。\n\n不要删除这段。\n",
               "删首段，实际：\(String(describing: hHead))")
        let hTail = MemoryEdit.removingEntry(id: hSlots[3].id, from: h, scope: "GLOBAL")
        expect(hTail == "我是产品经理，平时用中文。\n\n重复段落。\n\n重复段落。\n",
               "删末段，实际：\(String(describing: hTail))")
        // 小标题组会一直吃到下一个 "## " 之前（与 MemoryStore.parseEntries 一致），空小标题不单独成条
        let emptyHeading = "## 2026-01-01\n\n正文一\n"
        let eSlots = MemoryEdit.slots(in: emptyHeading, scope: "GLOBAL")
        expect(eSlots.count == 1 && eSlots[0].heading == "## 2026-01-01" && eSlots[0].text == "正文一",
               "空小标题不产生条目：\(eSlots.map(\.text))")

        // 11.3 appendGlobal 形态（旧内容 + "\n## 日期\n内容\n"）
        let appended = "旧的偏好\n\n## 2026-01-02\n新的偏好\n"
        let aSlots = MemoryEdit.slots(in: appended, scope: "GLOBAL")
        expect(aSlots.count == 2, "两段：\(aSlots.map(\.text))")
        let aAfter = MemoryEdit.removingEntry(id: aSlots[1].id, from: appended, scope: "GLOBAL")
        expect(aAfter == "旧的偏好\n", "删掉追加的段落只留旧内容，实际：\(String(describing: aAfter))")

        // 11.4 删掉唯一一条 → 空文件
        let single = "## 09:00\n只有这一条\n\n"
        let sSlots = MemoryEdit.slots(in: single, scope: scope)
        expect(sSlots.count == 1, "单条")
        let sAfter = MemoryEdit.removingEntry(id: sSlots[0].id, from: single, scope: scope)
        expect(sAfter == "", "删光后写空文件，实际：\(String(describing: sAfter))")

        // 11.5 正文含多行 / 含 "#" 但不是小标题的行
        let oneGroup = "## 10:00\n第一行\n# 这行不是小标题\n第三行\n\n尾巴\n"
        expect(MemoryEdit.slots(in: oneGroup, scope: scope).count == 1, "标题组内空行不能丢正文")
        let multi = "## 10:00\n第一行\n# 这行不是小标题\n第三行\n\n## 10:02\n尾巴\n"
        let mSlots = MemoryEdit.slots(in: multi, scope: scope)
        expect(mSlots.count == 2, "多行条目 + 尾巴：\(mSlots.map(\.text))")
        expect(mSlots[0].text == "第一行\n# 这行不是小标题\n第三行", "多行正文完整")
        let mAfter = MemoryEdit.removingEntry(id: mSlots[0].id, from: multi, scope: scope)
        expect(mAfter == "## 10:02\n尾巴\n", "删多行条目只留尾巴，实际：\(String(describing: mAfter))")

        // 11.6 删除不存在的指纹后文件原样（函数返回 nil，不产生半截内容）
        expect(MemoryEdit.removingEntry(id: "2026-01-02##x#1", from: dup, scope: scope) == nil, "非法指纹返回 nil")

        print("Lumo agent audit + memory edit checks passed")
    }
}
