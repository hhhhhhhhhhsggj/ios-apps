import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync, mkdtempSync, mkdirSync, writeFileSync, symlinkSync, readdirSync, statSync, utimesSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import path from 'node:path'

// 本机没有 Swift 编译器：沿用 Tests/PrivateDev 的既有做法——
// 读新增的 Swift 源码做契约断言；「行为」规则再用下面这份与 LumoWorkPlan.swift
// 逐条对应的 Node 镜像，在真实临时目录上跑回归（深度 / 数量 / 符号链接 / 隐私文件 / Notes.md）。
const read = file => readFileSync(new URL('../../MinisKit/' + file, import.meta.url), 'utf8')
const core = read('Core/LumoWorkPlan.swift')
const view = read('Views/LumoWorkPlanView.swift')
const swift = core + '\n' + view
// 断言里只看代码行：注释里提到的 NavigationStack / App Group 不算实现
const codeOf = s => s.split('\n').map(l => l.replace(/\/\/.*$/, '')).join('\n')
const viewCode = codeOf(view)
const swiftCode = codeOf(swift)
const sliceBetween = (text, start, end) => {
  const a = text.indexOf(start)
  const b = end ? text.indexOf(end, a + start.length) : text.length
  assert.ok(a >= 0 && b > a, `找不到片段：${start} … ${end ?? '末尾'}`)
  return text.slice(a, b)
}

// —— 与 Swift 一一对应的镜像（LumoWorkLimits / LumoWorkGuard / LumoWorkKind / LumoWorkReader / LumoWorkPlan） ——
const LIMITS = {maxDepth: 3, maxFiles: 240, maxScan: 800}
const PRIVATE_EXTS = new Set(['pem', 'key', 'p12', 'pfx', 'cer', 'crt', 'der', 'mobileprovision',
  'provisionprofile', 'keystore', 'jks', 'asc', 'gpg', 'env', 'mobileconfig'])
const PRIVATE_WORDS = ['token', 'secret', 'credential', 'password', 'passwd', 'apikey', 'api_key', 'api-key',
  'cookie', 'keychain', 'privatekey', 'private_key', 'id_rsa']
const KINDS = {png: 'image', md: 'document', html: 'web', css: 'web', json: 'data', swift: 'code'}
const isPrivate = name => PRIVATE_EXTS.has(path.extname(name).slice(1).toLowerCase())
  || PRIVATE_WORDS.some(w => name.toLowerCase().includes(w))
const kindOf = name => KINDS[path.extname(name).slice(1).toLowerCase()] ?? 'other'

function scanWork(root, {maxDepth = LIMITS.maxDepth, maxFiles = LIMITS.maxFiles, maxScan = LIMITS.maxScan} = {}) {
  let deep = 0, privateCount = 0, links = 0, seen = 0
  const found = []
  const walk = dir => {
    for (const e of readdirSync(dir, {withFileTypes: true}).sort((a, b) => a.name.localeCompare(b.name))) {
      if (e.name.startsWith('.')) continue            // 既有 WorkspaceFiles.scan：skipsHiddenFiles
      if (e.isSymbolicLink()) { links++; continue }   // 符号链接一律跳过
      const full = path.join(dir, e.name)
      if (e.isDirectory()) { walk(full); continue }
      if (!e.isFile()) continue
      if (++seen > maxScan) return
      const rel = path.relative(root, full).split(path.sep).join('/')
      if (rel.split('/').length - 1 > maxDepth) { deep++; continue }
      if (isPrivate(e.name)) { privateCount++; continue }
      found.push({rel, name: e.name, kind: kindOf(e.name), modified: statSync(full).mtimeMs})
    }
  }
  walk(root)
  found.sort((a, b) => (b.modified - a.modified) || (a.rel < b.rel ? -1 : 1))
  const note = []
  if (found.length > maxFiles) { found.length = maxFiles; note.push(`只显示最新的 ${maxFiles} 个。`) }
  if (privateCount > 0) note.push(`已跳过 ${privateCount} 个疑似凭据文件。`)
  if (deep > 0) note.push(`${deep} 个文件在 ${maxDepth} 层之外，未列出。`)
  return {artifacts: found, deep, privateCount, links, note: note.join('')}
}

