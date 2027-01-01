import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'

// 说明：本机没有 Swift 编译器，这里沿用 Tests/PrivateDev 的既有做法——
// 直接读取新增的 Swift 源码做契约断言；凡是「行为」层面的规则，都在注释里标明对应的函数。
const read = file => readFileSync(new URL('../../MinisKit/' + file, import.meta.url), 'utf8')

const core = read('Core/LumoFolderSync.swift')
const model = read('Views/LumoFoldersModel.swift')
const view = read('Views/LumoFoldersView.swift')
const picker = read('Views/LumoSystemPicker.swift')
const swift = [core, model, view, picker].join('\n')

const count = (text, needle) => text.split(needle).length - 1
const sliceBetween = (text, start, end) => {
  const a = text.indexOf(start)
  const b = text.indexOf(end, a + start.length)
  assert.ok(a >= 0 && b > a, `找不到片段：${start} … ${end}`)
  return text.slice(a, b)
}

test('对外接口：@MainActor LumoFoldersView(mode:)，LumoFolderMode 恰好三个 case', () => {
  assert.match(view, /@MainActor\s+struct LumoFoldersView: View/)
  assert.match(view, /init\(mode: LumoFolderMode\)/)
  assert.match(view, /@StateObject private var model: LumoFoldersModel/)
  const enumBody = sliceBetween(core, 'enum LumoFolderMode', 'enum LumoFolderError')
  const cases = [...enumBody.matchAll(/^\s{4}case (\w+)/gm)].map(m => m[1])
  assert.deepEqual(cases, ['shared', 'mounts', 'cloud'])
  // 三个入口都要有中文标题
  assert.match(enumBody, /case \.shared: return "共享文件夹"/)
  assert.match(enumBody, /case \.mounts: return "挂载外部文件夹"/)
  assert.match(enumBody, /case \.cloud: return "iCloud 同步"/)
})

test('共享文件夹：work/Shared，真实导入导出走系统文件选择器', () => {
  // 目录固定在 Documents/work/Shared，AI 的 fs_* 工具（ToolPath）只认 work 前缀
  assert.match(core, /static var workRoot: URL \{ documents\.appendingPathComponent\("work", isDirectory: true\) \}/)
  assert.match(core, /static var directory: URL \{ workRoot\.appendingPathComponent\("Shared", isDirectory: true\) \}/)
  assert.match(core, /static func ensure\(\) throws -> URL/)
  // 导入：复制到 work/Shared，重名默认不覆盖
  const imp = sliceBetween(core, 'static func run(urls: [URL]', '// MARK: - 授权书签')
  assert.match(imp, /try data\.write\(to: target, options: \.atomic\)/)
  assert.match(imp, /target = LumoFolderIO\.uniqueURL\(in: directory, fileName: name\)/)
  assert.match(imp, /LumoFolderGuard\.isInside\(target, root: directory\)/)
  assert.match(imp, /isSymbolicLink|isSymlink\(url\)/)
  assert.match(imp, /isRegularFile == true/)
  // 选择器：导入 asCopy 复制到临时目录；导出用 forExporting
  assert.match(picker, /UIDocumentPickerViewController\(forOpeningContentTypes: \[\.item\], asCopy: true\)/)
  assert.match(picker, /UIDocumentPickerViewController\(forExporting: urls, asCopy: true\)/)
  assert.match(picker, /picker\.allowsMultipleSelection = true/)
  // 导出只是交给系统，不在本机搬动原文件
  const exportFn = sliceBetween(model, 'func beginExport(', 'private func runImport(')
  assert.match(exportFn, /picker = \.exportFiles\(urls\)/)
  assert.doesNotMatch(exportFn, /write|copyItem|removeItem/)
  assert.match(model, /case \.exportFiles:/)
})

