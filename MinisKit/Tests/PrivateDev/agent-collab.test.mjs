import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync, existsSync} from 'node:fs'

// 本机没有 Swift 编译器：沿用 Tests/PrivateDev 的既有做法——读源码做契约断言，
// 「行为」规则再用与 Swift 实现一一对应的 Node 镜像验证。不读取任何用户数据、不联网。
const root = new URL('../../', import.meta.url)
const read = p => readFileSync(new URL(p, root), 'utf8')
const exists = p => existsSync(new URL(p, root))

const app = read('MinisKit/MinisKitApp.swift')
const workCore = read('MinisKit/Core/LumoWorkPlan.swift')
const workView = read('MinisKit/Views/LumoWorkPlanView.swift')
const collabCore = read('MinisKit/Core/LumoAgentCollab.swift')
const collabView = read('MinisKit/Views/LumoAgentCollabView.swift')
const settings = read('MinisKit/Views/SettingsHubView.swift')
const chat = read('MinisKit/Views/ChatView.swift')
const visualView = read('MinisKit/Views/LumoVisualCheckView.swift')
const mcpServer = read('MinisKit/Core/MCPServer.swift')
const mcpTool = read('MinisKit/Core/MCPTool.swift')
const project = read('project.yml')

// 只保留代码行：注释里出现的字样不算实现
const codeOf = s => s.split('\n').map(l => l.replace(/\/\/.*$/, '')).join('\n')
const collabCode = codeOf(collabCore + '\n' + collabView)
const sliceBetween = (text, start, end) => {
  const a = text.indexOf(start)
  const b = end ? text.indexOf(end, a + start.length) : text.length
  assert.ok(a >= 0 && b > a, `找不到片段：${start} … ${end ?? '末尾'}`)
  return text.slice(a, b)
}
const count = (text, re) => (text.match(re) || []).length

