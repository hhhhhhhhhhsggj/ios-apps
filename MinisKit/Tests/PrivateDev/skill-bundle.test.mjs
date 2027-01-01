import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'

// 说明：本机没有 Swift 编译器，沿用 Tests/PrivateDev 既有做法——直接读新增 / 改动的 Swift 源码做契约断言；
// 另外把三个纯函数（front matter 解析、目录名清洗、相对路径校验）用 JS 镜像了一遍，
// 拿应用内置的 EmilSkills.zip（17 个技能）与构造样例验证「行为」。
const read = (file) => readFileSync(new URL('../../MinisKit/' + file, import.meta.url), 'utf8')

const core = {
  skills: read('Core/Skills.swift'),
  bundle: read('Core/LumoSkillBundle.swift'),
  installer: read('Core/LumoSkillInstaller.swift'),
  source: read('Core/LumoSkillSource.swift'),
  activation: read('Core/LumoSkillActivation.swift')
}
const views = {
  skills: read('Views/SkillsView.swift'),
  installModel: read('Views/LumoSkillInstallModel.swift'),
  installView: read('Views/LumoSkillInstallView.swift'),
  session: read('Views/LumoSkillSessionSection.swift'),
  asset: read('Views/LumoSkillAssetView.swift')
}
const all = { ...core, ...views }
const joined = Object.values(all).join('\n')
const newCore = [core.bundle, core.installer, core.source, core.activation].join('\n')

