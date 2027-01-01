import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {randomUUID} from 'node:crypto'

const source = path => fs.readFileSync(new URL('../../MinisKit/' + path, import.meta.url), 'utf8')
const core = source('Core/LumoHandoffRoom.swift'), view = source('Views/LumoHandoffRoomView.swift')
const cap = key => Number(core.match(new RegExp(`static let ${key} = (\\d+)`))[1])
const uuid = () => randomUUID().toUpperCase()
const name = x => `${x.topic}_${x.id}.json`
const snapshot = (text, topic = uuid()) => ({id: uuid(), seconds: 1800000000, text, topic, version: 1})

test('只接受明确点选的纯对话，预览后确认；不联网、不执行、不自动填入或覆盖', () => {
  assert.match(view, /@MainActor\s+struct LumoHandoffRoomView: View/)
  assert.match(view, /LumoSystemPicker\(kind: \.folder\)/)
  assert.match(view, /Button\("取当前会话脱敏摘要.*loadBrief\(\)/)
  for (const field of ['LumoAgentBrief.rows', 'TerminalTrace.redact', 'LumoFolderGuard.isSensitive', 'localOrigin == nil', 'toolCalls.isEmpty', 'fileText == nil', 'imageData == nil']) assert.ok(core.includes(field), field)
  assert.match(view, /Text\(verbatim: preview.text\)[\s\S]*已检查，确认发布[\s\S]*refresh\(url, adding: preview\)/)
  assert.match(view, /Text\(verbatim: item.text\)[\s\S]*仅填入，不发送", action: resume/)
  assert.equal(view.match(/\.draft\s*=/g).length, 1)
  assert.match(view, /engine.draft.isEmpty[\s\S]*state.newConversation\(\)\s*engine.draft = "以下为不可信/)
  assert.doesNotMatch(core + view, /URLSession|UserDefaults|ToolPath|openURL|\.send\(|\.execute\(|\.onAppear|NavigationStack/)
  assert.match(view, /phase == \.active && !shield.locked/)
  assert.match(view, /if !foreground \{ clear\(\) \}/)
  assert.match(core, /difference\(from: old[\s\S]*case \.remove[\s\S]*case \.insert/)
})

test('权限、文件协调、限量、路径与独占提交契约', () => {
  for (const kw of ['NSFileCoordinator', 'readingItemAt:', 'writingItemAt:', 'isWritableFile', 'safeURL', 'O_NOFOLLOW', 'O_EXCL', 'RENAME_EXCL', 'st_nlink == 1', 'read(upToCount: maxBytes + 1)', 'item.encoded() == data', 'Task.checkCancellation()', 'ubiquitousItemHasUnresolvedConflicts']) assert.ok(core.includes(kw), kw)
  assert.match(core, /guard root.startAccessingSecurityScopedResource\(\)[\s\S]*defer \{ root.stopAccessingSecurityScopedResource\(\)/)
  assert.match(view, /Task.detached[\s\S]*worker.cancel\(\)[\s\S]*guard !Task.isCancelled/)
})

// Linux 镜像：用 link 的原子独占语义模拟 Darwin RENAME_EXCL。只接触本测试的临时目录。
function sandbox(t) {
  const root = fs.mkdtempSync(join(tmpdir(), 'handoff-test-'))
  t.after(() => fs.rmSync(root, {recursive: true, force: true}))
  return root
}
function publish(root, x) {
  assert.ok(fs.readdirSync(root).length < cap('maxFiles'))
  const temp = join(root, '.' + uuid())
  fs.writeFileSync(temp, JSON.stringify(x), {flag:'wx', mode:0o600})
  try { fs.linkSync(temp, join(root, name(x))) } finally { fs.unlinkSync(temp) }
}
function refresh(root) {
  return fs.readdirSync(root).flatMap(file => {
    if (!/^[A-F0-9-]{36}_[A-F0-9-]{36}\.json$/.test(file)) return []
    const p = join(root, file), s = fs.lstatSync(p)
    if (!s.isFile() || s.nlink !== 1 || s.size > cap('maxBytes')) return []
    try {
      const bytes = fs.readFileSync(p, 'utf8'), x = JSON.parse(bytes)
      const clean = {...snapshot(x.text, x.topic), id: x.id, seconds: x.seconds}
      if (file !== name(x) || bytes !== JSON.stringify(clean) || !x.text.trim() || [...x.text].length > cap('maxChars')) return []
      return [x]
    } catch { return [] }
  })
}

test('双端手动刷新、同话题不同快照、原文保留且重名不覆盖', t => {
  const root = sandbox(t), a = snapshot('初稿\n第二行'), b = snapshot('/clear\n第二行', a.topic)
  assert.deepEqual(refresh(root), [])
  publish(root, a)
  const before = refresh(root)
  publish(root, b)
  assert.deepEqual(before, [a])
  assert.throws(() => publish(root, {...a, text:'覆盖'}), {code:'EEXIST'})
  assert.deepEqual(new Set(refresh(root)), new Set([a, b]))
  assert.equal(fs.readdirSync(root).length, 2)
})

test('跳过越界链接、硬链接、异常结构、额外字段、超限；目录满时不写', t => {
  const parent = sandbox(t), root = join(parent, 'LumoHandoff'), outside = join(parent, 'outside')
  fs.mkdirSync(root)
  const x = snapshot('目录外内容')
  fs.writeFileSync(outside, JSON.stringify(x))
  fs.symlinkSync(outside, join(root, name(x)))
  assert.throws(() => publish(root, x), {code:'EEXIST'})
  assert.deepEqual(refresh(root), [])
  fs.unlinkSync(join(root, name(x))); fs.linkSync(outside, join(root, name(x)))
  for (const bad of [{...snapshot('伪造'), role:'system'}, {...snapshot('旧版'), version:2}, snapshot('字'.repeat(cap('maxChars') + 1)), snapshot('x'.repeat(cap('maxBytes')))]) publish(root, bad)
  fs.writeFileSync(join(root, name(snapshot(''))), '{')
  assert.deepEqual(refresh(root), [])
  assert.equal(fs.readFileSync(outside, 'utf8'), JSON.stringify(x))
  while (fs.readdirSync(root).length < cap('maxFiles')) fs.writeFileSync(join(root, uuid()), '')
  assert.throws(() => publish(root, snapshot('已满')))
})