// —— 与 LumoAgentBrief 对应的镜像（跳过工具/本地注入、脱敏、限条数限长度）——
const MAX_ROWS = Number(/static let maxRows = (\d+)/.exec(collabCore)[1])
const MAX_ROW_CHARS = Number(/static let maxRowChars = (\d+)/.exec(collabCore)[1])
const MAX_CHARS = Number(/static let maxChars = (\d+)/.exec(collabCore)[1])
const MASKS = [
  [/\bsk-(?:proj-|ant-)?[A-Za-z0-9_-]{12,}/gi, '[已隐藏密钥]'],
  [/\b(?:bearer|basic|token)\s+[A-Za-z0-9._~+/=-]{12,}/gi, m => m.replace(/\s+.*$/, '') + ' [已隐藏]'],
  [/\b([a-z0-9_.-]*(?:api[_-]?key|secret|token|password|passwd|cookie)[a-z0-9_.-]*)(["']?\s*[:=]\s*["']?)([^\s"'`,;|&)]{4,})/gi, '$1$2[已隐藏]']
]
const redact = text => MASKS.reduce((s, [re, to]) => s.replace(re, to), text)
const rowsOf = messages => {
  const out = []
  for (const m of [...messages].reverse()) {
    if (m.role !== 'user' && m.role !== 'assistant') continue
    if (m.localOrigin != null) continue
    const clean = redact(m.text).trim()
    if (!clean) continue
    out.push({speaker: m.role === 'user' ? '用户' : (m.speaker ?? 'Lumo'),
      text: clean.length > MAX_ROW_CHARS ? clean.slice(0, MAX_ROW_CHARS) + '…' : clean})
    if (out.length >= MAX_ROWS) break
  }
  return out.reverse()
}
const textOf = (title, messages) => {
  const list = rowsOf(messages)
  let body = '# ' + (redact(title).trim() || 'Lumo 会话摘要') + '\n\n'
  body += `本摘要由 Lumo 在本机生成：只含最近 ${list.length} 条可见对话，已脱敏并按条截断；不含工具结果、附件原文、系统提示与任何密钥。分享前请自己再检查一遍。\n\n`
  for (const r of list) body += `- **${r.speaker}**：${r.text}\n`
  if (body.length > MAX_CHARS) body = body.slice(0, MAX_CHARS) + '\n…（摘要已截断）\n'
  return body
}

// —— 1. 共享权限 ——
test('共享权限：MCP 工具清单只由已有 ToolAccess 档位决定，工作台只读展示、不新增授权或提权入口', () => {
  // 既有规则原样复用：catalog 按 ToolAccess.level 过滤，这里一行不动
  assert.match(mcpTool, /for g in MCPGrant\.allCases where grants\.contains\(g\) && ToolAccess\.level >= g\.minimum/)
  assert.match(mcpTool, /for name in g\.names where ToolAccess\.level >= ToolAccess\.minimum\(name\)/)
  assert.match(mcpServer, /var tools: \[MCPTool\] \{\s*\n\s*MCPTool\.catalog\(grants:grants, model: !modelID\.isEmpty && modelReady\)/)
  // 工作台只是读 tools：不插授权、不改档位、不启动服务
  assert.match(collabView, /LumoAgentCollab\.toolLines\(server\.tools\.map\(\\\.name\)\)/)
  assert.match(collabCore, /static func toolLines\(_ tools: \[String\]\) -> \[Line\]/)
  for (const forbidden of [/grants\.insert/, /\.grant\(/, /func start\(port/, /MCPServer\.shared\.start/, /setPermission/, /ToolAccess\.level\s*=/]) {
    assert.doesNotMatch(collabCode, forbidden, `工作台不应出现：${forbidden}`)
  }
  // 只读诊断沿用已有的只读探测
  assert.match(collabView, /LumoDeviceCheck\.items\(engine: engine, server: server, store: models\)/)
  assert.doesNotMatch(collabCode, /\.generate\(|loadModel|\.start\(port/)
  // 配置入口按需点开，都是已有页面
  assert.match(collabView, /NavigationLink\("MCP 服务端（自己授予或收回设备工具）"\) \{ MCPServerView\(\) \}/)
  assert.match(collabView, /NavigationLink\("外部设备 MCP（手动发现、逐次审批）"\) \{ LumoRemoteMCPView\(\) \}/)
  assert.match(collabView, /NavigationLink\("权限与运行环境"\) \{ ExecutionEnvironmentView\(\) \}/)
})

// —— 2. AppIntent 与前台场景 ——
test('AppIntent 前台接线：空文本也交接；根视图在前台+已解锁+无审批时才打开工作台，审批优先', () => {
  const intent = sliceBetween(workCore, '@available(iOS 17.0, *)')
  assert.match(intent, /static let openAppWhenRun = true/)
  assert.match(intent, /guard UIApplication\.shared\.isProtectedDataAvailable/)
  const offerAt = intent.indexOf('LumoWorkHandoff.offer(text)')
  const emptyAt = intent.indexOf('guard !text\.isEmpty')
  assert.ok(offerAt > 0 && emptyAt > offerAt, '空文本分支之前就要交接，无文本也能打开工作台')
  assert.match(intent, /return \.result\(dialog: "已打开 Lumo 工作台，没有带入任务。"\)/)
  assert.doesNotMatch(intent, /\.draft\s*=|ChatEngine|autoSend/)

  // 交接：内存 + 可观察状态，不落盘、不 App Group
  const center = sliceBetween(workCore, 'final class LumoWorkHandoffCenter', 'enum LumoWorkHandoff')
  assert.match(center, /@Published private\(set\) var requested = false/)
  assert.match(center, /func request\(\) \{ if !requested \{ requested = true \} \}/)
  assert.match(center, /func dismiss\(\) \{ if requested \{ requested = false \} \}/)
  const handoff = sliceBetween(workCore, 'enum LumoWorkHandoff', '// MARK: - iOS 17+ 快捷指令入口')
  assert.match(handoff, /static let changed = Notification\.Name\("lumo\.workplan\.handoff"\)/)
  assert.match(handoff, /LumoWorkHandoffCenter\.shared\.request\(\)/)
  assert.match(handoff, /NotificationCenter\.default\.post\(name: changed, object: nil\)/)
  assert.doesNotMatch(handoff, /UserDefaults|FileManager|write\(|suiteName/)

  // 根视图：一个 sheet 合并三个来源，优先级 审批 > 分享 > 工作台
  const ready = sliceBetween(app, 'private var handoffReady: Bool', '/// 三个来源合并成一个 sheet')
  assert.match(ready, /handoff\.requested/)
  assert.match(ready, /scenePhase == \.active/)
  assert.match(ready, /!shield\.locked/)
  assert.match(ready, /mcpServer\.pending == nil/)
  const sheet = sliceBetween(app, 'private var activeSheet: Binding<ActiveSheet?>', '/// 桌面主题')
  const askAt = sheet.indexOf('if let q = ask.pending { return .ask(q) }')
  const shareAt = sheet.indexOf('if let s = share.item { return .share(s.url) }')
  const benchAt = sheet.indexOf('if handoffReady { return .workbench }')
  assert.ok(askAt >= 0 && shareAt > askAt && benchAt > shareAt, '审批与分享都排在工作台之前')
  assert.match(sheet, /if ask\.pending != nil && handoff\.requested && scenePhase == \.active && !shield\.locked \{\s*\n\s*return/)
  assert.match(sheet, /LumoWorkHandoffCenter\.shared\.dismiss\(\)/)
  assert.match(app, /case workbench/)
  assert.match(app, /case \.workbench:\s*\n\s*LumoActionPanel \{ LumoWorkPlanView\(\) \}/)
  // 没有新增第二个 .sheet 入口来和审批抢
  assert.equal(count(app, /\.sheet\(item: activeSheet\)/g), 1)
  assert.match(app, /@StateObject private var handoff = LumoWorkHandoffCenter\.shared/)
  assert.match(app, /@ObservedObject private var shield = LumoShield\.shared/)
  assert.match(app, /@ObservedObject private var mcpServer = MCPServer\.shared/)
})

// —— 3. 不自动发送、不覆盖草稿 ——
test('交接与摘要都不写草稿、不自动发送：草稿只有工作台的「填入」在空的时候写', () => {
  assert.equal(count(workView, /engine\.draft = /g), 1)
  assert.equal(count(workView, /fill\(/g), 3)
  for (const [name, src] of [['MinisKitApp', app], ['LumoAgentCollabView', collabView], ['LumoWorkPlan', workCore]]) {
    assert.doesNotMatch(codeOf(src), /engine\.draft\s*=/, `${name} 不应写输入框`)
    assert.doesNotMatch(codeOf(src), /\.send\(|ChatEngine\.shared\.send|autoSend/, `${name} 不应自动发送`)
  }
  // 摘要只在临时目录写新文件，不碰 work/、不覆盖
  assert.match(collabCore, /FileManager\.default\.temporaryDirectory/)
  assert.match(collabCore, /"Lumo-Brief-" \+ UUID\(\)\.uuidString\.prefix\(8\) \+ "\.md"/)
  assert.doesNotMatch(codeOf(collabCore), /"work\/|ToolPath|removeItem|createDirectory|overwrite/)
  // 分享只走系统面板，由用户自己点
  assert.match(collabView, /ShareLink\(item: brief\)/)
  assert.doesNotMatch(collabCode, /UIActivityViewController|URLSession|openURL|UIApplication\.shared\.open/)
})

// —— 4. 菜单与入口 ——
test('入口接线：工作台与截图核对都能从设置和对话菜单到达，各只有一处，不重复新增', () => {
  assert.match(settings, /line\("任务工作台","checklist",\.indigo\)\{LumoWorkPlanView\(\)\}/)
  assert.match(settings, /line\("截图核对与设备体检","text\.viewfinder",\.indigo\)\{LumoVisualCheckView\(\)\}/)
  assert.match(settings, /if matches\("可用工具 子代理任务 技能 灵魂 记忆 MCP 集成 环境变量 插件 任务工作台 截图核对 设备体检"\)/)
  assert.equal(count(settings, /LumoWorkPlanView\(\)/g), 1)
  assert.equal(count(settings, /LumoVisualCheckView\(\)/g), 1)
  // 设置页与对话菜单都先 NavigationStack 包裹，视图自身不建栈
  assert.doesNotMatch(codeOf(workView), /NavigationStack/)
  assert.doesNotMatch(codeOf(visualView), /NavigationStack/)
  assert.equal(count(chat, /Button\("任务工作台",systemImage:"checklist"\)\{chatSheet = \.workPlan\}/g), 1)
  assert.equal(count(chat, /Button\("截图核对与设备体检",systemImage:"text\.viewfinder"\)\{chatSheet = \.visualCheck\}/g), 1)
  assert.equal(count(chat, /@State private var chatSheet: ChatSheet\?/g), 1)
  assert.equal(count(chat, /\.sheet\(item: \$chatSheet\)/g), 1)
  assert.match(chat, /case \.workPlan: return AnyView\(LumoActionPanel \{LumoWorkPlanView\(\)\}\)/)
  assert.match(chat, /case \.visualCheck: return AnyView\(LumoActionPanel \{LumoVisualCheckView\(\)\}\)/)
  for (const v of ['LumoWorkPlanView()', 'LumoVisualCheckView()']) assert.equal(chat.split(v).length, 2)
  assert.doesNotMatch(chat, /\.publisher\(for: LumoWorkHandoff\.changed\)|\bshowWorkPlan\b|\bshowVisualCheck\b/)
  // 工作台里挂上协作区（一处）
  assert.match(workView, /List \{\s*\n\s*if let incoming \{ shortcutSection\(incoming\) \}\s*\n\s*LumoAgentWorkbenchLinks\(\)\s*\n\s*planSection\s*\n\s*artifactSection\s*\n\s*LumoAgentCollabSection\(\)\s*\n\s*\}/)
  assert.equal(count(workView,/LumoAgentWorkbenchLinks\(\)/g),1)
  assert.equal(count(collabView, /@MainActor\s+struct LumoAgentCollabSection: View/g), 1)
  assert.doesNotMatch(codeOf(collabView), /@EnvironmentObject/)
})

// —— 5. 真实工程纳入新增文件 ——
test('工程纳入：project.yml 以目录为源，新增的 Core/Views 文件自动进 target；版本统一为 1.8.1 (18)', () => {
  assert.match(project, /sources:\s*\n\s*- path: MinisKit\s*\n\s*excludes:\s*\n\s*- "Info\.plist"\s*\n\s*- "Resources"/)
  for (const f of ['MinisKit/Core/LumoAgentCollab.swift', 'MinisKit/Views/LumoAgentCollabView.swift',
    'MinisKit/Core/LumoWorkPlan.swift', 'MinisKit/Views/LumoWorkPlanView.swift',
    'MinisKit/Core/LumoVisualCheck.swift', 'MinisKit/Views/LumoVisualCheckView.swift',
    'MinisKit/Core/MCPTransport.swift']) {
    assert.ok(exists(f), `缺少 ${f}`)
  }
  assert.match(project, /MARKETING_VERSION: "1\.8\.1"/)
  assert.match(project, /CURRENT_PROJECT_VERSION: "18"/)
  // 发布版本必须是同一组数字：主应用 / 两个扩展 / 两个工程文件 / 签名脚本的版本核对
  const versionOf = p => {
    const t = read(p)
    const marketing = t.match(/<key>CFBundleShortVersionString<\/key>\s*<string>([^<]+)<\/string>/)
    const build = t.match(/<key>CFBundleVersion<\/key>\s*<string>([^<]+)<\/string>/)
    assert.ok(marketing && build, `读不到版本号：${p}`)
    return [marketing[1], build[1]]
  }
  for (const p of ['MinisKit/Info.plist', 'MinisKitWatch/Info.plist', 'MinisKitWidget/Info.plist']) {
    assert.deepEqual(versionOf(p), ['1.8.1', '18'], `${p} 版本应为 1.8.1 (18)`)
  }
  for (const p of ['project.yml', 'project-guest.yml']) {
    const t = read(p)
    assert.equal(count(t, /MARKETING_VERSION: "1\.8\.1"/g), 3, `${p} 三个 target 的短版本号`)
    assert.equal(count(t, /CURRENT_PROJECT_VERSION: "18"/g), 3, `${p} 三个 target 的构建号`)
    assert.doesNotMatch(t, /MARKETING_VERSION: "1\.8\.0"|CURRENT_PROJECT_VERSION: "1[67]"/, `${p} 仍有旧版本号`)
  }
  const signer = read('DeviceBuild/sign_bundle.py')
  assert.match(signer, /\('1\.8\.1','18'\)/)
  assert.doesNotMatch(signer, /'1\.8\.0'|,'1[67]'/)
})

// —— 6. 脱敏摘要镜像 ——
test('脱敏摘要：跳过工具结果与本地注入、逐条脱敏并截断、限条数限总长', () => {
  const messages = [
    {role: 'system', text: '你是 Lumo'},
    {role: 'user', text: '帮我看看 sk-abcdefghijklmnop1234 这个 key'},
    {role: 'assistant', text: '好的，api_key=supersecret123 已收到', speaker: 'Claude'},
    {role: 'tool', text: '工具结果不应出现', toolName: 'fs_read'},
    {role: 'assistant', text: '本地提示不应出现', localOrigin: 'notice'},
    {role: 'user', text: 'a'.repeat(MAX_ROW_CHARS + 50)},
    {role: 'user', text: '   '}
  ]
  const rows = rowsOf(messages)
  assert.equal(rows.length, 3)
  assert.equal(rows[0].speaker, '用户')
  assert.ok(!rows[0].text.includes('sk-abcdefghijklmnop1234'))
  assert.match(rows[0].text, /\[已隐藏密钥\]/)
  assert.equal(rows[1].speaker, 'Claude')
  assert.ok(!rows[1].text.includes('supersecret123'))
  assert.match(rows[1].text, /api_key=\[已隐藏\]/)
  assert.equal(rows[2].text.length, MAX_ROW_CHARS + 1)
  assert.ok(rows[2].text.endsWith('…'))
  assert.ok(!rows.some(r => r.text.includes('工具结果不应出现') || r.text.includes('本地提示不应出现')))

  const brief = textOf('我的会话 token=abcdefgh12345', messages)
  assert.ok(!brief.includes('sk-abcdefghijklmnop1234'))
  assert.ok(!brief.includes('abcdefgh12345') || !/token=abcdefgh12345/.test(brief))
  assert.match(brief, /^# 我的会话/)
  assert.match(brief, /不含工具结果、附件原文、系统提示与任何密钥/)

  // 条数上限
  const many = Array.from({length: MAX_ROWS + 8}, (_, i) => ({role: 'user', text: `第 ${i} 条`}))
  const capped = rowsOf(many)
  assert.equal(capped.length, MAX_ROWS)
  assert.equal(capped.at(-1).text, `第 ${MAX_ROWS + 7} 条`)   // 保留最新的
  // 总长上限
  const long = Array.from({length: MAX_ROWS}, () => ({role: 'assistant', text: 'x'.repeat(MAX_ROW_CHARS)}))
  assert.ok(textOf('长会话', long).length <= MAX_CHARS + 20)
  // 没有可见消息 → 不产出（Swift 侧抛错，不写空文件）
  assert.equal(rowsOf([{role: 'tool', text: 'x'}, {role: 'user', text: '  '}]).length, 0)
  assert.match(collabCore, /guard !rows\(messages\)\.isEmpty else \{ throw CocoaError\(\.fileReadCorruptFile\) \}/)
  assert.match(collabCore, /TerminalTrace\.redact\(message\.text\)/)
  assert.match(collabCore, /guard message\.localOrigin == nil else \{ continue \}/)
})

// —— 7. 限轮与中止 ——
test('限轮与中止：只读展示已有上限，运行中才给停止，走与聊天页同一个调用', () => {
  assert.match(collabView, /LabeledContent\("最大工具轮数", value: ToolRounds\.label\(prefs\.maxRounds\)\)/)
  assert.match(collabCore, /Line\(id: "rounds", title: "最大工具轮数", value: ToolRounds\.label\(rounds\)/)
  assert.match(collabCore, /labels\.indices\.contains\(level\) \? labels\[level\] : "未知/)
  assert.match(collabView, /if state\.isRunningContext \{/)
  assert.match(collabView, /ChatEngine\.shared\.stop\(state\)/)
  assert.doesNotMatch(codeOf(collabView), /prefs\.maxRounds\s*=|maxRounds\s*=\s*\d/)
  // 与聊天页一致：ChatView 里也是 engine.stop(st)
  assert.match(chat, /if st\.busy \{engine\.stop\(st\);return\}/)
})

// —— 8. 外设与真实连接边界 ——
test('边界声明：外设类方案只写限制，不假装已连接，也不含跨应用控制或提权代码', () => {
  assert.match(collabView, /Mac 镜像、ESP32\/HID 这类外设方案本机没有实现，也不会显示成已连接/)
  assert.match(collabView, /外部设备要你自己填地址、手动发现并逐个批准/)
  for (const forbidden of [/XCUI/, /Accessibility/, /HID\s*(connect|send)/, /jailbreak/, /SecItemCopyMatching/, /Keychain\.get\(/]) {
    assert.doesNotMatch(collabCode, forbidden, `工作台不应出现：${forbidden}`)
  }
  // 真实手动连接只用已有的 LumoRemoteMCP 发现/逐次审批接口
  assert.match(read('MinisKit/Core/LumoRemoteMCP.swift'), /enum LumoRemoteMCPURL|final class LumoRemoteMCPStore/)
  assert.doesNotMatch(codeOf(collabCore), /http:\/\/|https:\/\//)
})