const parseItems = text => {
  const out = []
  text.split('\n').forEach((raw, i) => {
    const line = raw.trim()
    if (!line.startsWith('- [ ] ')) return
    const body = line.slice(6).trim()
    if (body && out.length < 40) out.push({line: i + 1, text: body})
  })
  return out
}
const promptFor = item => `按 work/Notes.md 第 ${item.line} 行的计划继续：${item.text}\n`
  + '做完告诉我改了哪些文件、还有哪条没完成；不要改 work/Notes.md 里的勾选项。'

// —— 契约：界面 ——
test('对外接口：@MainActor LumoWorkPlanView() 无参数，外层 NavigationStack 接管，原生 List 无大卡无桌宠', () => {
  assert.match(view, /@MainActor\s+struct LumoWorkPlanView: View/)
  assert.doesNotMatch(view, /init\(/)                    // 无参数、没有自定义 init
  assert.doesNotMatch(viewCode, /NavigationStack/)            // 导航由外层接
  assert.match(view, /List \{/)
  assert.doesNotMatch(view, /LumoSummaryCard|lumoCard\(|gradient|Material|DesktopPet|桌宠/)
  assert.match(view, /\.navigationTitle\("工作台"\)/)
})

test('黑字灰说明：标题走 .primary、说明走 .secondary', () => {
  assert.match(view, /Text\(item\.name\)\.foregroundStyle\(\.primary\)/)
  assert.match(view, /\.font\(\.caption\)\.foregroundStyle\(\.secondary\)/)
  assert.match(view, /Text\("「填入」只把提示词放进输入框，不会自动发送；work\/Notes\.md 和其中的勾选项不会被改动。"\)/)
})

test('work/ 枚举：复用真实 WorkspaceFiles.scan，限深度限数量，符号链接与隐私文件排除，只读不写', () => {
  assert.match(core, /WorkspaceFiles\.scan\(includeDirs: false, limit: LumoWorkLimits\.maxScan\)/)
  assert.match(core, /static let maxDepth = 3/)
  assert.match(core, /static let maxFiles = 240/)
  assert.match(core, /static let maxScan = 800/)
  assert.match(core, /count - 1 > LumoWorkLimits\.maxDepth/)
  assert.match(core, /LumoWorkGuard\.isPrivate\(item\.name\)/)
  assert.match(core, /prefix\(LumoWorkLimits\.maxFiles\)/)
  // 预览/分享前再走一次真实 ToolPath：越界与符号链接都会是 nil
  assert.match(core, /var url: URL\? \{ ToolPath\("work\/" \+ rel\)\.url \}/)
  // 只读：既有 scan 已用 destinationOfSymbolicLink 跳过链接，这里不出现任何写/删/建目录
  assert.doesNotMatch(core, /\.write\(|removeItem|createDirectory|createFile|forWriting|setAttributes/)
})

test('耗时操作 off main：Task.detached 里跑 LumoWorkReader.load()', () => {
  assert.match(view, /await Task\.detached\(priority: \.userInitiated\) \{ LumoWorkReader\.load\(\) \}\.value/)
  assert.match(core, /static func load\(\) -> LumoWorkSnapshot/)
  assert.match(view, /\.task \{ await reload\(\) \}/)
})

test('产物按类型过滤，点击走 QuickLook 与系统分享', () => {
  assert.match(view, /Picker\("类型", selection: \$filter\)/)
  assert.match(view, /ForEach\(LumoWorkKind\.allCases\)/)
  assert.match(view, /\.filter \{ \$0\.kind == filter \}/)
  assert.match(view, /\.quickLookPreview\(\$preview\)/)
  assert.match(view, /if let url = item\.url \{ preview = url \}/)
  assert.match(view, /ShareLink\(item: url\)/)
})

test('读 work/Notes.md：FileHandle 限字节只读，只认「- [ ] 」行', () => {
  assert.match(core, /static let notesPath = "work\/Notes\.md"/)
  assert.match(core, /static let prefix = "- \[ \] "/)
  const itemsFn = sliceBetween(core, 'static func items(in text: String', '/// 提示词')
  assert.match(itemsFn, /guard line\.hasPrefix\(prefix\) else \{ continue \}/)
  assert.match(itemsFn, /guard !body\.isEmpty else \{ continue \}/)
  assert.match(core, /FileHandle\(forReadingFrom: url\)/)
  assert.match(core, /read\(upToCount: LumoWorkLimits\.maxNotesBytes\)/)
  assert.match(core, /String\(decoding: data, as: UTF8\.self\)/)
})

test('手动填入：先判空再写 ChatEngine.shared.draft，不发送、不改原文件、有反馈', () => {
  const fillFn = sliceBetween(view, 'private func fill(', '/// 枚举与读 Notes.md')
  const guardAt = fillFn.indexOf('guard engine.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty')
  const writeAt = fillFn.indexOf('engine.draft = prompt')
  assert.ok(guardAt > 0 && writeAt > guardAt, '必须先判空再赋值')
  assert.match(fillFn, /notice = "输入框里已经有内容，没有覆盖。请先自己清空，再点一次「填入」。"\s*\n\s*return/)
  assert.match(fillFn, /notice = "已填入输入框，还没有发送。请确认内容后自己点发送。"/)
  assert.equal((view.match(/engine\.draft = /g) || []).length, 1)  // 视图里只有这一处写草稿
  assert.doesNotMatch(swift, /\.send\(|running = true|ChatEngine\.shared\.send/)
  // fill 只由用户点按触发：一处定义 + 计划行 + 快捷指令行
  assert.equal((view.match(/fill\(/g) || []).length, 3)
  assert.match(view, /\.alert\("提示", isPresented: Binding\(get: \{ !notice\.isEmpty \}/)
})

test('iOS 17+ Shortcuts AppIntent：本机执行、不改权限、不读文件、不唤起别的 App、不要 App Group', () => {
  assert.match(core, /^import AppIntents$/m)
  assert.match(core, /@available\(iOS 17\.0, \*\)\s*\n\s*struct LumoWorkPlanIntent: AppIntent/)
  const intent = sliceBetween(core, '@available(iOS 17.0, *)')
  assert.match(intent, /static let openAppWhenRun = true/)
  assert.match(intent, /guard UIApplication\.shared\.isProtectedDataAvailable/)   // 锁定时不可用
  assert.match(intent, /@Parameter\(title: "任务提示词"/)
  assert.match(intent, /LumoWorkHandoff\.offer\(text\)/)
  assert.ok(intent.indexOf('isProtectedDataAvailable') < intent.indexOf('LumoWorkHandoff.offer(text)'))
  assert.doesNotMatch(intent, /ToolPath|WorkspaceFiles|FileManager|FileHandle|Data\(|UserDefaults|URLSession/)  // 不隐式访问文件
  assert.doesNotMatch(intent, /\.open\(|openURL|canOpenURL/)                                                   // 不唤起其他 App
  assert.doesNotMatch(swiftCode, /suiteName|group\.|App Group|UserDefaults\(suite/)                                 // 不要求 app group
  // 交接只在内存里，并用通知接线：视图监听、离开前台即清空
  assert.match(core, /Notification\.Name\("lumo\.workplan\.handoff"\)/)
  assert.match(view, /onReceive\(NotificationCenter\.default\.publisher\(for: LumoWorkHandoff\.changed\)\)/)
  assert.match(view, /LumoWorkHandoff\.clear\(\)/)
})

// —— 真实临时文件回归 ——
test('真实临时目录：深度/数量上限、符号链接、隐私文件与隐藏文件的排除', () => {
  const root = mkdtempSync(path.join(tmpdir(), 'work-plan-'))
  try {
    mkdirSync(path.join(root, 'assets/sub'), {recursive: true})
    mkdirSync(path.join(root, 'a/b/c'), {recursive: true})
    mkdirSync(path.join(root, 'a/b/c/d'), {recursive: true})
    writeFileSync(path.join(root, 'index.html'), '<h1>hi</h1>')
    writeFileSync(path.join(root, 'assets/app.css'), 'body{}')
    writeFileSync(path.join(root, 'assets/sub/deep.md'), '# 3 层内')
    writeFileSync(path.join(root, 'a/b/c/echo.json'), '{}')            // depth 3，仍允许
    writeFileSync(path.join(root, 'a/b/c/d/too-deep.md'), 'x')         // depth 4，超限
    writeFileSync(path.join(root, 'api_token.txt'), 'secret')
    writeFileSync(path.join(root, 'ios.p12'), 'bin')
    writeFileSync(path.join(root, '.hidden.md'), 'x')
    symlinkSync(path.join(root, 'index.html'), path.join(root, 'link.html'))
    symlinkSync(path.join(root, 'assets'), path.join(root, 'linked-dir'))

    const r = scanWork(root)
    assert.deepEqual(r.artifacts.map(a => a.rel).sort(),
      ['a/b/c/echo.json', 'assets/app.css', 'assets/sub/deep.md', 'index.html'])
    assert.equal(r.deep, 1)
    assert.equal(r.privateCount, 2)
    assert.equal(r.links, 2)
    assert.match(r.note, /已跳过 2 个疑似凭据文件。/)
    assert.match(r.note, /1 个文件在 3 层之外，未列出。/)
    assert.ok(!r.artifacts.some(a => a.rel.includes('token') || a.rel.startsWith('.')))
    assert.equal(r.artifacts.find(a => a.rel === 'index.html').kind, 'web')

    // 数量上限：超过 maxFiles 只留最新的 240 个并给出说明
    const big = mkdtempSync(path.join(tmpdir(), 'work-plan-big-'))
    try {
      for (let i = 0; i < 250; i++) {
        const f = path.join(big, `f${String(i).padStart(3, '0')}.md`)
        writeFileSync(f, String(i))
        const t = 1_700_000_000 + i
        utimesSync(f, t, t)
      }
      const many = scanWork(big)
      assert.equal(many.artifacts.length, 240)
      assert.equal(many.artifacts[0].rel, 'f249.md')   // 最新在前
      assert.match(many.note, /只显示最新的 240 个。/)
    } finally { rmSync(big, {recursive: true, force: true}) }
  } finally { rmSync(root, {recursive: true, force: true}) }
})

test('真实 Notes.md：只把「- [ ] 」转成计划，提示词只读原文件', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'work-notes-'))
  try {
    const file = path.join(dir, 'Notes.md')
    const original = [
      '# 本周计划',
      '- [x] 已经做完的',
      '',
      '  - [ ] 缩进的也算一条',
      '- [ ] ',
      '- [ ] 生成离线 index.html 并预览',
      '- [ ] 预览后核对计数=2',
      '正文里提到 - [ ] 但不在行首'
    ].join('\n')
    writeFileSync(file, original)
    const items = parseItems(readFileSync(file, 'utf8'))
    assert.deepEqual(items, [
      {line: 4, text: '缩进的也算一条'},
      {line: 6, text: '生成离线 index.html 并预览'},
      {line: 7, text: '预览后核对计数=2'}
    ])
    const p = promptFor(items[1])
    assert.equal(p, '按 work/Notes.md 第 6 行的计划继续：生成离线 index.html 并预览\n'
      + '做完告诉我改了哪些文件、还有哪条没完成；不要改 work/Notes.md 里的勾选项。')
    assert.ok(p.includes('第 6 行') && p.includes(items[1].text) && p.includes('不要改 work/Notes.md'))
    assert.equal(readFileSync(file, 'utf8'), original, '读取计划不能改动 Notes.md')
    // Swift 侧的模板与镜像一致
    assert.match(core, /"按 \\\(notesPath\) 第 \\\(item\.line\) 行的计划继续：\\\(item\.text\)\\n"/)
    assert.match(core, /"做完告诉我改了哪些文件、还有哪条没完成；不要改 \\\(notesPath\) 里的勾选项。"/)
  } finally { rmSync(dir, {recursive: true, force: true}) }
})

test('草稿保护镜像：空草稿才填入，非空草稿保留并给出反馈，从不自动发送', () => {
  const fillMirror = (state, prompt) => {
    if (state.draft.trim()) {
      state.notice = '输入框里已经有内容，没有覆盖。请先自己清空，再点一次「填入」。'
      return false
    }
    state.draft = prompt
    state.notice = '已填入输入框，还没有发送。请确认内容后自己点发送。'
    return true
  }
  const prompt = promptFor({line: 6, text: '生成离线 index.html 并预览'})
  const empty = {draft: '   ', notice: ''}
  assert.equal(fillMirror(empty, prompt), true)
  assert.equal(empty.draft, prompt)
  assert.match(empty.notice, /还没有发送/)
  const busy = {draft: '我自己的问题', notice: '', sent: 0}
  assert.equal(fillMirror(busy, prompt), false)
  assert.equal(busy.draft, '我自己的问题')
  assert.equal(busy.sent, 0)
  assert.equal(busy.notice, '输入框里已经有内容，没有覆盖。请先自己清空，再点一次「填入」。')
  // 源码里的两条反馈文案与镜像逐字一致
  assert.ok(view.includes(busy.notice))
  assert.ok(view.includes(empty.notice))
})
