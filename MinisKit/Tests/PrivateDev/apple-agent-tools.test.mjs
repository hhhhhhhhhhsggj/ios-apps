import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'

const read = rel => readFileSync(new URL(rel, import.meta.url), 'utf8')
const core = read('../../MinisKit/Core/AppleAgentTools.swift')
const media = read('../../MinisKit/Core/AppleAgentToolsMedia.swift')
const doc = read('../../../APPLE-TOOLS.md')
const all = core + '\n' + media

// 契约表：工具名 → 实现函数、所在文件、参数、必填项
const TOOLS = {
  pdf_text:         {fn: 'pdfText',        file: 'media', params: ['path', 'pages', 'max_chars'],        required: ['path']},
  pdf_merge:        {fn: 'pdfMerge',       file: 'media', params: ['paths', 'output'],                   required: ['paths', 'output']},
  pdf_extract:      {fn: 'pdfExtract',     file: 'media', params: ['path', 'pages', 'output'],           required: ['path', 'pages', 'output']},
  pdf_render:       {fn: 'pdfRender',      file: 'media', params: ['path', 'page', 'width', 'output'],    required: ['path', 'output']},
  image_resize:     {fn: 'imageResize',    file: 'media', params: ['path', 'width', 'height', 'quality', 'output'], required: ['path', 'output']},
  image_exif:       {fn: 'imageEXIF',      file: 'media', params: ['path'],                              required: ['path']},
  image_palette:    {fn: 'imagePalette',   file: 'media', params: ['path', 'count'],                    required: ['path']},
  image_similarity: {fn: 'imageSimilarity', file: 'media', params: ['paths'],                            required: ['paths']},
  barcode_scan:     {fn: 'barcodeScan',    file: 'media', params: ['path'],                              required: ['path']},
  qr_create:        {fn: 'qrCreate',       file: 'media', params: ['text', 'size', 'level', 'output'],    required: ['text', 'output']},
  zip_list:         {fn: 'zipList',        file: 'core',  params: ['path', 'limit'],                    required: ['path']},
  dir_compare:      {fn: 'dirCompare',     file: 'core',  params: ['a', 'b', 'max'],                    required: ['a', 'b']}
}
const NAMES = Object.keys(TOOLS)
const READ_ONLY = ['pdf_text', 'image_exif', 'image_palette', 'image_similarity', 'barcode_scan', 'zip_list', 'dir_compare']
const WRITERS = NAMES.filter(n => !READ_ONLY.includes(n))
const sourceOf = tool => (TOOLS[tool].file === 'core' ? core : media)

const specBlock = name => {
  const start = core.indexOf(`ToolSpec(name: "${name}"`)
  assert.ok(start >= 0, `specs 里缺少 ${name}`)
  const next = core.indexOf('ToolSpec(name: "', start + 10)
  return core.slice(start, next < 0 ? core.length : next)
}

const funcBlock = (tool, file) => {
  const fn = TOOLS[tool].fn
  const start = file.indexOf(`static func ${fn}(`)
  assert.ok(start >= 0, `源码里缺少函数 ${fn}`)
  const rest = file.slice(start + 10)
  const ends = ['\n    static func ', '\n    /// ', '\n    // MARK:'].map(mark => {
    const i = rest.indexOf(mark)
    return i < 0 ? Number.MAX_SAFE_INTEGER : i
  })
  return file.slice(start, start + 10 + Math.min(...ends))
}