const count = (text, needle) => text.split(needle).length - 1
// 去掉整行注释（只删「整行都是注释」的行，避免把字符串里的 // 当注释切掉）；查「代码里有没有某写法」时用它
const code = (text) => text.split('\n').filter(line => !/^\s*\/\//.test(line)).join('\n')
const sliceBetween = (text, start, end) => {
  const a = text.indexOf(start)
  assert.ok(a >= 0, `找不到片段起点：${start}`)
  const b = text.indexOf(end, a + start.length)
  assert.ok(b > a, `找不到片段终点：${end}`)
  return text.slice(a, b)
}

// ---------------------------------------------------------------------------
// 行为镜像（与 Swift 实现的算法一一对应，函数名里的注释指向 Swift 里的同名实现）
// ---------------------------------------------------------------------------

// LumoSkillFrontMatterParser.parse：只认「第二个 ---」之前是 front matter，正文原样保留
function parseFrontMatter(raw) {
  let text = raw
  if (text.startsWith('\uFEFF')) text = text.slice(1)
  text = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n')
  const lines = text.split('\n')
  const empty = { fields: {}, body: text.trim(), hasFrontMatter: false }
  if (lines.length === 0 || lines[0].trim() !== '---') return empty
  let close = -1
  for (let i = 1; i < lines.length; i++) {
    const t = lines[i].trim()
    if (t === '---' || t === '...') { close = i; break }
  }
  if (close <= 0) return empty
  const fields = {}
  for (const line of lines.slice(1, close)) {
    const t = line.trim()
    if (!t || t.startsWith('#')) continue
    const idx = line.indexOf(':')
    if (idx < 0) continue
    const key = line.slice(0, idx).trim().toLowerCase()
    if (!key || key.includes(' ')) continue
    let value = line.slice(idx + 1).trim()
    if ((value.startsWith('"') && value.endsWith('"')) || (value.startsWith("'") && value.endsWith("'"))) {
      value = value.slice(1, -1)
    }
    fields[key] = value
  }
  const body = lines.slice(close + 1).join('\n').trim()
  return { fields, body, hasFrontMatter: true }
}

// LumoSkillName.safeDir：洗成安全的单段目录名，洗不出来返回 null
function safeDir(raw) {
  const pre = raw.normalize('NFC').trim()
  if (!pre) return null
  const forbidden = new Set(['/', '\\', ':', '*', '?', '"', '<', '>', '|', '\0'])
  let out = ''
  let lastDash = false
  for (const ch of pre) {
    const code = ch.codePointAt(0)
    if (forbidden.has(ch) || ch === '\n' || ch === '\r' || code < 0x20 || code === 0x7f) {
      if (!lastDash && out.length > 0) { out += '-'; lastDash = true }
      continue
    }
    out += ch
    lastDash = false
  }
  while (out.startsWith('.') || out.startsWith('-')) out = out.slice(1)
  while (out.includes('..')) out = out.replace(/\.\./g, '-')
  while (out.endsWith('.') || out.endsWith('-')) out = out.slice(0, -1)
  out = out.trim()
  if ([...out].length > 48) out = [...out].slice(0, 48).join('')
  while (out.endsWith('.') || out.endsWith('-')) out = out.slice(0, -1)
  if (!out) return null
  return isSafeDirName(out) ? out : null
}

// LumoSkillName.isSafeDirName
function isSafeDirName(raw) {
  if (!raw || [...raw].length > 48) return false
  if (raw.startsWith('.') || raw.startsWith('-')) return false
  if (raw.includes('..')) return false
  if (raw.trim() !== raw) return false
  for (const ch of raw) {
    if ('/\\:*?"<>|\0'.includes(ch)) return false
    const code = ch.codePointAt(0)
    if (code < 0x20 || code === 0x7f) return false
  }
  return true
}

// LumoSkillPath.isSafeRelative
function isSafeRelative(rel) {
  if (!rel || rel.length > 200) return false
  if (rel.startsWith('/') || rel.includes('\\') || rel.includes('\0')) return false
  const parts = rel.split('/')
  if (parts.length === 0) return false
  for (const p of parts) {
    if (!p || p === '.' || p === '..') return false
    if (p.startsWith('.')) return false
    if (p.length > 128) return false
    for (const ch of p) {
      const code = ch.codePointAt(0)
      if (code < 0x20 || code === 0x7f) return false
    }
  }
  return true
}

// LumoSkillText.normalizeRequestedFile
function normalizeRequestedFile(raw) {
  if (raw === null || raw === undefined) return 'SKILL.md'
  let rel = String(raw).trim()
  if (!rel) return 'SKILL.md'
  if (rel.includes('\\') || rel.includes('\0') || rel.startsWith('/')) return null
  while (rel.startsWith('./')) rel = rel.slice(2)
  if (!isSafeRelative(rel)) return null
  if (rel.toLowerCase() === 'skill.md' && !rel.includes('/')) return 'SKILL.md'
  return rel
}

const FIXTURE = fileURLToPath(new URL('../../MinisKit/Resources/EmilSkills.zip',import.meta.url))

// ---------------------------------------------------------------------------
// 1. 对接接口
// ---------------------------------------------------------------------------

test('对接接口：SkillStore.available / readBundle / routingHint 与两种 SkillsView 调用', () => {
  const s = core.skills
  assert.match(s, /@MainActor\s+final class SkillStore: ObservableObject/)
  assert.match(s, /static let shared = SkillStore\(\)/)
  assert.match(s, /func available\(in id: UUID\) -> \[Skill\]/)
  assert.match(s, /func readBundle\(name: String, file: String\?, in id: UUID\) -> String/)
  assert.match(s, /func routingHint\(in id: UUID\) -> String/)
  // 不按会话过滤的读法（详情页用）也留着
  assert.match(s, /func readBundle\(name: String, file: String\?\) -> String/)

  const v = views.skills
  assert.match(v, /@MainActor\s+struct SkillsView: View/)
  assert.match(v, /init\(\)\s*\{\s*\n\s*conversation = nil/)
  assert.match(v, /init\(conversation: UUID\)/)
  assert.match(v, /let conversation: UUID\?/)
  assert.match(v, /if let c = conversation \{\s*\n\s*LumoSkillSessionSection\(conversation: c\)/)
  // 设置页里的调用方式 SkillsView() 仍然成立
  assert.match(read('Views/SettingsHubView.swift'), /SkillsView\(\)/)
})

test('工具参数：skill_read 多了可选的 file（只改 skillSpecs，不动别的工具）', () => {
  const s = core.skills
  const spec = sliceBetween(s, 'ToolSpec(name: "skill_read"', 'ToolSpec(name: "skill_write"')
  assert.match(spec, /"name": \["type": "string"/)
  assert.match(spec, /"file": \["type": "string", "description": "[^"]*参考文档/)
  assert.match(spec, /required: \["name"\]/)
  // skill_list / skill_write 的参数没被改坏
  assert.match(s, /ToolSpec\(name: "skill_list"[\s\S]*?parameters: \[:\], required: \[\]\)/)
  assert.match(s, /ToolSpec\(name: "skill_write"[\s\S]*?required: \["name", "body"\]\)/)
})

// ---------------------------------------------------------------------------
// 2. front matter：旧的「只截到第二个 ---」必须被修掉
// ---------------------------------------------------------------------------

test('front matter：旧写法删掉，改成按行找第二个 ---，正文一个 --- 都不丢', () => {
  const b = core.bundle
  // 旧代码的病灶：components(separatedBy: "\\n---") 然后取 parts[1]
  assert.doesNotMatch(code(b), /components\(separatedBy: "\\n---"\)/)
  assert.doesNotMatch(code(core.skills), /components\(separatedBy: "\\n---"\)/)
  assert.match(b, /while i < lines\.count \{\s*\n\s*let t = lines\[i\]\.trimmingCharacters/)
  assert.match(b, /if t == "---" \|\| t == "\.\.\." \{ close = i; break \}/)
  // 找不到结束行就整篇当正文，不吞内容
  assert.match(b, /guard close > 0 else \{\s*\n\s*return LumoSkillFrontMatter\(fields: \[:\], body: text\.trimmingCharacters/)
  // 正文取的是 close 之后的全部行
  assert.match(b, /let bodyLines = close \+ 1 < lines\.count \? Array\(lines\[\(close \+ 1\)\.\.\.\]\) : \[\]/)
  // SkillStore 走的是修好的解析器
  assert.match(core.skills, /LumoSkillFrontMatterParser\.parse\(raw\)/)
  assert.match(core.skills, /static func splitFrontMatter\(_ raw: String\)[\s\S]*?LumoSkillFrontMatterParser\.parse\(raw\)/)
  // 折叠块 / 引号 / disable-model-invocation
  assert.match(b, /if value == ">" \|\| value == ">-" \|\| value == ">\+" \|\| value == "\|"/)
  assert.match(b, /fields\["disable-model-invocation"\] \?\? fields\["disable_model_invocation"\]/)
})

test('front matter 行为（JS 镜像）：正文里再有 --- 也完整保留', () => {
  const raw = ['---', 'name: demo', 'description: 一句话', 'disable-model-invocation: true', '---', '', '# 标题', '', '第一段', '', '---', '', '第二段（旧实现会把它整段丢掉）', '', '---', '尾巴'].join('\n')
  const p = parseFrontMatter(raw)
  assert.equal(p.fields.name, 'demo')
  assert.equal(p.fields['disable-model-invocation'], 'true')
  assert.ok(p.body.startsWith('# 标题'))
  assert.ok(p.body.includes('第二段（旧实现会把它整段丢掉）'))
  assert.ok(p.body.includes('尾巴'))
  assert.equal(count(p.body, '---'), 2)
  // 没有结束行：整篇当正文
  const open = parseFrontMatter(['---', 'name: x', '', '# 正文'].join('\n'))
  assert.equal(open.hasFrontMatter, false)
  assert.ok(open.body.includes('# 正文'))
  // CRLF + BOM 也认
  const crlf = parseFrontMatter('\uFEFF---\r\nname: demo\r\n---\r\n\r\n正文')
  assert.equal(crlf.fields.name, 'demo')
  assert.equal(crlf.body, '正文')
})

test('真实仓库（固定 fixture）：17 个技能都解析出名字、说明和完整正文', () => {
  const docs = JSON.parse(execFileSync('python3',['-c', `import sys,json,zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
 assert z.testzip() is None and 'LICENSE' in z.namelist()
 print(json.dumps({n.split('/')[1]:z.read(n).decode('utf8') for n in z.namelist() if n.endswith('/SKILL.md')}))`,FIXTURE],{encoding:'utf8',maxBuffer:4000000}))
  const dirs=Object.keys(docs)
  assert.equal(dirs.length, 17)
  const manual = []
  for (const d of dirs) {
    const raw = docs[d]
    const p = parseFrontMatter(raw)
    assert.equal(p.fields.name, d, `${d} 的 name 应该等于目录名`)
    assert.ok(p.fields.description && p.fields.description.length > 20, `${d} 缺少 description`)
    assert.ok(p.body.length > 200, `${d} 的正文被截短了`)
    // 正文必须等于「第二个 --- 之后的全部内容」：一个字都不许丢，也不许把 front matter 混进来
    const lines = raw.replace(/\r\n/g, '\n').split('\n')
    const close = lines.findIndex((l, i) => i > 0 && l.trim() === '---')
    assert.ok(close > 1, `${d} 没有 front matter`)
    assert.equal(p.body, lines.slice(close + 1).join('\n').trim(), `${d} 的正文和文件里第二个 --- 之后的内容不一致`)
    if (p.fields['disable-model-invocation'] === 'true') manual.push(d)
  }
  assert.deepEqual(manual.sort(), ['ask-emil', 'learn-taste', 'pick-ui-library', 'prototype'])
})

// ---------------------------------------------------------------------------
// 3. 名字安全 / 目录与显示名分开 / 不覆盖同名
// ---------------------------------------------------------------------------

test('名字安全（JS 镜像）：跳目录跳不出去，洗不出来就不收', () => {
  assert.equal(safeDir('../evil'), 'evil')
  assert.equal(safeDir('..'), null)
  assert.equal(safeDir('a/b:c'), 'a-b-c')
  assert.equal(safeDir('.hidden'), 'hidden')
  assert.equal(safeDir('   '), null)
  assert.equal(safeDir('emil-design-eng'), 'emil-design-eng')
  assert.equal(safeDir('改界面'), '改界面')
  assert.equal(safeDir('x'.repeat(80)).length, 48)
  assert.equal(isSafeDirName('../evil'), false)
  assert.equal(isSafeDirName('a/b'), false)
  assert.equal(isSafeDirName('.staging'), false)
  assert.equal(isSafeDirName('emil-design-eng'), true)
  // 相对路径
  assert.equal(isSafeRelative('../a.md'), false)
  assert.equal(isSafeRelative('a/../b.md'), false)
  assert.equal(isSafeRelative('/etc/passwd'), false)
  assert.equal(isSafeRelative('a\\b.md'), false)
  assert.equal(isSafeRelative('a//b.md'), false)
  assert.equal(isSafeRelative('.git/config'), false)
  assert.equal(isSafeRelative('references/RECIPES.md'), true)
  assert.equal(isSafeRelative('RECIPES.md'), true)
})

test('名字安全（Swift）：洗名、包内去重、同名已存在不覆盖、旧技能名字不改', () => {
  const b = core.bundle
  assert.match(b, /static func safeDir\(_ raw: String\) -> String\?/)
  assert.match(b, /while out\.hasPrefix\("\."\) \|\| out\.hasPrefix\("-"\) \{ out\.removeFirst\(\) \}/)
  assert.match(b, /while out\.contains\("\.\."\) \{ out = out\.replacingOccurrences\(of: "\.\.", with: "-"\) \}/)
  assert.match(b, /static func unique\(_ base: String, taken: Set<String>\) -> String/)
  assert.match(b, /static func isUsableDirName\(_ raw: String\) -> Bool/)

  const inst = core.installer
  // 暂存阶段就跳过同名；提交前再查一次磁盘
  assert.ok(count(inst, 'isTaken(dir)') >= 2)
  assert.match(inst, /if taken\.contains\(dir\.lowercased\(\)\) \|\| isTaken\(dir\) \{\s*\n\s*report\.skippedExisting\.append\(dir\)/)
  assert.match(inst, /if fm\.fileExists\(atPath: final\.path\) \|\| isTaken\(dir\) \{\s*\n\s*report\.skippedExisting\.append\(dir\)/)
  assert.match(inst, /"跳过 \\\(skippedExisting\.count\) 个同名已存在的技能（保留原有内容，没有覆盖）/)
  // 大小写不敏感比较（APFS 默认不区分大小写）
  assert.match(inst, /existingDirs\(\)\.contains\(where: \{ \$0\.lowercased\(\) == lower \}\)/)
})

test('目录名与显示名分开：Skill.name 是目录（唯一、路径用），displayName 才是 front matter 的 name', () => {
  const s = core.skills
  const decl = sliceBetween(s, 'struct Skill: Identifiable {', '@MainActor\nfinal class SkillStore')
  assert.match(decl, /var id: String \{ name \}/)
  assert.match(decl, /let name: String/)
  assert.match(decl, /let displayName: String/)
  assert.match(decl, /var dir: String \{ name \}/)
  assert.match(decl, /var title: String \{ displayName\.isEmpty \? name : displayName \}/)
  // 列表里的 id / 目录都来自磁盘目录名，不是 front matter
  assert.match(s, /out\.append\(Skill\(name: folder,\s*\n\s*displayName: declared\.isEmpty \? folder : declared,/)
  // 删 / 回滚 / 版本记录一律用目录名
  assert.match(s, /func delete\(_ name: String\) \{\s*\n\s*let folder = resolveDir\(name\) \?\? name/)
  assert.match(s, /revisions\.history\(kind: \.skill, target: resolveDir\(name\) \?\? name\)/)
  assert.match(s, /func bundleText\(skill: Skill, file: String\?\) -> String \{\s*\n[\s\S]{0,200}let isMain = rel == LumoSkillLimits\.mainFileName\s*\n\s*guard let url = textURL\(skillDir: skill\.name, rel: rel\)/)
  // 按名字查：目录名优先，再显示名
  assert.match(s, /if let exact = skills\.first\(where: \{ \$0\.name == key \}\) \{ return exact \}/)
  assert.match(s, /if let byTitle = skills\.first\(where: \{ \$0\.displayName\.caseInsensitiveCompare\(key\) == \.orderedSame \}\) \{ return byTitle \}/)
  // 版本记录那一栏（别人写的视图）不能再被同名撞坏：ids 与 target 都是目录名
  assert.match(read('Views/PluginCapabilityView.swift'), /Set\(store\.skills\.map \{ \$0\.name \}\)/)
})

// ---------------------------------------------------------------------------
// 4. 只读文本、不执行第三方脚本
// ---------------------------------------------------------------------------

test('只读文本：扩展名白名单 + UTF-8 + 无 NUL + 尺寸上限', () => {
  const b = core.bundle
  assert.match(b, /static let allowedExtensions: Set<String> = \[\s*\n\s*"md", "markdown", "mdx", "txt", "json", "yml", "yaml", "csv", "tsv"\s*\n\s*\]/)
  for (const ext of ['"sh"', '"py"', '"js"', '"swift"', '"exe"']) {
    assert.ok(sliceBetween(b, 'static let blockedExtensions', 'static func fileExtension').includes(ext), `blocked 扩展名缺 ${ext}`)
  }
  assert.match(b, /if data\.contains\(0\) \{ return false \}/)
  assert.match(b, /guard String\(data: data, encoding: \.utf8\) != nil else \{ return false \}/)
  assert.match(b, /static func rejectionReason\(path: String, data: Data, allowMain: Bool\) -> String\?/)
  assert.match(b, /if blockedExtensions\.contains\(ext\) \{ return "脚本\/可执行类型（不读取）" \}/)
  assert.match(b, /if !allowedExtensions\.contains\(ext\) \{ return ext\.isEmpty \? "没有文本扩展名（不读取）" : "\.\\\(ext\) 不是允许的文本类型" \}/)
  assert.match(b, /static let maxFileBytes = 512 \* 1024/)
  assert.match(b, /static let maxSkillBytes = 4 \* 1024 \* 1024/)
  assert.match(b, /static let maxFilesPerSkill = 60/)
  assert.match(b, /static let maxSkillsPerBundle = 80/)
  assert.match(b, /static let maxBundleBytes = 24 \* 1024 \* 1024/)
  // 组织器只用整理过的字节，不做别的
  assert.match(b, /if let why = LumoSkillText\.rejectionReason\(path: key, data: data, allowMain: false\)/)
})

test('不执行第三方内容：新代码里没有任何起进程 / 跑脚本 / 打开 URL 的路径', () => {
  for (const bad of ['Process(', 'posix_spawn', 'NSTask', 'popen(', 'execv', 'execl', 'fork(', 'dlopen(', 'NSClassFromString', 'JavaScriptCore', 'WKWebView', 'evaluateJavaScript', 'UIApplication.shared.open', 'openURL(', 'terminal', 'alpine', 'eval(']) {
    assert.ok(!code(newCore).includes(bad), `核心代码里不应出现 ${bad}`)
    assert.ok(!code(views.installView).includes(bad), `安装页里不应出现 ${bad}`)
    assert.ok(!code(views.installModel).includes(bad), `安装模型里不应出现 ${bad}`)
  }
  assert.ok(!code(newCore).includes('npx'), '不能调 npx')
  assert.ok(!code(newCore).includes('git clone'), '不能 clone 仓库')
  assert.match(core.bundle, /静态|不执行|不会|不运行/)
  // 安装页把边界写清楚了
  assert.match(views.installView, /绝不执行里面的任何内容，也不会自动发命令/)
  assert.match(core.installer, /只写文本文件；不执行、不解释、不 shell 任何内容/)
  // 写入的内容只能来自候选技能的文本字段
  const inst = core.installer
  assert.match(inst, /private func writeText\(_ text: String, to url: URL\) throws/)
  assert.match(inst, /try data\.write\(to: url, options: \.atomic\)/)
  assert.equal(count(inst, 'try writeText('), 2)
})

// ---------------------------------------------------------------------------
// 5. ZIP：复用 ZipReader，防 zip bomb，不跟符号链接
// ---------------------------------------------------------------------------

test('ZIP：复用 Sideload/ZipReader.swift（不用仅 Studio 的 AW 库），先看元数据再解压', () => {
  const s = core.source
  assert.match(s, /reader = try ZipReader\(data: data\)/)
  assert.match(s, /let all = reader\.entries/)
  assert.doesNotMatch(joined, /ZIPFoundation|ZipArchive|import SWCompression|Archive\(/)
  assert.match(s, /guard all\.count <= LumoSkillLimits\.maxZipEntries else \{\s*\n\s*throw LumoSkillSourceError\.zip\("条目太多/)
  // 解压前先看大小 / 压缩方式 / 压缩比
  assert.match(s, /if e\.method != 0 && e\.method != 8 \{ skipped \+= 1; continue \}/)
  assert.match(s, /if e\.uncompressedSize > LumoSkillLimits\.maxFileBytes \{ tooBig \+= 1; continue \}/)
  assert.match(s, /if e\.uncompressedSize > 64 \* 1024 \{\s*\n\s*let ratio = e\.uncompressedSize \/ max\(e\.compressedSize, 1\)\s*\n\s*if ratio > LumoSkillLimits\.maxZipRatio \{ suspect \+= 1; continue \}/)
  assert.match(core.bundle, /static let maxZipRatio = 200/)
  assert.match(core.bundle, /static let maxZipInflatedBytes = 24 \* 1024 \* 1024/)
  assert.match(core.bundle, /static let maxZipFileBytes = 48 \* 1024 \* 1024/)
  // 只解压技能目录里的文本文件；解压总量受控
  assert.match(s, /guard LumoSkillAssembler\.ownerDir\(of: key, dirs: Array\(dirs\.keys\)\) == dir else \{ continue \}/)
  assert.match(s, /guard inflated \+ e\.uncompressedSize <= LumoSkillLimits\.maxZipInflatedBytes else \{/)
  assert.match(s, /guard d\.count <= LumoSkillLimits\.maxFileBytes else \{ tooBig \+= 1; continue \}/)
  assert.match(s, /if p\.hasPrefix\("__MACOSX\/"\) \{ skipped \+= 1; continue \}/)
})

test('符号链接 / 子模块 / 路径跳转都不跟', () => {
  const s = core.source
  assert.match(s, /if b\.mode == "120000" \|\| b\.mode == "160000" \{\s*\n\s*skippedCount \+= 1/)
  assert.match(s, /if v\?\.isSymbolicLink == true \{ symlinks \+= 1; en\.skipDescendants\(\); continue \}/)
  assert.match(s, /if values\?\.isSymbolicLink == true \{ throw LumoSkillSourceError\.badURL\("这是符号链接，不读取"\) \}/)
  const sk = core.skills
  assert.match(sk, /if values\?\.isSymbolicLink == true \{ continue \}/)
  assert.match(sk, /if v\?\.isSymbolicLink == true \{ return nil \}/)
  assert.match(sk, /guard LumoSkillPath\.isInside\(url, root: base\) else \{ return nil \}/)
  assert.match(core.bundle, /while rel\.hasPrefix\("\.\/"\) \{ rel\.removeFirst\(2\) \}/)
  assert.match(core.bundle, /let target = url\.standardizedFileURL\.resolvingSymlinksInPath\(\)\.path/)
  // 回滚写文件时也再查一次
  assert.match(sk, /guard LumoSkillPath\.isInside\(url, root: d\) else \{ continue \}/)
})

// ---------------------------------------------------------------------------
// 6. 崩溃安全
// ---------------------------------------------------------------------------

test('崩溃安全：暂存区 → 日志 → 原子改名提交，启动时恢复', () => {
  const inst = core.installer
  assert.match(inst, /var stagingRoot: URL \{ root\.appendingPathComponent\("\.staging", isDirectory: true\) \}/)
  assert.match(inst, /var journalURL: URL \{ root\.appendingPathComponent\("\.lumo-install-journal\.json"\) \}/)
  assert.match(inst, /enum Phase: String, Codable \{ case staged, committing, committed \}/)
  assert.match(inst, /journal\.phase = \.committing/)
  assert.match(inst, /try fm\.moveItem\(at: staged, to: final\)\s*\/\/ 同卷 rename，原子/)
  assert.match(inst, /journal\.done\.append\(dir\)/)
  assert.match(inst, /journal\.phase = \.committed/)
  // 恢复逻辑：三种状态分别处理
  assert.match(inst, /switch j\.phase \{\s*\n\s*case \.staged:/)
  assert.match(inst, /case \.committing:[\s\S]*?\/\/ 目标已经有了：保留原技能，丢掉暂存副本/)
  assert.match(inst, /case \.committed:\s*\n\s*try\? fm\.removeItem\(at: stageRoot\)/)
  assert.match(inst, /func purgeStaging\(\)/)
  assert.match(inst, /func purgeTrash\(\)/)
  // 启动时先恢复再读列表，然后加载启用状态
  assert.match(core.skills, /if let recovered = installer\.recoverIfNeeded\(\) \{\s*\n\s*lastNote = recovered\s*\n\s*\}\s*\n\s*activation = activationFile\.load\(\)\s*\n\s*reload\(\)/)
  // 隐藏目录不当作技能；写入完成前不会出现在列表里
  assert.match(core.skills, /guard !folder\.hasPrefix\("\."\) else \{ continue \}/)
  // 删除：先快照，再移到 .trash 后删
  assert.match(inst, /func remove\(dir: String\) -> Bool \{[\s\S]*?try fm\.moveItem\(at: target, to: parked\)/)
  assert.match(core.skills, /let kept = snapshot\(folder, label: "删除前的版本", reason: "删除前（可从版本记录回滚）"\)\s*\n\s*let existed = FileManager\.default\.fileExists\(atPath: d\.path\)\s*\n\s*let removed = installer\.remove\(dir: folder\)/)
})

// ---------------------------------------------------------------------------
// 7. 可禁用 + 按会话控制 + 路由提示
// ---------------------------------------------------------------------------

test('启用状态：全局停用 + 按会话覆盖，落盘在 Documents/skill-activation.json', () => {
  const a = core.activation
  assert.match(a, /struct LumoSkillActivation: Codable, Equatable, Sendable/)
  assert.match(a, /var globalDisabled: \[String\] = \[\]/)
  assert.match(a, /var sessionOverrides: \[String: \[String: Bool\]\] = \[:\]/)
  assert.match(a, /func isEnabled\(_ dir: String, in session: UUID\?\) -> Bool \{\s*\n\s*guard let session = session else \{ return isGloballyEnabled\(dir\) \}\s*\n\s*if let v = override\(dir, in: session\) \{ return v \}/)
  assert.match(a, /func settingSession\(_ dir: String, enabled: Bool\?, in session: UUID\) -> LumoSkillActivation/)
  assert.match(a, /func pruning\(known: Set<String>\) -> LumoSkillActivation/)
  assert.match(a, /final class LumoSkillActivationFile/)
  assert.match(a, /try data\.write\(to: url, options: \.atomic\)/)
  // 读不到 / 解析失败 → 全启用，不崩
  assert.match(a, /guard let data = try\? Data\(contentsOf: url\), data\.count <= 2_000_000 else \{ return LumoSkillActivation\(\) \}/)
  assert.match(a, /guard let decoded = try\? JSONDecoder\(\)\.decode\(LumoSkillActivation\.self, from: data\) else \{ return LumoSkillActivation\(\) \}/)

  const s = core.skills
  assert.match(s, /activationFile = LumoSkillActivationFile\(url: docs\.appendingPathComponent\("skill-activation\.json"\)\)/)
  assert.match(s, /func setEnabled\(_ skillName: String, _ enabled: Bool\)/)
  assert.match(s, /func setEnabled\(_ skillName: String, in session: UUID, _ enabled: Bool\)/)
  assert.match(s, /func followGlobal\(_ skillName: String, in session: UUID\)/)
  assert.match(s, /func resetSession\(_ session: UUID\)/)
  // available 用会话状态过滤
  assert.match(s, /func available\(in id: UUID\) -> \[Skill\] \{\s*\n\s*skills\.filter \{ activation\.isEnabled\(\$0\.name, in: id\) \}/)
  // 停用的技能读不到：按会话控制才真的生效
  assert.match(s, /guard activation\.isEnabled\(s\.name, in: id\) else \{\s*\n\s*return "error: 技能「\\\(s\.name\)」在本会话已停用；用户在技能页启用后才能读"/)
  // 删技能时清掉它的启用记录
  assert.match(s, /activation = activation\.pruning\(known: installedDirs\)/)
})

test('routingHint：短、只给名字 + 短说明、不发正文、遵守 disable-model-invocation', () => {
  const a = core.activation
  const hint = a.slice(a.indexOf('static func hint(skills: [Skill]) -> String {'))
  assert.ok(hint.length > 100, '找不到 hint 实现')
  assert.match(a, /let invocable = skills\.filter \{ !\$0\.disableModelInvocation \}/)
  assert.ok(!hint.includes('body'), 'routingHint 里不能出现正文')
  assert.ok(!hint.includes('.mainText'), 'routingHint 里不能出现 mainText')
  assert.match(a, /guard oneLine\.count > LumoSkillLimits\.maxRoutingDescChars else \{ return oneLine \}/)
  assert.match(hint, /guard listed < LumoSkillLimits\.maxRoutingSkills else \{ break \}/)
  assert.match(hint, /if listed > 0 && used \+ line\.count \+ 1 > LumoSkillLimits\.maxRoutingChars \{ break \}/)
  assert.match(hint, /let line = d\.isEmpty \? "- \\\(s\.name\)" : "- \\\(s\.name\)：\\\(d\)"/)
  assert.match(core.bundle, /static let maxRoutingChars = 640/)
  assert.match(core.bundle, /static let maxRoutingSkills = 12/)
  assert.match(core.bundle, /static let maxRoutingDescChars = 96/)
  // SkillStore.routingHint 走 modelInvocable（先排停用，再排 disable-model-invocation）
  assert.match(core.skills, /func modelInvocable\(in id: UUID\) -> \[Skill\] \{\s*\n\s*available\(in: id\)\.filter \{ !\$0\.disableModelInvocation \}/)
  assert.match(core.skills, /func routingHint\(in id: UUID\) -> String \{\s*\n\s*LumoSkillRouting\.hint\(skills: modelInvocable\(in: id\)\)/)
  // 详情页也标出「仅手动」
  assert.match(views.skills, /disable-model-invocation: 模型不会自己挑它/)
})

// ---------------------------------------------------------------------------
// 8. readBundle：SKILL.md 与参考文档、失败给 error、有截断上限
// ---------------------------------------------------------------------------

test('readBundle：支持 SKILL.md 与参考文档，失败一律 error: 开头，有字数上限', () => {
  const s = core.skills
  assert.match(s, /guard let rel = LumoSkillText\.normalizeRequestedFile\(file\) else \{\s*\n\s*return "error: 文件名不安全/)
  assert.match(s, /let isMain = rel == LumoSkillLimits\.mainFileName/)
  assert.match(s, /if let why = LumoSkillText\.rejectionReason\(path: rel, data: data, allowMain: isMain\) \{/)
  assert.match(s, /if isMain \{\s*\n\s*\/\/ 正文用修好的解析器取（只认第二个 ---，后面的 --- 不再吞内容）\s*\n\s*let parsed = LumoSkillFrontMatterParser\.parse\(text\)\s*\n\s*return clampForModel\(parsed\.body, original: parsed\.body\.count\)/)
  assert.match(s, /return clampForModel\(text, original: text\.count\)/)
  assert.match(s, /private func clampForModel\(_ text: String, original: Int\) -> String \{\s*\n\s*guard text\.count > LumoSkillLimits\.maxReadChars else \{ return text \}/)
  assert.match(core.bundle, /static let maxReadChars = 200_000/)
  assert.match(s, /return "error: 没找到技能「\\\(name\)」"/)
  // 参考文档读不出来时把可读清单告诉调用方（不返回空字符串冒充正文）
  assert.match(s, /return "error: 技能「\\\(skill\.name\)」里没有可读的文本文件「\\\(rel\)」"/)
  // Swift 侧镜像校验：file 归一化
  assert.equal(normalizeRequestedFile(null), 'SKILL.md')
  assert.equal(normalizeRequestedFile(''), 'SKILL.md')
  assert.equal(normalizeRequestedFile('skill.md'), 'SKILL.md')
  assert.equal(normalizeRequestedFile('SKILL.md'), 'SKILL.md')
  assert.equal(normalizeRequestedFile('./RECIPES.md'), 'RECIPES.md')
  assert.equal(normalizeRequestedFile('references/a.md'), 'references/a.md')
  assert.equal(normalizeRequestedFile('../secret.md'), null)
  assert.equal(normalizeRequestedFile('/etc/passwd'), null)
  assert.equal(normalizeRequestedFile('a\\b.md'), null)
  assert.equal(normalizeRequestedFile('.env'), null)
})

// ---------------------------------------------------------------------------
// 9. 内置 Emil 设计技能包（离线）
// ---------------------------------------------------------------------------

test('内置 Emil 技能包：Bundle.main.url(forResource:"EmilSkills",withExtension:"zip")，完全离线', () => {
  const s = core.source
  assert.match(s, /static let builtinResource = "EmilSkills"/)
  assert.match(s, /guard let url = Bundle\.main\.url\(forResource: builtinResource, withExtension: "zip"\) else \{\s*\n\s*throw LumoSkillSourceError\.missingResource\(/)
  const fn = sliceBetween(s, 'static func builtinBundle() throws -> LumoSkillBundle {', 'static func pasteBundle')
  assert.ok(!fn.includes('URLSession'), '内置包读取不能联网')
  assert.ok(!fn.includes('LumoNetworkPolicy'), '内置包读取不能联网')
  assert.ok(!fn.includes('http'), '内置包读取不能联网')
  assert.match(fn, /return try zipBundle\(data: data, name: "\\\(builtinResource\)\.zip", origin: \.builtin\)/)
  // 包结构：skills/<name>/SKILL.md 及同级参考文档 → 技能目录 = SKILL.md 所在目录
  assert.match(core.bundle, /guard LumoSkillText\.isMainFile\(p\) else \{ continue \}\s*\n\s*let dir = \(p as NSString\)\.deletingLastPathComponent/)
  // 按钮就在安装页上
  assert.match(views.installView, /Label\("Emil 设计技能包（离线）", systemImage: "shippingbox"\)/)
  assert.match(views.installModel, /func preflightBuiltin\(\)[\s\S]*?let info = try LumoSkillFetcher\.builtinBundle\(\)/)
})

test('参考文件按「与 SKILL.md 同级（含子目录）」收集，只收白名单文本', () => {
  const b = core.bundle
  assert.match(b, /static func ownerDir\(of path: String, dirs: \[String\]\) -> String\? \{/)
  assert.match(b, /if path\.hasPrefix\(d \+ "\/"\) \{/)
  assert.match(core.source, /let dirs = LumoSkillAssembler\.skillDirs\(in: Array\(candidates\.keys\)\)/)
  assert.match(core.skills, /for rel in assetPaths\(inSkillDir: folder\)|let assets = assetPaths\(inSkillDir: folder\)/)
  assert.match(core.skills, /if !LumoSkillText\.isAllowedExtension\(rel\) \{ continue \}/)
  assert.match(core.skills, /if let size = v\?\.fileSize, size > LumoSkillLimits\.maxFileBytes \{ continue \}/)
  // 详情页能逐个打开参考文档
  assert.match(views.skills, /NavigationLink \{\s*\n\s*LumoSkillAssetView\(skillName: skill\.name, file: f\)/)
  assert.match(views.asset, /let out = SkillStore\.shared\.readBundle\(name: skillName, file: file\)/)
})

// ---------------------------------------------------------------------------
// 10. 网络：只走 LumoNetworkPolicy 的 web scope，只读公开 GitHub
// ---------------------------------------------------------------------------

test('联网只走 LumoNetworkPolicy.session(scope:"web")，只访问公开 GitHub 的 https 接口', () => {
  const s = core.source
  assert.match(s, /static func webSession\(\) -> URLSession \{\s*\n\s*LumoNetworkPolicy\.session\(scope: "web"\)\s*\n\s*\}/)
  assert.match(s, /\(data, response\) = try await webSession\(\)\.data\(for: req\)/)
  assert.doesNotMatch(s, /URLSession\.shared/)
  assert.doesNotMatch(s, /URLSession\(configuration/)
  assert.doesNotMatch(code(newCore), /http:\/\//)
  // 只有这两个域名（注释里的示例链接不算）
  const hosts = [...code(s).matchAll(/https:\/\/([a-z.]+)\//g)].map(m => m[1])
  for (const h of hosts) {
    assert.ok(['api.github.com', 'raw.githubusercontent.com'].includes(h), `不允许的域名：${h}`)
  }
  assert.match(s, /let host = comps\.host\?\.lowercased\(\), hosts\.contains\(host\) else \{ return nil \}/)
  assert.match(s, /guard url\.scheme\?\.lowercased\(\) == "https" else \{\s*\n\s*throw LumoSkillSourceError\.badURL\("只允许 https"\)/)
  // 请求只读、带 UA，先看清单大小再下文件
  assert.match(s, /req\.httpMethod = "GET"/)
  assert.match(s, /req\.setValue\(userAgent, forHTTPHeaderField: "User-Agent"\)/)
  assert.match(s, /if blob\.size > LumoSkillLimits\.maxFileBytes \{ tooBig \+= 1; continue \}/)
  // API 限流要如实说
  assert.match(s, /case 403, 429: return "GitHub 限流了/)
  assert.match(s, /guard !t\.truncated else \{/)
})

// ---------------------------------------------------------------------------
// 11. 旧能力不破：本地保存、版本记录、回滚、种子技能
// ---------------------------------------------------------------------------

test('旧能力保留：save / history / rollback / discardRevision / 种子技能都还在', () => {
  const s = core.skills
  for (const sig of [
    /func save\(name: String, desc: String, body: String\) -> String/,
    /func history\(for name: String\) -> \[RevisionEntry\]/,
    /func allRevisions\(\) -> \[RevisionEntry\]/,
    /func rollback\(to entry: RevisionEntry\) -> String/,
    /func discardRevision\(_ entry: RevisionEntry\) -> String/,
    /func importFile\(_ url: URL\) -> String/,
    /func delete\(_ name: String\)/,
    /static let stampFormatter: DateFormatter/,
    /static func splitFrontMatter\(_ raw: String\) -> \(\[String: String\], String\)/,
    /@Published var lastNote: String\?/
  ]) assert.match(s, sig)
  // 覆盖前留一版、回滚前留一版
  assert.match(s, /if let old = try\? String\(contentsOf: target, encoding: \.utf8\), old != md \{\s*\n\s*snapshot\(clean, label: "覆盖前的版本", reason: "覆盖保存前"\)/)
  assert.match(s, /snapshot\(entry\.target, label: "回滚前的版本", reason: "回滚前（方便再回滚回来）"\)/)
  assert.match(s, /guard payload\.files\.keys\.contains\(where: \{ !\$0\.contains\("\/"\) && LumoSkillText\.isMainFile\(\$0\) \}\) else \{\s*\n\s*return "回滚失败：快照里没有 SKILL\.md/)
  // 种子技能没被改名（旧用户的数据能对上）
  assert.match(s, /writeSkill\("改界面", desc: "修改 Lumo 的对话界面（创造模式 HTML\/CSS）"/)
  assert.match(s, /name: web-page\n\s*description: 生成一个完整的响应式网页并存到 work\//)
  // 视图侧仍然提供版本记录与能力审计（别人写的组件签名没变）
  assert.match(views.skills, /SkillCapabilitySection\(skill: skill\)/)
  assert.match(views.skills, /SkillRevisionSection\(skillName: skill\.name\)/)
  assert.match(views.skills, /SkillOrphanRevisionsSection\(\)/)
})

test('原生表单简约样式，不搞花哨背景；导入必须显式点按钮、默认只预检', () => {
  for (const v of [views.skills, views.installView, views.session, views.asset]) {
    assert.match(v, /\.foregroundStyle\(\.primary\)|\.foregroundStyle\(\.secondary\)/)
  }
  assert.match(views.skills, /\.formStyle\(\.grouped\)/)
  assert.match(views.installView, /\.formStyle\(\.grouped\)/)
  for (const v of [views.skills, views.installView, views.session]) {
    assert.doesNotMatch(v, /lumoCard|LumoAuraBackground|LinearGradient|\.background\(Material/)
  }
  const model = views.installModel
  // 预检阶段只读不写：只有 importSelected 会碰 store.install
  const preflight = sliceBetween(model, 'func preflightURL()', '// MARK: 勾选')
  assert.ok(!preflight.includes('store.install'), '预检不能写盘')
  assert.equal(count(model, 'store.install('), 1)
  const importFn = sliceBetween(model, 'func importSelected()', 'func clearReport()')
  assert.match(importFn, /let rep = store\.install\(picked, source: b\.source\)/)
  // 安装页必须有一个显式的「导入所选」按钮
  assert.match(views.installView, /Button \{\s*\n\s*model\.importSelected\(\)\s*\n\s*\} label: \{\s*\n\s*Label\(importTitle, systemImage: "square\.and\.arrow\.down\.on\.square"\)/)
  assert.match(views.installView, /return n == 0 \? "导入所选（没有勾选）" : "导入所选的 \\\(n\) 个技能"/)
  // 勾选：同名已存在不可勾选
  assert.match(model, /func isConflict\(_ dir: String\) -> Bool \{\s*\n\s*store\.installedDirs\.contains\(where: \{ \$0\.lowercased\(\) == dir\.lowercased\(\) \}\)/)
  assert.match(views.installView, /\.disabled\(conflict\)/)
  assert.match(views.installView, /skills\/ 里已有同名技能：保留原技能，不覆盖，已跳过/)
  assert.match(views.installView, /这里只是预检，还没有写任何文件/)
})

test('会话控制界面：按会话开关 + 「跟随全局」+ 路由提示预览', () => {
  const sec = views.session
  assert.match(sec, /@MainActor\s+struct LumoSkillSessionSection: View/)
  assert.match(sec, /let conversation: UUID/)
  assert.match(sec, /store\.isEnabled\(s\.name, in: conversation\)/)
  assert.match(sec, /store\.setEnabled\(s\.name, in: conversation, \$0\)/)
  assert.match(sec, /store\.followGlobal\(s\.name, in: conversation\)/)
  assert.match(sec, /本会话：跟随全局/)
  assert.match(sec, /只影响这个会话：关掉的技能在这个会话里读不到/)
  assert.match(views.skills, /Text\("路由提示（\\\(total\) 个可自动挑，最多 \\\(LumoSkillLimits\.maxRoutingChars\) 字）"\)/)
  assert.match(views.skills, /技能正文不会进提示，模型需要时得自己用 skill_read 读/)
  // 全局开关也在
  assert.match(views.skills, /store\.setEnabled\(s\.name, \$0\)/)
  assert.match(views.skills, /全局启用（/)
  // 选择器用法：ZIP 与文件夹都走系统文件选择器，且带权限说明
  assert.match(views.installView, /FilePick\.pick\(\[\.zip\]\)/)
  assert.match(views.installView, /FilePick\.pickFolder \{/)
})

test('不碰别的文件：只改了 Skills.swift / SkillsView.swift，其余都是新增 LumoSkill*', () => {
  // 核心工具分发与聊天页不引用新类型（由调用方接）
  assert.ok(!read('Core/Tools.swift').includes('LumoSkill'))
  assert.ok(!read('Views/ChatView.swift').includes('LumoSkill'))
  // 新文件都带 Lumo 前缀，符合约定的命名
  for (const k of ['Core/LumoSkillBundle.swift', 'Core/LumoSkillInstaller.swift', 'Core/LumoSkillSource.swift', 'Core/LumoSkillActivation.swift']) {
    assert.match(read(k), /import Foundation/)
  }
  assert.match(core.source, /LumoSkillFetcher/)
  // 没有把第三方技能内容内嵌进 App（Emil 包是调用方生成的资源，代码里只拼名字）
  assert.ok(!core.source.includes('emilkowalski/skills/skills/'))
  assert.ok(!newCore.includes('build and polish UI motion'), '不该把第三方技能正文抄进代码')
})
