import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'

// 只检查源文件与模拟数据；Node 镜像不代替 iOS 类型检查和设备验收。
const source = path => readFileSync(new URL('../../MinisKit/' + path, import.meta.url), 'utf8')
const core = source('Core/LumoTaskBoard.swift')
const view = source('Views/LumoTaskBoardView.swift')
const image = source('Core/LumoVisualCheck.swift')
const plan = source('Core/LumoWorkPlan.swift')
const swift = core + view
const key = s => s.trim().toLowerCase().split(/\s+/u).join(' ')
const titleLimit = Number(/title.utf8.count > (\d+)/.exec(core)[1])
const maxTasks = Number(/static let limit = (\d+)/.exec(core)[1])
const suspect = s => /密码|验证码|令牌|api[-_ ]?key|token|bearer |sk-[\w-]{12,}/i.test(s)
function preview(raw, existing) {
  const marker = /static let prefix = "([^"]+)"/.exec(plan)[1]
  const keys = new Set(existing.map(key))
  return raw.split(/\r\n?|\n/).map(x => x.trim()).filter(x => x.startsWith(marker))
    .map(x => x.slice(marker.length).trim()).filter(Boolean).slice(0, 300)
    .filter(x => {
      if (Buffer.byteLength(x) > titleLimit || suspect(x) || keys.has(key(x))) return false
      keys.add(key(x)); return true
    })
}