test('至少 10 个原生 Apple 工具，命名唯一且都是新增名字', () => {
  assert.ok(NAMES.length >= 10, '至少 10 个工具')
  assert.equal(new Set(NAMES).size, NAMES.length)
  const declared = [...core.matchAll(/ToolSpec\(name: "([a-z_]+)"/g)].map(m => m[1])
  assert.deepEqual(declared.slice().sort(), NAMES.slice().sort(), 'specs 里的工具名要和契约表一致')
  for (const name of NAMES) assert.ok(name.length > 3 && name.includes('_'), name + ' 应使用蛇形命名')
  assert.match(core, /^enum AppleAgentTools \{/m)
  assert.match(core, /static let specs: \[ToolSpec\]/)
})

test('每个工具都有说明、参数与必填声明', () => {
  for (const name of NAMES) {
    const block = specBlock(name)
    const description = block.match(/description: "([^"]+)"/)
    assert.ok(description && description[1].length >= 24, `${name} 的 description 太短`)
    for (const param of TOOLS[name].params) {
      assert.ok(block.includes(`"${param}": [`), `${name} 缺少参数 ${param}`)
    }
    const required = block.match(/required: \[([^\]]*)\]/)
    assert.ok(required, `${name} 缺少 required`)
    for (const key of TOOLS[name].required) {
      assert.ok(required[1].includes(`"${key}"`), `${name} 的 required 缺少 ${key}`)
    }
    assert.ok(block.includes('"type":'), `${name} 参数没有 JSON Schema 类型`)
  }
})

