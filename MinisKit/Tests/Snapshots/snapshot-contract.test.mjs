// 工作区快照 / 历史还原的源码契约测试（不需要 Swift 编译器，纯静态核对）。
// 运行：node --test Tests/Snapshots/*.test.mjs
// Swift 行为测试见同目录 SnapshotCheck.swift（与 Core/WorkspaceSnapshots.swift 一起编译）。

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const src = (rel) => readFileSync(join(here, '..', '..', rel), 'utf8')

const store = src('MinisKit/Core/WorkspaceSnapshots.swift')
const tools = src('MinisKit/Core/Tools.swift')
const access = src('MinisKit/Core/ToolAccess.swift')
const listView = src('MinisKit/Views/EditorView.swift')
const editorView = src('MinisKit/Views/WorkspaceEditorView.swift')
const historyView = src('MinisKit/Views/WorkspaceHistoryView.swift')
const check = src('Tests/Snapshots/SnapshotCheck.swift')

test('快照仓库可独立编译：不依赖 UIKit / ToolRunner / 视图', () => {
  assert.doesNotMatch(store, /import\s+UIKit/)
  assert.doesNotMatch(store, /import\s+SwiftUI/)
  assert.doesNotMatch(store, /\bToolRunner\b/)
  assert.match(store, /^import Foundation$/m)
  assert.match(store, /final class WorkspaceSnapshotStore/)
  // 共享实例自己算 Documents/work 与 Application Support，与 ToolRunnerWorkRoot 同一路径
  assert.match(store, /appendingPathComponent\("work"/)
  assert.match(store, /applicationSupportDirectory/)
})

test('安全：只允许 work/ 内的相对路径，拒绝越界与符号链接', () => {
  assert.match(store, /func normalize\(/)
  assert.match(store, /if p == "\.\." \{ return nil \}/)
  assert.match(store, /destinationOfSymbolicLink\(atPath: u\.path\)/)
  // 任何一级是符号链接就返回 nil
  assert.match(store, /if \(try\? fm\.destinationOfSymbolicLink\(atPath: u\.path\)\) != nil \{ return nil \}/)
  // 解析后的路径必须在 workRoot 之内
  assert.match(store, /guard path\.hasPrefix\(prefix\) else \{ return nil \}/)
  // 拒绝非法编码
  assert.match(store, /guard !raw\.utf8\.contains\(0\) else \{ return nil \}/)
})

test('防止循环：快照目录位于 work/ 之外，落在 work/ 内直接拒绝', () => {
  assert.match(store, /var storeIsSafe: Bool/)
  assert.match(store, /guard storeIsSafe else/)
  assert.match(store, /快照目录不能位于 work\/ 内/)
  // 应用内共享实例：若异常落进 work/ 则退到临时目录
  assert.match(store, /temporaryDirectory\.appendingPathComponent\("lumo-workspace-snapshots"/)
  // 目录快照跳过符号链接，并有深度上限
  assert.match(store, /limits\.maxDirDepth/)
})

test('原子写 + 读回校验：失败不假成功', () => {
  assert.match(store, /enum AtomicFile/)
  assert.match(store, /replaceItemAt\(url, withItemAt: tmp\)/)
  assert.match(store, /\.lumo-tmp-/)
  // 写入失败清理临时文件
  assert.match(store, /try\? fm\.removeItem\(at: tmp\)/)
  // 索引与快照内容都读回核对
  assert.match(store, /快照索引写入后校验不一致/)
  assert.match(store, /快照内容写入后校验不一致/)
  // 工具层 write/edit 改走 AtomicFile 并读回
  const writeBody = tools.slice(tools.indexOf('func write(_ path: String'), tools.indexOf('/// 在文件树里搜关键词'))
  assert.match(writeBody, /try AtomicFile\.write\(data, to: u\)/)
  assert.ok(writeBody.includes('写入 \\(path) 后校验不一致，未确认成功'), 'write 缺少读回校验')
  assert.doesNotMatch(writeBody, /try content\.write\(to: u/)
  const editBody = tools.slice(tools.indexOf('func edit(_ path: String'), tools.indexOf('/// 联网搜索'))
  assert.match(editBody, /try AtomicFile\.write\(Data\(text\.utf8\), to: u\)/)
  assert.ok(editBody.includes('写入 \\(path) 后校验不一致，未确认成功'), 'edit 缺少读回校验')
  assert.doesNotMatch(editBody, /try text\.write\(to: u/)
})

test('容量与数量限制齐全', () => {
  for (const key of ['maxFileBytes', 'maxDirFiles', 'maxDirBytes', 'maxEntries', 'maxEntriesPerPath', 'maxTotalBytes']) {
    assert.match(store, new RegExp(`${key}\\s*=\\s*\\d`), `缺少上限 ${key}`)
  }
  assert.match(store, /超过单文件快照上限/)
  assert.match(store, /超过单次快照上限/)
  assert.match(store, /超过单次快照容量上限/)
  assert.match(store, /一次目录快照|层级过深/)
  assert.match(store, /同组任一条被丢弃，整组一起丢弃/)
})

test('快照失败 = 拒绝修改；工具说成功不算数，要核验 + 回滚', () => {
  // ToolRunner.run：先快照，失败即拒绝
  assert.match(tools, /let before = captureWorkspaceSnapshot\(name: name, args: args\)/)
  assert.match(tools, /if let refusal = before\.refusal \{ return refusal \}/)
  assert.match(tools, /修改前快照失败，已取消/)
  // 失败且文件未变则丢弃快照
  assert.match(tools, /WorkspaceSnapshots\.shared\.discardIfUnchanged\(snapshots\)/)
  // 成功后核验落盘，不一致回滚并报错
  assert.match(tools, /if let problem = verifyWorkspaceChange\(name: name, args: args, before: snapshots\) \{/)
  assert.match(tools, /let note = WorkspaceSnapshots\.shared\.rollback\(snapshots\)/)
  assert.ok(tools.includes('return "error: \\(problem)；\\(note)"'), '回滚说明未写进错误信息')
  // 覆盖的操作范围：fs_write / fs_edit / fs_delete
  assert.match(tools, /\["fs_write", "fs_edit", "fs_delete"\]\.contains\(name\)/)
  // 只对 work/ 生效，creative/scripts 仍走 prepareChange
  assert.match(tools, /p\.area == "work"/)
  // 核验内容：write 逐字节比对、edit 检查是否真的变了、delete 检查是否真删掉
  assert.match(tools, /if current != expected \{/)
  assert.match(tools, /original == current \{/)
  assert.ok(tools.includes('删除未生效：\\(target) 仍然存在'), 'fs_delete 缺少核验')
})

test('可恢复被删除的文件：删除前留快照，还原可重建文件与目录', () => {
  assert.match(store, /case absent/)
  assert.match(store, /kind: \.absent/)
  assert.match(store, /func restore\(_ snapshot: WorkspaceSnapshot, capturingCurrent: Bool = true\) throws -> String/)
  // 还原前先校验快照内容完整，再动真实文件
  assert.match(store, /先校验快照内容完整可用，再动真实文件/)
  assert.match(store, /快照内容丢失，无法还原/)
  assert.match(store, /快照内容校验失败，无法还原/)
  // absent 快照还原 = 删除新建项，并复核已删除
  assert.ok(store.includes('还原 \\(rel) 后文件仍存在'), 'absent 还原缺少复核')
  // 目录整组还原
  assert.match(store, /targets = list\.filter \{ \$0\.group == g \}/)
  assert.ok(store.includes('重建目录 \\(rel) 失败'), '目录还原缺少错误处理')
  assert.ok(store.includes('重建 \\(madeDirs) 个目录'), '目录还原缺少结果汇报')
  // 还原本身可撤销
  assert.match(store, /capture\(e\.rel, reason: "restore"\)/)
})

test('工作区列表：删除前快照、历史入口、可还原', () => {
  assert.match(listView, /@State private var showHistory = false/)
  assert.match(listView, /Label\("历史快照（可还原）", systemImage: "clock\.arrow\.circlepath"\)/)
  assert.match(listView, /\.sheet\(isPresented: \$showHistory, onDismiss: \{ reload\(\) \}\) \{\s*WorkspaceHistoryView\(\)/)
  assert.match(listView, /WorkspaceSnapshots\.shared\.capture\("work\/" \+ item\.rel, reason: "workspace_delete"\)/)
  // 快照失败不删除
  assert.match(listView, /删除前快照失败，已取消删除/)
  // 删除后复核
  assert.match(listView, /删除后文件仍存在，操作未完成/)
  // 明确告知可还原，而不是旧的「无法恢复」
  assert.doesNotMatch(listView, /无法恢复/)
})

test('编辑器：保存前快照、原子写、校验、还原上一版本、缺失文件可找回', () => {
  const saveBody = editorView.slice(editorView.indexOf('private func save()'), editorView.indexOf('private func restoreLatest()'))
  assert.match(saveBody, /WorkspaceSnapshots\.shared\.capture\("work\/" \+ rel, reason: "editor_save"\)/)
  assert.match(saveBody, /saveError = "保存前快照失败，未保存/)
  assert.match(saveBody, /try AtomicFile\.write\(data, to: u\)/)
  assert.match(saveBody, /保存后校验不一致，未确认成功/)
  // 失败时不更新 original/savedAt（保持未保存状态，不假成功）
  const beforeOriginal = saveBody.slice(0, saveBody.indexOf('original = text'))
  assert.doesNotMatch(beforeOriginal, /savedAt = Date\(\)/)
  // 删除前快照
  assert.match(editorView, /capture\("work\/" \+ rel, reason: "editor_delete"\)/)
  assert.match(editorView, /删除前快照失败，未删除/)
  // 一键还原 & 历史
  assert.match(editorView, /WorkspaceSnapshots\.shared\.latest\(for: "work\/" \+ rel\)/)
  assert.match(editorView, /Label\("还原上一版本", systemImage: "arrow\.uturn\.backward"\)/)
  assert.match(editorView, /WorkspaceHistoryView\(rel: rel\)/)
  assert.match(editorView, /LumoGradientButton\(title: "从快照还原", icon: "arrow\.uturn\.backward"\)/)
  assert.doesNotMatch(editorView, /无法恢复/)
})

test('历史界面：一键还原 / 整组还原 / 删除记录 / 清空', () => {
  assert.match(historyView, /struct WorkspaceHistoryView: View/)
  assert.match(historyView, /WorkspaceSnapshots\.shared\.snapshots\(for: scope\)/)
  assert.match(historyView, /WorkspaceSnapshots\.shared\.restore\(target\)/)
  assert.match(historyView, /WorkspaceSnapshots\.shared\.discard\(row\.entries\)/)
  assert.match(historyView, /WorkspaceSnapshots\.shared\.clear\(\)/)
  assert.match(historyView, /"还原整组" : "一键还原"/)
  assert.match(historyView, /原本不存在 · 还原将删除这个新建项/)
  assert.match(historyView, /还原失败：/)
})

test('ToolAccess：只读名单加入新工具，且不算写操作', () => {
  const ro = access.slice(access.indexOf('switch name'), access.indexOf('default: return 1'))
  for (const name of ['fs_stat', 'fs_read_many', 'url_inspect', 'text_find_replace', 'tool_list']) {
    assert.match(ro, new RegExp(`"${name}"`), `只读名单缺少 ${name}`)
  }
  const mutations = access.slice(access.indexOf('static let mutations'), access.indexOf('static func minimum'))
  for (const name of ['fs_stat', 'fs_read_many', 'url_inspect', 'text_find_replace', 'tool_list']) {
    assert.doesNotMatch(mutations, new RegExp(`"${name}"`), `${name} 不应算写操作`)
  }
  // 原有写操作名单不变
  for (const name of ['fs_write', 'fs_edit', 'fs_mkdir', 'fs_move', 'fs_copy', 'fs_delete', 'download_file']) {
    assert.match(mutations, new RegExp(`"${name}"`), `写操作名单缺少 ${name}`)
  }
})

test('MiniUtilities：specs 合入 + 分发语句原样接入', () => {
  const specs = tools.slice(tools.indexOf('static var specs: [ToolSpec]'), tools.indexOf('static var modelSpecs'))
  assert.match(specs, /all \+= MiniUtilities\.specs/)
  // 必须在去重与排序之前合入，且只写一次
  assert.equal(specs.match(/MiniUtilities\.specs/g).length, 1)
  assert.ok(specs.indexOf('all += MiniUtilities.specs') < specs.indexOf('var seen = Set<String>()'))
  assert.ok(specs.indexOf('all += MiniUtilities.specs') < specs.indexOf('out.sorted'))

  const dispatch = tools.slice(tools.indexOf('private func dispatch('), tools.indexOf('// MARK: 安装'))
  assert.match(dispatch, /if let result = await MiniUtilities\.run\(name, args\) \{ return result \}/)
  assert.equal(dispatch.match(/MiniUtilities\.run/g).length, 1)
})

test('Swift 行为测试覆盖关键场景', () => {
  for (const needle of [
    'WorkspaceSnapshotStore(workRoot: work, storeRoot: store)',
    'absent 还原应移除新建文件',
    '覆盖写还原失败',
    '被删文件没有恢复',
    '目录快照缺少 dir 条目',
    '应拒绝越界路径',
    '应拒绝符号链接',
    '快照目录在 work/ 内应直接拒绝',
    '超过单文件上限应抛错，不能假装成功',
    '快照失败不应留下半条记录',
    '每路径最多 2 个版本',
    '总条数上限 3',
    '还原后应留下可撤销的快照',
    '快照内容被篡改时应拒绝还原',
    '还原失败不应改动现有文件',
    '未改动应丢快照',
    '文件已改动时不能丢快照',
  ]) {
    assert.ok(check.includes(needle), `SnapshotCheck.swift 缺少断言：${needle}`)
  }
})