test('入口仅接外层导航；无网络、凭据日志、自动发送或分享接口', () => {
  assert.match(view, /@MainActor\s+struct LumoTaskBoardView: View/)
  assert.match(view, /List \{/)
  assert.doesNotMatch(swift, /NavigationStack|UserDefaults|URLSession|\.send\(|\.openURL\(|print\(|NSLog\(|UIPasteboard|PHPhotoLibrary|UIActivityViewController/)
  assert.match(core, /TerminalTrace\.redact\(text\) != text/)
  assert.match(core, /LumoWorkGuard\.isPrivate\(text\)/)
})

test('只读预览：CRLF、已完成、空行、重复、过长和疑似凭据；确认只追加选中项', () => {
  const existing = ['测试   UI']
  const text = ['# 标题', ' - [ ] 测试 ui', '- [x] 完成', ' - [ ] ', ' - [ ] 核对截图', '- [ ] 核对截图',
    '正文 - [ ] 其他', '- [ ] 密码', '- [ ] token=示例', '- [ ] ' + '长'.repeat(201), '- [ ] 复查表格'].join('\r\n')
  const batch = preview(text, existing)
  assert.deepEqual(batch, ['核对截图', '复查表格'])
  assert.deepEqual(existing, ['测试   UI'])
  const selected = [...existing, batch[1]]
  assert.deepEqual(preview(text, selected), ['核对截图'])
  assert.equal(preview(Array.from({length: 310}, (_, i) => `- [ ] ${i}`).join('\n'), []).length, 300)
  const body = core.slice(core.indexOf('struct LumoBoardImport'), core.indexOf('private enum LumoBoardFile'))
  assert.match(body, /ToolPath\(LumoWorkPlan.notesPath\).url/)
  assert.match(body, /FileHandle\(forReadingFrom: url\)/)
  assert.match(body, /read\(upToCount: cap \+ 1\)/)
  assert.match(body, /LumoWorkPlan.items\(in: text, limit: 300\)/)
  assert.match(body, /item.issue == nil, keys.insert\(item.key\).inserted/)
  assert.doesNotMatch(body, /write\(|removeItem|createDirectory/)
  assert.match(view, /Button\("确认导入.*confirm\(preview\)/)
  assert.match(view, /batch.tasks.filter \{ selected.contains\(\$0.id\) \}/)
})

const missing = t => t.questions.filter(q => q.required && !q.answer.trim()).length
const canSave = t => t.questions.length <= 8 && t.questions.every(q => q.label.trim() && !suspect(q.label + q.answer)) &&
  (t.progress < 100 || missing(t) === 0)
const fill = (state, task) => {
  if (state.draft || !canSave(task) || missing(task)) return false
  state.draft = [task.title, ...task.questions.filter(q => q.answer.trim()).map(q => q.answer)].join('\n')
  return true
}

test('问题卡保存后再打开：空白必填阻止完成/填入，选填允许空，多次编辑保留进度', () => {
  const original = {title: '评审', progress: 45, questions: [
    {label: '日期', required: true, answer: '周四'}, {label: '地点', required: true, answer: '  \n'},
    {label: '备注', required: false, answer: ''}]}
  assert.equal(canSave(original), true)
  const item = JSON.parse(JSON.stringify(original))
  assert.equal(item.progress, 45)
  assert.equal(missing(item), 1)
  item.progress = 100
  const state = {draft: '', sent: 0}
  assert.equal(canSave(item), false)
  assert.equal(fill(state, item), false)
  item.questions[1].answer = '验证码'
  assert.equal(canSave(item), false)
  item.questions[1].answer = '会议室'
  assert.equal(canSave(item), true)
  assert.equal(fill(state, item), true)
  assert.equal(state.draft, '评审\n周四\n会议室')
  for (const draft of ['我的问题', '   ']) {
    state.draft = draft
    assert.equal(fill(state, item), false)
    assert.equal(state.draft, draft)
  }
  assert.equal(state.sent, 0)
  assert.match(core, /required && Self.trim\(\$0.answer\).isEmpty/)
  assert.match(core, /done && missing > 0/)
  assert.equal(view.match(/engine.draft = /g).length, 1)
  assert.match(view, /guard saved == task, task.missing == 0, board.tasks.contains\(task\)[\s\S]*?guard engine.draft.isEmpty[\s\S]*?engine.draft = task.prompt/)
  assert.match(view, /Button\("填入聊天草稿"\) \{ fill\(\) \}/)
})

test('本地队列有容量限制，失败不更新内存，旧快照不可覆盖新版本', () => {
  let state = ['原任务']
  const replace = (old, list, fail = false) => {
    if (state[0] !== old || list.length > maxTasks || fail) return false
    state = [...list]; return true
  }
  assert.equal(replace('原任务', ['已修改'], true), false)
  assert.deepEqual(state, ['原任务'])
  assert.equal(replace('原任务', ['已修改']), true)
  assert.equal(replace('原任务', []), false)
  assert.equal(replace('已修改', Array(maxTasks + 1).fill('a')), false)
  assert.deepEqual(state, ['已修改'])
  assert.match(core, /\.applicationSupportDirectory/)
  assert.match(core, /isExcludedFromBackup = true/)
  assert.match(core, /firstIndex\(of: old\)/)
  assert.match(core, /guard ready, !busy/)
  assert.match(core, /try LumoBoardFile.write\(snapshot\)[\s\S]*?tasks = snapshot/)
  assert.equal((core.match(/\[\.atomic, \.completeFileProtection\]/g) || []).length, 2)
})

test('跨页表头与逐行换页，不吞掉中文结果或把问答放入报告', () => {
  const table = core.slice(core.indexOf('private enum LumoBoardTable'))
  assert.match(table, /UIGraphicsPDFRenderer/)
  assert.match(table, /CTTypesetterSuggestLineBreak/)
  assert.match(table, /guard count > 0/)
  assert.match(table, /offset \+= count/)
  assert.match(table, /if newPage \{ startPage\(\) \}/)
  assert.match(table, /label\(item.status/)
  assert.match(table, /if results && !item.result.isEmpty/)
  assert.doesNotMatch(table, /questions|answer|\.prompt/)
  const lines = Array.from({length: 129}, (_, i) => `第 ${i + 1} 个中文结果 🗂️`)
  const pages = [[]]
  let y = 108
  for (const line of lines) {
    if (y + 22 > 780) { pages.push([]); y = 108 }
    pages.at(-1).push(line); y += 21
  }
  assert.equal(pages.length, 5)
  assert.deepEqual(pages.flat(), lines)
})

test('仅手动生成；单图在后台用既有 ImageIO 限尺寸降采样；关闭和取消均清理', () => {
  assert.match(view, /PhotosPicker\(selection: \$picked, matching: \.images\)/)
  assert.match(view, /Task.detached\(priority: \.userInitiated\) \{\s+try LumoVisualCheck.downsample\(data\)/)
  assert.match(image, /CGImageSourceCreateThumbnailAtIndex/)
  assert.match(image, /data.count <= maxBytes/)
  assert.match(view, /Button\("生成并预览 PDF".*generate\(\)/)
  assert.match(view, /\.quickLookPreview\(\$report.preview\)/)
  assert.match(view, /LumoBoardPDF.shared.remove\(oldValue\)/)
  assert.match(view, /guard !Task.isCancelled else \{ await LumoBoardPDF.shared.remove\(url\)/)
  assert.match(core, /temporaryDirectory.appendingPathComponent\("LumoBoardReports"/)
  assert.match(core, /UUID\(\).uuidString\).appendingPathExtension\("pdf"\)/)
  assert.match(core, /\.protectionKey: FileProtectionType.complete/)
  assert.match(core, /FileManager.default.removeItem\(at: file\)/)
})