test('readOnly 与 titles 可直接接线，覆盖所有工具', () => {
  assert.match(core, /static let readOnly: Set<String> = \[/)
  assert.match(core, /static let titles: \[String: String\] = \[/)
  const roBlock = core.slice(core.indexOf('static let readOnly'), core.indexOf('static let titles'))
  const roNames = [...roBlock.matchAll(/"([a-z_]+)"/g)].map(m => m[1])
  assert.deepEqual(roNames.slice().sort(), READ_ONLY.slice().sort(), 'readOnly 只应包含不写文件的工具')
  const titleBlock = core.slice(core.indexOf('static let titles'), core.indexOf('static let specs'))
  const titles = {}
  for (const m of titleBlock.matchAll(/"([a-z_]+)": "([^"]+)"/g)) titles[m[1]] = m[2]
  assert.deepEqual(Object.keys(titles).sort(), NAMES.slice().sort(), 'titles 要覆盖且只覆盖这 12 个工具')
  for (const name of NAMES) assert.ok(titles[name].length >= 2, `${name} 的 title 不能为空`)
  // titles 不写死到已存在文件里：本文件只允许新文件，接线由父任务完成
  for (const name of WRITERS) assert.ok(!READ_ONLY.includes(name), `${name} 是写工具，不应出现在 readOnly`)
})

test('run 只分发已知工具，未知名字返回 nil', () => {
  assert.match(core, /static func run\(_ name: String, _ args: Args\) async -> String\? \{/)
  const runStart = core.indexOf('static func run(_ name: String, _ args: Args) async -> String? {')
  const runBlock = core.slice(runStart, core.indexOf('/// 参数校验、路径边界', runStart))
  assert.match(runBlock, /default:\s+return nil/)
  for (const name of NAMES) {
    const fn = TOOLS[name].fn
    const pattern = new RegExp(`case "${name}":\\s+return await Support\\.attempt \\{ try\\s+(await )?${fn}\\(args\\) \\}`)
    assert.match(runBlock, pattern, `${name} 的分发分支缺失或格式不对`)
    assert.match(runBlock, /Support\.attempt/, '错误要统一经 attempt 转成 error: 文案')
  }
  assert.equal([...runBlock.matchAll(/case "[a-z_]+":/g)].length, NAMES.length, 'run 的 case 数要和工具数一致')
})

test('每个工具的实现函数都在允许的新文件里', () => {
  for (const name of NAMES) {
    const {fn} = TOOLS[name]
    const file = sourceOf(name)
    const isWriter = WRITERS.includes(name)
    const head = isWriter ? `static func ${fn}(_ args: Args) async throws -> String {` : `static func ${fn}(_ args: Args) throws -> String {`
    assert.ok(file.includes(head), `${name} 应实现为 ${head}`)
  }
  assert.ok(!all.includes('TODO'), '不允许留 TODO 占位')
  assert.ok(!all.includes('fatalError'), '不允许 fatalError 占位')
  assert.ok(!all.includes('未实现'), '不允许未实现的占位分支')
})

test('写工具全部经过 commitNewFile；只读工具完全不写盘', () => {
  for (const name of WRITERS) {
    const block = funcBlock(name, sourceOf(name))
    assert.ok(block.includes('Support.commitNewFile('), `${name} 必须通过 commitNewFile 落盘`)
    assert.match(block, /try await Support\.commitNewFile\(/, `${name} 要 await 用户确认`)
  }
  for (const name of READ_ONLY) {
    const block = funcBlock(name, sourceOf(name))
    for (const forbidden of ['commitNewFile', 'AskBus', '.write(to:', 'createDirectory', 'removeItem', 'forWriting', 'CIImage', 'CIContext']) {
      assert.ok(!block.includes(forbidden), `只读工具 ${name} 不应出现 ${forbidden}`)
    }
  }
})

test('写文件：主任务、标准权限、用户确认、取消、并发与不覆盖全部到位', () => {
  const start = core.indexOf('static func commitNewFile(')
  assert.ok(start > 0)
  const block = core.slice(start, core.indexOf('// MARK: 页范围', start))
  assert.ok((block.match(/RunScope\.child == nil/g) || []).length >= 2, '确认前后都要留在主任务')
  assert.ok((block.match(/ToolAccess\.level >= 1/g) || []).length >= 2, '确认前后都要复核权限')
  assert.ok((block.match(/!Task\.isCancelled/g) || []).length >= 2, '确认前后都要检查取消')
  assert.match(block, /AskBus\.shared\.ask\(AskBus\.Question\(prompt: prompt, options: \["允许写入", "取消"\], allowOther: false\)\)/)
  assert.match(block, /guard gate\.reserve\(key\) else \{ throw Fault\(/)
  assert.match(block, /defer \{ gate\.release\(key\) \}/)
  assert.ok((block.match(/fm\.fileExists\(atPath: target\.url\.path\)/g) || []).length >= 2, '确认前后都要查是否已存在')
  assert.match(block, /data\.write\(to: target\.url, options: \.withoutOverwriting\)/)
  assert.match(block, /guard written == data\.count else \{/, '写完要核对大小')
  assert.match(block, /data\.count <= maxOutputBytes/, '写前限制输出大小')
  // 顺序：占位 → 存在性 → 确认 → 复检 → 不覆盖写入
  const afterAsk = block.indexOf('AskBus.shared.ask')
  const checkBefore = block.indexOf('fm.fileExists(atPath: target.url.path)')
  const checkAfter = block.indexOf('fm.fileExists(atPath: target.url.path)', afterAsk)
  const writeAt = block.indexOf('.withoutOverwriting')
  assert.ok(block.indexOf('gate.reserve(key)') < afterAsk, '要先占位再问用户')
  assert.ok(checkBefore > 0 && checkBefore < afterAsk, '确认前要查一次是否已存在')
  assert.ok(checkAfter > afterAsk, '确认后要再查一次是否已存在')
  assert.ok(checkAfter < writeAt, '复检通过后才写入')
  assert.ok(afterAsk < writeAt, '先确认再写入')
  // 并发闸门本身是锁 + 互斥集合
  assert.match(core, /final class WriteGate: @unchecked Sendable/)
  assert.match(core, /private let lock = NSLock\(\)/)
  assert.match(core, /private var busy: Set<String> = \[\]/)
  assert.match(core, /private static let gate = WriteGate\(\)/)
  // 输出路径只允许 work/ 新文件
  assert.match(core, /static func outputTarget\(_ raw: String, exts: Set<String>\) throws -> OutputTarget/)
  assert.match(core, /guard tp\.valid, tp\.area == "work", !tp\.parts\.isEmpty else \{\s*\n\s*throw Fault\("输出只能写到 work\/ 目录内/)
})

test('输入只认 work/ 里的普通文件：拒绝链接、特殊文件、隐藏文件、越界和超限', () => {
  const start = core.indexOf('static func workFile(')
  const block = core.slice(start, core.indexOf('// MARK: 输出路径', start))
  assert.match(block, /let tp = ToolPath\(path\)/)
  assert.match(block, /guard tp\.valid, tp\.area == "work", !tp\.parts\.isEmpty else \{/)
  assert.match(block, /guard !tp\.parts\.contains\(where: \{ \$0\.hasPrefix\("\."\) \|\| \$0\.utf8\.contains\(0\) \}\) else \{/)
  assert.match(block, /guard let url = tp\.url else \{ throw Fault\("路径无效，或路径上有符号链接"\) \}/)
  assert.match(block, /values\.isSymbolicLink == true/)
  assert.match(block, /guard values\.isRegularFile == true else \{/)
  assert.match(block, /guard size <= maxBytes else \{/)
  assert.match(block, /path\.utf8\.count <= 400, !path\.utf8\.contains\(0\)/)
  // 任何工具都不许绕过 ToolPath 直接拼路径 / 列沙盒目录
  assert.ok(!/documentDirectory/.test(all), '不能直接访问沙盒目录')
  assert.ok(!/URL\(fileURLWithPath:/.test(all), '不能用 fileURLWithPath 绕过 ToolPath')
  assert.ok(!/appendingPathComponent/.test(all), '不能用 appendingPathComponent 拼用户路径')
  assert.ok((all.match(/Support\.workFile\(/g) || []).length >= 10, '所有输入都应经 Support.workFile')
})

test('不联网、不调用模型、不引入第三方或私有 API', () => {
  for (const forbidden of ['URLSession', 'http://', 'https://', 'Process(', 'NSTask', 'dlopen', 'dlsym', 'WKWebView', 'JSContext', 'UIApplication', 'UIPasteboard', 'NSClassFromString', 'performSelector', 'objc_msgSend']) {
    assert.ok(!all.includes(forbidden), `不应该出现 ${forbidden}`)
  }
  const imports = [...all.matchAll(/^import ([\w.]+)$/gm)].map(m => m[1])
  const allowed = new Set(['Foundation', 'CoreGraphics', 'ImageIO', 'UniformTypeIdentifiers', 'CryptoKit', 'PDFKit', 'Vision', 'CoreImage'])
  assert.ok(imports.length >= 6)
  for (const framework of imports) assert.ok(allowed.has(framework), `不允许的框架：${framework}`)
  assert.ok(!imports.includes('UIKit'), '全程用 CoreGraphics/ImageIO，不依赖主线程 UIKit')
  // 不联网也不上传：没有任何 URLRequest / 上传 API
  for (const net of ['URLRequest', 'upload', 'URLComponents', 'dataTask']) assert.ok(!all.includes(net), `不应该出现 ${net}`)
})

test('大小、像素、页数、条目上限都写在常量里并被真正使用', () => {
  const limits = [
    ['maxImageBytes', '40 * 1024 * 1024'],
    ['maxPDFBytes', '40 * 1024 * 1024'],
    ['maxArchiveBytes', '40 * 1024 * 1024'],
    ['maxInputPixels', '60_000_000'],
    ['maxInputSide', '12_000'],
    ['maxPDFPages', '400'],
    ['maxPagesPerCall', '30'],
    ['maxOutputBytes', '32 * 1024 * 1024'],
    ['maxQueryImages', '4']
  ]
  for (const [name, value] of limits) {
    assert.ok(core.includes(`static let ${name} = ${value}`), `常量 ${name} 应为 ${value}`)
    assert.ok((all.match(new RegExp(name, 'g')) || []).length >= 2, `${name} 定义了却没用`)
  }
  assert.ok(all.includes('guard width >= 1, height >= 1'))
  assert.match(media, /guard width <= 4096, height <= 4096 else \{/)
  assert.match(media, /guard Int64\(width\) \* Int64\(height\) <= 16_000_000 else \{/)
  assert.match(media, /let maxPixels = 8_000_000/)
  assert.match(media, /height > 4096/)
  assert.match(core, /result\.count <= maxPages/)
  assert.match(media, /guard pageCount <= Support\.maxPDFPages else \{/)
  assert.match(core, /guard result\.count <= maxPages else \{ throw Fault\("一次最多处理 \\\(maxPages\) 页/)
  assert.match(core, /guard cdSize <= 8 \* 1024 \* 1024 else \{/)
  assert.match(core, /let tailLength = Int\(min\(size, 65_557\)\)/)
  assert.match(core, /while cursor \+ 46 <= cd\.count, names\.count < 20_000 \{/)
  assert.match(core, /guard let enumerator = fm\.enumerator\(at: folder\.url,/)
  assert.match(core, /if visited > cap \{ throw Fault\(/)
  assert.match(core, /cap: 4000/)
  assert.match(core, /let limit = min\(200, max\(1, Support\.int\("limit", args\) \?\? 40\)\)/)
  assert.match(core, /let limit = min\(500, max\(20, Support\.int\("max", args\) \?\? 200\)\)/)
  assert.match(media, /let budget = min\(20_000, max\(400, Support\.int\("max_chars", args\) \?\? 6000\)\)/)
  assert.match(media, /let requestedWidth = min\(2048, max\(320, Support\.int\("width", args\) \?\? 1200\)\)/)
  assert.match(media, /let size = min\(1024, max\(128, Support\.int\("size", args\) \?\? 360\)\)/)
  assert.match(media, /guard bytes\.count <= 1200 else \{/)
  assert.match(media, /let want = min\(8, max\(2, Support\.int\("count", args\) \?\? 5\)\)/)
  assert.match(media, /guard \(2\.\.\.8\)\.contains\(list\.count\) else \{ throw Support\.Fault\("paths 需要 2–8 个 PDF 路径/)
  assert.match(media, /guard \(2\.\.\.Support\.maxQueryImages\)\.contains\(list\.count\) else \{/)
  assert.match(media, /maxPages: 60\)/)
  assert.match(media, /maxPages: Support\.maxPagesPerCall\)/)
})

test('文档覆盖 12 个工具：每个都有可点击项目引用与可运行的测试参数', () => {
  const titles = {}
  const titleBlock = core.slice(core.indexOf('static let titles'), core.indexOf('static let specs'))
  for (const m of titleBlock.matchAll(/"([a-z_]+)": "([^"]+)"/g)) titles[m[1]] = m[2]

  for (const name of NAMES) {
    const heading = `### ${name} · ${titles[name]}`
    const at = doc.indexOf(heading)
    assert.ok(at >= 0, `文档缺少小节：${heading}`)
    const rest = doc.slice(at)
    const nextHeading = rest.indexOf('\n### ', 5)
    const section = nextHeading < 0 ? rest : rest.slice(0, nextHeading)

    // 可点击项目引用：文件名:行号 + minis:// 链接，且行号真的落在实现函数上
    const ref = section.match(/`?(AppleAgentTools(?:Media)?\.swift):(\d+)`?/)
    assert.ok(ref, `${name} 缺少 文件:行号 形式的项目引用`)
    const lines = sourceOf(name).split('\n')
    const line = lines[Number(ref[2]) - 1] || ''
    assert.ok(line.includes(`static func ${TOOLS[name].fn}(`), `${name} 引用的 ${ref[1]}:${ref[2]} 不是 ${TOOLS[name].fn} 的定义行（实际是：${line.trim()}）`)
    assert.ok(section.includes(`minis://workspace/ios-apps/MinisKit/MinisKit/Core/${ref[1]}`), `${name} 的项目引用要能点击（minis:// 链接）`)

    // 测试参数：合法 JSON，键必须是声明过的参数，必填项必须出现
    const json = section.match(/```json\n([\s\S]*?)```/)
    assert.ok(json, `${name} 缺少 json 测试参数`)
    let args
    try { args = JSON.parse(json[1]) } catch (error) { assert.fail(`${name} 的测试参数不是合法 JSON：${error.message}`) }
    for (const key of Object.keys(args)) {
      assert.ok(TOOLS[name].params.includes(key), `${name} 的测试参数用了未声明的 ${key}`)
    }
    for (const key of TOOLS[name].required) {
      assert.ok(key in args, `${name} 的测试参数缺少必填项 ${key}`)
    }
    // 路径类参数都要落在 work/ 里，且不能是隐藏文件或危险路径
    for (const key of ['path', 'paths', 'a', 'b', 'output']) {
      if (!(key in args)) continue
      for (const value of String(args[key]).split('\n')) {
        assert.ok(value.startsWith('work/'), `${name} 的 ${key} 应指向 work/：${value}`)
        assert.ok(!value.includes('..') && !value.includes('//'), `${name} 的 ${key} 不应含 .. 或 //`)
        assert.ok(!/\/\./.test(value), `${name} 的 ${key} 不应指向隐藏文件`)
      }
    }
  }
  assert.ok(/不联网|本地/.test(doc), '文档要说明本地执行')
})