test('外部挂载：持久书签 + iOS security scope + 过期重选 + 可移除', () => {
  // 书签：iOS 用 minimalBookmark，解析时 withoutUI 并读 stale
  assert.match(core, /url\.bookmarkData\(options: \.minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil\)/)
  assert.match(core, /URL\(resolvingBookmarkData: bookmark, options: \[\.withoutUI\],/)
  assert.match(core, /bookmarkDataIsStale: &stale/)
  // scope 成对出现，且用完立刻收回
  assert.ok(count(core, 'startAccessingSecurityScopedResource()') >= 4)
  assert.equal(count(core, 'startAccessingSecurityScopedResource()'), count(core, 'stopAccessingSecurityScopedResource()'))
  assert.match(core, /defer \{ if granted \{ url\.stopAccessingSecurityScopedResource\(\) \} \}/)
  // 持久化在本机 Application Support，不进 iCloud 备份
  assert.match(core, /applicationSupportDirectory/)
  assert.match(core, /appendingPathComponent\("LumoFolderSync", isDirectory: true\)/)
  assert.match(core, /values\.isExcludedFromBackup = true/)
  assert.match(core, /static func load\(\) -> LumoFolderRecords/)
  assert.match(core, /static func save\(_ records: LumoFolderRecords\) -> Bool/)
  // 过期/失效 → needsReselect，界面给出「重新选择…」→ 重新 captureBookmark 覆盖同一条记录
  const check = sliceBetween(core, 'static func checkMount(', 'static func renewedBookmark(')
  assert.match(check, /available: usable, needsReselect: !usable/)
  assert.match(view, /mount\.needsReselect \? "重新选择…" : "重新授权…"/)
  assert.match(model, /case \.reselectMount\(let id\)/)
  assert.match(model, /records\.mounts\[index\]\.bookmark = bookmark/)
  // 可移除：只删书签，不删文件
  const removeFn = sliceBetween(model, 'func removeMount(', '/// 打开只读浏览')
  assert.match(removeFn, /records\.mounts\.removeAll \{ \$0\.id == id \}/)
  assert.doesNotMatch(removeFn, /removeItem|copyItem|write\(/)
  assert.match(view, /只会删除 Lumo 保存的授权书签/)
  // 挂载浏览只读：只用 Listing / 导入到 work/Shared，不写外部目录
  assert.match(core, /static func listMount\(bookmark: Data\) -> LumoListing/)
  const importFromMount = sliceBetween(model, 'func importFromMount(', '// MARK: iCloud 专用文件夹')
  assert.match(importFromMount, /LumoFolderImport\.run\(urls: \[source\], into: localDir, overwrite: overwrite\)/)
  assert.doesNotMatch(importFromMount, /LumoFolderIO\.writeAtomic|remoteWriter|coordinatedWrite/)
})

test('iCloud：没有容器 entitlement 就不假称容器同步，只走 Files 文件提供者', () => {
  // 只是探测容器是否存在，用于如实说明；同步完全不使用容器 URL
  const probe = sliceBetween(core, 'static func ubiquityContainerAvailable()', '// MARK: - 扫描一侧目录')
  assert.match(probe, /FileManager\.default\.url\(forUbiquityContainerIdentifier: nil\) != nil/)
  assert.equal(count(core, 'forUbiquityContainerIdentifier'), 1)
  assert.equal(count(core, 'forUbiquityContainerIdentifier'), count(swift, 'forUbiquityContainerIdentifier'))
  assert.equal(count(model, 'forUbiquityContainerIdentifier'), 0)
  assert.equal(count(view, 'forUbiquityContainerIdentifier'), 0)
  // 云端读写走 NSFileCoordinator（Files 提供者），并处理「尚未下载」
  assert.match(core, /NSFileCoordinator\(filePresenter: nil\)/)
  assert.match(core, /coordinate\(readingItemAt: url, options: \[\], error: &coordError\)/)
  assert.match(core, /coordinate\(writingItemAt: url, options: \.forReplacing, error: &coordError\)/)
  assert.match(core, /startDownloadingUbiquitousItem\(at: url\)/)
  assert.match(core, /values\.ubiquitousItemDownloadingStatus == \.notDownloaded/)
  assert.match(core, /throw LumoFolderError\.notDownloaded/)
  // 界面必须如实说明边界
  assert.match(view, /当前构建没有 iCloud 容器 entitlement/)
  assert.match(view, /UIDocumentPicker/)
  assert.match(view, /不读写 App 私有的 iCloud 容器|不访问 App 私有的 iCloud 容器/)
})

test('iCloud：只同步专设目录 LumoShared，不碰云盘其它内容', () => {
  assert.match(core, /static let cloudFolderName = "LumoShared"/)
  const prep = sliceBetween(core, 'static func prepareCloudRoot(', '/// 读取云端（文件提供者）上的一个文件')
  assert.match(prep, /guard name\.lowercased\(\) == LumoFolderGuard\.cloudFolderName\.lowercased\(\) else/)
  assert.match(core, /throw LumoFolderError\.insideSandbox/)
  assert.match(prep, /LumoFolderGuard\.isInside\(url, root: LumoSharedFolder\.documents\)/)
  assert.match(prep, /LumoFolderGuard\.markerName/)
  // 同步两侧的根目录由调用方限定为 work/Shared 与所选专用文件夹
  assert.match(model, /let localScan = LumoFolderScanner\.scanLocalShared\(root: localDir\)/)
  assert.match(model, /let remoteScan = LumoFolderScanner\.scanCloud\(root: remoteURL\)/)
  assert.match(model, /localRoot: localDir,\s*\n\s*remoteRoot: remoteURL/)
  // 扫描只递归所选根目录内部的普通文件；不碰父目录
  assert.match(core, /fm\.enumerator\(at: root, includingPropertiesForKeys: Array\(keys\),/)
  assert.match(view, /只能选择名为|只能选择名为「|名字不符合会被拒绝/)
})

test('安全：拒绝符号链接与目录越界，隐藏/凭据文件不进同步', () => {
  // 符号链接：三种检测（destinationOfSymbolicLink / isSymbolicLinkKey / isSymlink）
  assert.match(core, /destinationOfSymbolicLink\(atPath: url\.path\)/)
  assert.match(core, /isSymbolicLinkKey/)
  assert.match(core, /values\?\.isSymbolicLink == true/)
  assert.match(core, /static func safeURL\(root: URL, relativePath: String\) -> URL\?/)
  const safe = sliceBetween(core, 'static func safeURL(', 'static func ensureParent(')
  assert.match(safe, /LumoFolderGuard\.isSafeRelativePath\(relativePath\)/)
  assert.match(safe, /destinationOfSymbolicLink/)
  assert.match(safe, /guard LumoFolderGuard\.isInside\(url, root: root\) else \{ return nil \}/)
  // 越界：相对路径不许 .. / 绝对路径 / 反斜杠冒号 / 控制字符
  const rel = sliceBetween(core, 'static func isSafeRelativePath(', 'static func isInside(')
  assert.match(rel, /path\.hasPrefix\("\/"\)/)
  assert.match(rel, /part == "\.\."/)
  assert.match(rel, /part\.contains\("\\\\"\) \|\| part\.contains\(":"\)/)
  // 落盘前再查一遍，并逐级确认父目录没有符号链接
  assert.match(core, /static func ensureParent\(of url: URL, inside root: URL\) throws/)
  assert.match(core, /guard LumoFolderGuard\.isInside\(url, root: root\) else \{ throw LumoFolderError\.unsafePath \}/)
  // 凭据 / 隐藏文件 / 不在白名单的扩展名：不参与同步
  assert.match(core, /static let sensitiveExtensions: Set<String>/)
  assert.match(core, /static let sensitiveWords: \[String\]/)
  const rejection = sliceBetween(core, 'static func cloudRejection(for name: String)', 'static func isSafeRelativePath(')
  assert.match(rejection, /if name\.hasPrefix\("\."\) \{ return "隐藏文件不参与同步" \}/)
  assert.match(rejection, /if isSensitive\(name\) \{ return "疑似凭据 \/ 密钥文件，不参与同步" \}/)
  assert.match(rejection, /allowedExtensions\.contains\(ext\)/)
  assert.ok(core.indexOf('"token"') > 0 && core.indexOf('"keychain"') > 0 && core.indexOf('"pem"') > 0)
  // 扫描两侧都用同一套准入规则
  assert.equal(count(core, 'nameCheck: { LumoFolderGuard.cloudRejection(for: $0) }'), 2)
})

test('冲突策略、预览与显式确认；执行前重新校验哈希', () => {
  const policies = sliceBetween(core, 'enum LumoConflictPolicy', '// MARK: - 预览计划')
  for (const c of ['keepBoth', 'newerWins', 'localWins', 'remoteWins', 'skip']) {
    assert.match(policies, new RegExp(`case ${c}\\b`))
  }
  for (const c of ['keepBoth', 'newerWins', 'localWins', 'remoteWins', 'skip']) {
    assert.equal(count(policies, `case ${c}\n`), 1, `${c} 只应声明一次`)
  }
  // 预览：只读比对（makePlan 没有任何写入）
  const makePlan = sliceBetween(core, 'static func makePlan(', '/// 执行计划里被选中的条目')
  assert.doesNotMatch(makePlan, /write\(|copyItem|createDirectory|removeItem|Writer/)
  assert.match(makePlan, /action = \.keepBoth/)
  assert.match(makePlan, /action = \.skipConflict/)
  assert.match(makePlan, /action = \.upload/)
  assert.match(makePlan, /action = \.download/)
  assert.match(makePlan, /local\.files\.keys\)\.union\(remote\.files\.keys\)/)
  // 执行前再校验哈希，预览后变了就跳过
  const applyFn = sliceBetween(core, 'static func apply(plan: LumoPlan,', '/// iCloud 一栏的实际执行入口')
  assert.ok(count(applyFn, 'guard digest == expected else {') >= 2)
  assert.ok(count(applyFn, '预览后本机文件已变化，已跳过，请重新预览') >= 2)
  assert.match(applyFn, /预览后云端文件已变化，已跳过，请重新预览/)
  assert.match(applyFn, /LumoFolderGuard\.isSafeRelativePath\(path\)/)
  assert.match(applyFn, /LumoFolderIO\.isSymlink\(localURL\) \|\| LumoFolderIO\.isSymlink\(remoteURL\)/)
  // 只有 runCloud 一个入口会真的写文件；且只接受被勾选的 pending 条目
  assert.equal(count(core, 'static func apply('), 1)
  assert.equal(count(core, 'static func runCloud('), 1)
  assert.equal(count(model, 'LumoFolderSyncEngine.runCloud('), 1)
  assert.equal(count(view, 'runCloud('), 0)
  const runCloud = sliceBetween(core, 'static func runCloud(', '// MARK: - 界面用的挂载状态')
  assert.match(runCloud, /plan\.items\.filter \{ selected\.contains\(\$0\.path\) && \$0\.action\.isPending \}/)
  // 视图层：预览 → 勾选 → 确认弹窗 → executeCloud
  assert.match(view, /model\.previewCloud\(\)/)
  assert.match(view, /model\.toggle\(item\.path\)/)
  assert.match(view, /\.alert\("确认同步到 iCloud 云盘？", isPresented: \$model\.confirming\)/)
  assert.match(view, /Button\("确认同步"\) \{ model\.executeCloud\(\) \}/)
  assert.match(view, /执行前会再校验一次每个文件的内容哈希/)
})

test('从不删除任何一侧的文件；删除不传播，缺失侧从另一侧补回', () => {
  const wipe = [...swift.matchAll(/removeItem\(/g)]
  assert.equal(wipe.length, 1, '只有清除本机同步基线会删文件')
  assert.equal(count(core, 'removeItem(at:'), 1)
  const clear = sliceBetween(core, 'static func clearState()', '// MARK: - 挂载 / 云端目录的探测结果')
  assert.match(clear, /removeItem\(at: url\)/)
  assert.doesNotMatch(model, /removeItem|FileManager\.default\.removeItem/)
  assert.doesNotMatch(view, /removeItem/)
  assert.doesNotMatch(picker, /removeItem/)
  // 计划里没有「删除」动作
  const actions = sliceBetween(core, 'enum LumoPlanAction', 'struct LumoPlanItem')
  assert.doesNotMatch(actions, /case (delete|remove|trash)/i)
  // 一侧缺失 → 上传 / 下载补回
  assert.match(core, /云端缺少这个文件：从本机补回（不传播删除）/)
  assert.match(core, /本机缺少这个文件：从云端补回（不传播删除）/)
  // 只有新增 / 覆盖，没有 trashItem / unlink
  assert.doesNotMatch(core, /trashItem|unlink\(|rmdir\(/)
})

test('不自动同步、不自动传数据：没有网络代码、没有后台触发', () => {
  for (const api of ['URLSession', 'URLRequest', 'NWConnection', 'CFStream', 'uploadTask', 'downloadTask', 'BGTaskScheduler', 'Timer.scheduledTimer', 'UIApplication.shared.openURL']) {
    assert.ok(!swift.includes(api), `新增代码里不应出现 ${api}`)
  }
  // 云端只有「预览」和「执行」两处真正跑同步，且都只能由按钮触发
  assert.equal(count(model, 'func previewCloud()'), 1)
  assert.equal(count(model, 'previewCloud()'), 2, '模型里只应有定义与 setPolicy 内的重算')
  assert.equal(count(model, 'func executeCloud()'), 1)
  assert.equal(count(model, 'executeCloud()'), 1, '模型里不应有自动调用 executeCloud')
  assert.equal(count(view, 'model.executeCloud()'), 1)
  assert.equal(count(view, 'model.previewCloud()'), 1)
  const lifecycle = sliceBetween(model, 'func onAppear()', '// MARK: 共享文件夹：work/Shared')
  assert.doesNotMatch(lifecycle, /previewCloud|executeCloud|runCloud|makePlan|scanCloud/)
  const initBody = sliceBetween(model, 'init(mode: LumoFolderMode) {', '// MARK: 生命周期')
  assert.doesNotMatch(initBody, /previewCloud|executeCloud|runCloud|makePlan|scanCloud/)
  // 每次同步都必须先有预览计划
  const exec = sliceBetween(model, 'func executeCloud()', '// MARK: 选择器结果')
  assert.match(exec, /guard let built = plan, let record = records\.cloud, !running else \{ return \}/)
  // 挂载/云端都只在用户点按钮后才弹系统选择器
  assert.match(model, /func beginImport\(\)[\s\S]{0,120}picker = \.importFiles/)
  assert.match(model, /func beginAddMount\(\)[\s\S]{0,120}picker = \.addMount/)
  assert.match(model, /func beginChooseCloud\(\)[\s\S]{0,120}picker = \.chooseCloud/)
  const viewButtons = [...view.matchAll(/model\.begin(Import|AddMount|ChooseCloud|Export)\(/g)].map(m => m[1])
  assert.ok(viewButtons.includes('Import') && viewButtons.includes('AddMount') && viewButtons.includes('ChooseCloud') && viewButtons.includes('Export'))
})

test('数据留在本机：书签与基线不进 iCloud 备份，AI 只能碰 work 下的副本', () => {
  assert.match(core, /appendingPathComponent\("cloud-state\.json"\)/)
  assert.match(core, /appendingPathComponent\("folders\.json"\)/)
  assert.match(core, /values\.isExcludedFromBackup = true/)
  // 同步的「本机」一侧永远来自 work/Shared
  assert.match(core, /static var workRoot: URL \{ documents\.appendingPathComponent\("work", isDirectory: true\) \}/)
  assert.match(model, /guard let localDir = try\? LumoSharedFolder\.ensure\(\) else \{/)
  assert.equal(count(model, 'LumoSharedFolder.ensure()'), 5)
  // 界面明确说明 fs_* 只能管理 work 下的副本
  assert.match(view, /AI 的 fs_\* 工具只能管理 work 下的副本/)
  assert.match(view, /碰不到 iCloud 云盘上的专用文件夹|AI 的 fs_\* 工具碰不到挂载目录/)
})

test('限制与体积上限写死在 Core 里，界面文案与之一致', () => {
  const limits = sliceBetween(core, 'enum LumoFolderLimits', '// MARK: - 守卫')
  assert.match(limits, /static let maxFiles = 200/)
  assert.match(limits, /static let maxFileSize = 16 \* 1024 \* 1024/)
  assert.match(limits, /static let maxTotalSize = 128 \* 1024 \* 1024/)
  assert.match(limits, /static let maxDepth = 4/)
  assert.match(limits, /static let maxImportFiles = 32/)
  assert.match(limits, /static let maxImportFileSize = 64 \* 1024 \* 1024/)
  assert.match(limits, /static let maxImportTotal = 256 \* 1024 \* 1024/)
  assert.match(view, /LumoFolderLimits\.maxFiles/)
  assert.match(view, /LumoFolderLimits\.maxImportFiles/)
  // 扫描按上限截断而不是无限跑
  assert.match(core, /if checked > 4000 \{/)
  assert.match(core, /if result\.files\.count >= maxFiles \{/)
  assert.match(core, /result\.truncated = true/)
})

test('简中界面：SVG 图标 + 真实状态反馈，不给 AI 留越权入口', () => {
  assert.match(view, /navigationTitle\(model\.mode\.title\)/)
  assert.match(view, /LumoAuraBackground/)
  assert.match(model, /@Published var banner/)
  assert.match(model, /cloudMessage = outcome\.summary|cloudMessage = blocked/)
  assert.match(view, /上次执行结果/)
  assert.match(view, /outcome\.summary/)
  // 不新增任何给 AI 调用的工具；新增文件里没有 tool 注册
  assert.doesNotMatch(swift, /ToolSpec\(|registerTool|"fs_sync"|"fs_mount"/)
  // 3 个新增 Swift 文件都可被 tree-sitter 解析（在 parse.mjs 里另外验证）
  assert.ok(view.includes('struct LumoFoldersView: View'))
})
