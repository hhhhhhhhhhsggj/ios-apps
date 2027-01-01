import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const read = p => readFileSync(new URL('../../MinisKit/' + p, import.meta.url), 'utf8')
const core = read('Core/LumoVisualCheck.swift')
const view = read('Views/LumoVisualCheckView.swift')
const all = core + '\n' + view
const close = (a, b, eps = 1e-6) => assert.ok(Math.abs(a - b) <= eps, `${a} !≈ ${b}`)

// —— 源文件里解析出的常量，测试与实现共用同一份数值 ——
const maxPixel = Number(/static let maxPixel = (\d+)/.exec(core)[1])
const maxBytes = /static let maxBytes = ([^\n]+)/.exec(core)[1].trim().split('*').map(Number).reduce((a, b) => a * b, 1)

// —— 与 Swift 实现一一对应的镜像（只做算术，不读任何用户文件）——
const thumbnailSize = (longest, cap = maxPixel) => (longest > 0 && cap > 0 ? Math.min(Math.max(1, longest), cap) : 0)
const topLeft = b => ({ x: b.x, y: 1 - (b.y + b.h), w: b.w, h: b.h })
const pixels = (n, size) => ({ x: n.x * size.w, y: n.y * size.h, w: n.w * size.w, h: n.h * size.h })
function fittedRect(image, box) {
  if (!(image.w > 0 && image.h > 0 && box.w > 0 && box.h > 0)) return { x: 0, y: 0, w: 0, h: 0 }
  const scale = Math.min(box.w / image.w, box.h / image.h)
  const w = image.w * scale, h = image.h * scale
  return { x: (box.w - w) / 2, y: (box.h - h) / 2, w, h }
}
const percentLabel = b => {
  const v = [b.x, b.y, b.w, b.h].map(n => Math.round(n * 100))
  return `x ${v[0]}% · y ${v[1]}% · 宽 ${v[2]}% · 高 ${v[3]}%`
}
const normalize = text => [...text.toLowerCase()].filter(ch => !/\s/.test(ch) && !['\u200B', '\u200C', '\u200D', '\uFEFF'].includes(ch)).join('')
function match(target, lines) {
  const needle = [...normalize(target)]
  if (!needle.length) return { state: 'empty', ids: [] }
  const hay = [], owners = []
  for (const line of lines) {
    const chars = [...normalize(line.text)]
    hay.push(...chars)
    owners.push(...chars.map(() => line.id))
  }
  if (hay.length < needle.length) return { state: 'missing', ids: [] }
  const hits = new Set()
  for (let start = 0; start <= hay.length - needle.length; start++) {
    let same = true
    for (let i = 0; i < needle.length && same; i++) if (hay[start + i] !== needle[i]) same = false
    if (same) for (let i = start; i < start + needle.length; i++) hits.add(owners[i])
  }
  return hits.size ? { state: 'found', ids: [...hits].sort((a, b) => a - b) } : { state: 'missing', ids: [] }
}
const readingOrder = lines => lines
  .map(l => ({ ...l, row: Math.round(l.box.minY * 50) }))
  .sort((a, b) => a.row - b.row || a.box.minX - b.box.minX)
  .map((l, index) => ({ ...l, id: index }))

test('入口契约：iOS 17+ @MainActor LumoVisualCheckView 无参数、不嵌套 NavigationStack', () => {
  assert.match(view, /@MainActor\s+struct LumoVisualCheckView: View \{/)
  const page = view.slice(view.indexOf('struct LumoVisualCheckView: View {'), view.indexOf('// MARK: - 预览'))
  assert.ok(page.length > 1000)
  assert.doesNotMatch(page, /init\s*\(/)        // 无参数：不自定义 init
  assert.doesNotMatch(page, /^ {4}(let|var) (?!body)/m)   // 没有需要外部传入的存储属性
  const code = view.split('\n').filter(l => !l.trim().startsWith('//')).join('\n')
  assert.doesNotMatch(code, /NavigationStack/) // 注释里说明边界，代码里不建导航栈
  assert.match(view, /Form \{[\s\S]*?\.formStyle\(\.grouped\)/)
  assert.match(view, /\.navigationTitle\("截图核对与设备体检"\)/)
  assert.match(core, /enum LumoVisualCheck \{/)
  assert.match(core, /enum LumoDeviceCheck \{/)
  assert.match(core, /struct Line: Identifiable, Equatable \{[\s\S]*?let box: CGRect/)
})

test('PhotosPicker 只选图：加载态、取消、错误与换图复核都有可见反馈', () => {
  for (const k of ['import PhotosUI', 'PhotosPicker(selection: $item, matching: .images, photoLibrary: .shared())', 'new.loadTransferable(type: Data.self)',
    '.disabled(busy)', 'ProgressView()', '正在本机降采样并识别文字…', 'Button("取消", role: .cancel) { cancel() }', '更换截图复核', '重新识别', '清除截图',
    'if let errorText', 'errorText = text', 'notice', '已取消本次识别', '这张图里没有识别到文字']) assert.ok(view.includes(k), k)
  assert.match(view, /Label\(image == nil \? "选择截图" : "更换截图复核"/)
  assert.match(view, /private func cancel\(\) \{ ticket = UUID\(\); busy = false;/)
  assert.doesNotMatch(all, /UIImage\(data:|UIImage\(contentsOfFile:|Data\(contentsOf:|PHPhotoLibrary|UIImageWriteToSavedPhotosAlbum|UIPasteboard|PHAsset/)
  assert.doesNotMatch(view, /FileManager|URLSession|URL\(/) // 视图只吃相册选择器交来的 Data
})

test('ImageIO 降采样：后台执行、按 EXIF 摆正、只解码到长边上限', () => {
  for (const k of ['kCGImageSourceShouldCache: false', 'kCGImageSourceCreateThumbnailFromImageAlways: true', 'kCGImageSourceCreateThumbnailWithTransform: true',
    'kCGImageSourceShouldCacheImmediately: true', 'kCGImageSourceThumbnailMaxPixelSize: max(1, longest)', 'CGImageSourceCreateWithData(data as CFData, sourceOptions)',
    'CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)', 'CGImageSourceGetCount(source) > 0', 'guard data.count <= maxBytes']) assert.ok(core.includes(k), k)
  assert.match(view, /Task\.detached\(priority: \.userInitiated\) \{ try LumoVisualCheck\.downsample\(data\) \}/)
  assert.equal(maxBytes, 33554432)
})

test('Vision OCR：本机后台识别，文字与归一化框逐行绑定', () => {
  for (const k of ['VNRecognizeTextRequest()', 'request.recognitionLevel = .accurate', 'request.recognitionLanguages = langs',
    'VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])', 'observation.topCandidates(1).first', 'observation.boundingBox',
    'box: topLeft(observation.boundingBox)', 'DispatchQueue.global(qos: .userInitiated).async', 'withCheckedThrowingContinuation', 'continuation.resume(returning: readingOrder(lines))',
    'static let languages = ["zh-Hans", "en-US"]']) assert.ok(core.includes(k), k)
  assert.match(core, /guard !Task\.isCancelled else \{ throw CancellationError\(\) \}/)
  assert.doesNotMatch(all, /VNRecognizeTextRequest\(completionHandler/)
  assert.doesNotMatch(view, /VNRecognizeTextRequest|VNImageRequestHandler/) // 视图不自己跑 OCR，只走核心
})

test('真实单位换算：缩略图上限、Vision 左下→左上、归一化→像素、等比适配、百分比标签', () => {
  assert.equal(maxPixel, 1600)
  assert.match(core, /return min\(max\(1, longestPixel\), cap\)/)
  assert.equal(thumbnailSize(4032), 1600)   // iPhone 原图 4032 长边 → 压到 1600
  assert.equal(thumbnailSize(1170), 1170)   // 小图不放大
  assert.equal(thumbnailSize(1), 1)
  assert.equal(thumbnailSize(0), 0)
  assert.equal(thumbnailSize(3024, 0), 0)
  assert.equal(thumbnailSize(-8), 0)

  assert.match(core, /CGRect\(x: box\.minX, y: 1 - box\.maxY, width: box\.width, height: box\.height\)/)
  const header = { x: 0.08, y: 0.90, w: 0.60, h: 0.06 } // Vision：原点左下
  const footer = { x: 0, y: 0, w: 1, h: 0.10 }
  const mid = { x: 0.5, y: 0.5, w: 0.4, h: 0.05 }
  const flip = b => topLeft(b)
  const tHeader = flip(header), tFooter = flip(footer), tMid = flip(mid)
  close(tHeader.x, 0.08); close(tHeader.y, 0.04); close(tHeader.w, 0.60); close(tHeader.h, 0.06) // 图顶那行 → y≈0.04
  close(tFooter.y, 0.9); assert.equal(tFooter.x, 0); assert.equal(tFooter.w, 1)               // 图底那行 → y≈0.9
  close(tMid.y, 0.45); close(tMid.x, 0.5); close(tMid.w, 0.4); close(tMid.h, 0.05)
  for (const b of [header, footer, mid].map(topLeft)) assert.ok(b.y >= 0 && b.y + b.h <= 1 + 1e-9)

  assert.match(core, /CGRect\(x: normalized\.minX \* size\.width, y: normalized\.minY \* size\.height,/)
  const p = pixels(topLeft(header), { w: 1170, h: 2532 }) // 降采样后的 1170×2532 截图
  close(p.x, 93.6); close(p.y, 101.28); close(p.w, 702); close(p.h, 151.92)

  assert.match(core, /let scale = min\(container\.width \/ image\.width, container\.height \/ image\.height\)/)
  assert.match(core, /x: \(container\.width - size\.width\) \/ 2, y: \(container\.height - size\.height\) \/ 2/)
  const portrait = fittedRect({ w: 1170, h: 2532 }, { w: 350, h: 360 }) // 竖屏表单宽 350、预览高 360
  close(portrait.h, 360); close(portrait.w, 1170 * 360 / 2532); close(portrait.x, (350 - 1170 * 360 / 2532) / 2); close(portrait.y, 0)
  const landscape = fittedRect({ w: 2532, h: 1170 }, { w: 700, h: 250 }) // 横屏旋转后：宽 700、预览压到 250
  close(landscape.h, 250); close(landscape.w, 2532 * 250 / 1170); close(landscape.x, (700 - 2532 * 250 / 1170) / 2); close(landscape.y, 0)
  assert.ok(portrait.w <= 350 && landscape.w <= 700 && landscape.h <= 250)
  assert.deepEqual(fittedRect({ w: 0, h: 10 }, { w: 350, h: 350 }), { x: 0, y: 0, w: 0, h: 0 })
  assert.deepEqual(fittedRect({ w: 10, h: 10 }, { w: 0, h: 0 }), { x: 0, y: 0, w: 0, h: 0 })
  assert.ok(core.includes('static func fittedRect(image: CGSize, in container: CGSize) -> CGRect'))
  assert.ok(view.includes('LumoVisualCheck.fittedRect(image: image.size, in: geo.size)'))
  assert.ok(view.includes('LumoVisualCheck.pixels(line.box, in: frame.size)'))
  assert.ok(view.includes('.offset(x: frame.minX + rect.minX, y: frame.minY + rect.minY)'))

  assert.ok(core.includes('"x \\(values[0])% · y \\(values[1])% · 宽 \\(values[2])% · 高 \\(values[3])%"'))
  assert.ok(core.includes('Int(($0 * 100).rounded())'))
  assert.equal(percentLabel({ x: 0.08, y: 0.04, w: 0.60, h: 0.06 }), 'x 8% · y 4% · 宽 60% · 高 6%')
  assert.equal(percentLabel({ x: 0.296, y: 0.44, w: 0.5, h: 0.055 }), 'x 30% · y 44% · 宽 50% · 高 6%')
})

test('阅读顺序与目标匹配：中文、英文大小写、去空白、跨行断词的真实回归', () => {
  const order = readingOrder([
    { id: 7, text: '第二行', box: { minX: 0.5, minY: 0.402 } },
    { id: 8, text: '第一行右', box: { minX: 0.4, minY: 0.401 } },
    { id: 9, text: '第一行左', box: { minX: 0.1, minY: 0.398 } }
  ])
  assert.deepEqual(order.map(l => l.text), ['第一行左', '第一行右', '第二行'])
  assert.deepEqual(order.map(l => l.id), [0, 1, 2])
  assert.ok(core.includes('let rowA = Int((a.box.minY * 50).rounded()), rowB = Int((b.box.minY * 50).rounded())'))
  assert.ok(core.includes('Line(id: pair.offset, text: pair.element.text, confidence: pair.element.confidence, box: pair.element.box)'))

  assert.ok(core.includes('if scalar.value == 0x200B || scalar.value == 0x200C || scalar.value == 0x200D || scalar.value == 0xFEFF { continue }'))
  assert.ok(core.includes('if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }'))
  assert.ok(core.includes('for start in 0...end where haystack[start..<(start + needle.count)].elementsEqual(needle)'))
  assert.ok(core.includes('return hits.isEmpty ? .missing : .found(hits)'))
  assert.equal(normalize(' 顺丰 速运 \n单号 '), '顺丰速运单号')
  assert.equal(normalize('Paid\u200B Invoice\uFEFF'), 'paidinvoice')

  const lines = [
    { id: 0, text: '订单详情' },
    { id: 1, text: '顺丰速运 SF' },
    { id: 2, text: '1234 5678 90' },
    { id: 3, text: 'Transaction: PAID' },
    { id: 4, text: '已 签 收' }
  ]
  assert.deepEqual(match('已签收', lines), { state: 'found', ids: [4] })        // 行内被 OCR 拆出空格
  assert.deepEqual(match('签收', lines), { state: 'found', ids: [4] })
  assert.deepEqual(match('12345678', lines), { state: 'found', ids: [2] })      // 去掉空格后命中
  assert.deepEqual(match('SF 1234 5678 90', lines), { state: 'found', ids: [1, 2] }) // 跨行断词
  assert.deepEqual(match('transaction:', lines), { state: 'found', ids: [3] })  // 英文忽略大小写
  assert.deepEqual(match('paid', lines), { state: 'found', ids: [3] })
  assert.deepEqual(match('订单', lines), { state: 'found', ids: [0] })
  assert.deepEqual(match('退款成功', lines), { state: 'missing', ids: [] })
  assert.deepEqual(match('   \n ', lines), { state: 'empty', ids: [] })
  assert.deepEqual(match('订单详情顺丰速运', lines), { state: 'found', ids: [0, 1] })
  assert.deepEqual(match('A', lines), { state: 'found', ids: [3] })    // 单个字母也算命中（Transaction / PAID）
  assert.deepEqual(match('Z', lines), { state: 'missing', ids: [] })
  assert.deepEqual(match('PAID', []), { state: 'missing', ids: [] })            // 还没有识别结果
  assert.match(core, /case empty[\s\S]*?case found\(Set<Int>\)[\s\S]*?case missing/)
  assert.ok(view.includes('LumoVisualCheck.match(target: target, lines: lines)'))
  assert.ok(core.includes('已出现（命中 \\(ids.count) 行）') && view.includes('Text(match.text)'))
  assert.ok(core.includes('未出现'))
  assert.ok(view.includes('用所选文字作为目标') && view.includes('取消所选文字'))
})

test('手动选取文字：点行选行、点框选行、命中行同步点亮', () => {
  for (const k of ['selected = selected == line.id ? nil : line.id', 'Button { selected = active ? nil : line.id } label: {', 'LumoVisualLineRow(line: line, selected: selected == line.id, matched: match.ids.contains(line.id))',
    'proxy.scrollTo("line-\\(id)", anchor: .center)', '.id("line-\\(line.id)")', 'matched: match.ids', 'onChange(of: selected)']) assert.ok(view.includes(k), k)
  assert.match(view, /\.strokeBorder\(active \? Color\.accentColor : \(hit \? Color\.orange : Color\.secondary\.opacity\(0\.6\)\), lineWidth: active \? 2\.5 : 1\)/)
  assert.ok(view.includes('LumoVisualHint("图上每个框对应下面列表的一行，点框即可选中那一行。")'))
  assert.ok(view.includes('LumoVisualCheck.percentLabel(line.box)'))
})

test('中文原生 Form 风格、加载与空态反馈、旋转适配与主线程性能', () => {
  assert.match(view, /Form \{[\s\S]*?Section\("隐私与边界"\)/)
  for (const k of ['.foregroundStyle(.primary)', '.foregroundStyle(.secondary)', 'struct LumoVisualHint: View', 'struct LumoVisualFeedback: View',
    'GeometryReader { geo in', '.aspectRatio(max(image.size.width, 1) / max(image.size.height, 1), contentMode: .fit)', '.frame(maxWidth: .infinity, maxHeight: maxHeight)',
    'verticalSize == .compact ? 190 : 360', '@Environment(\\.verticalSizeClass) private var verticalSize', 'if busy {', 'ProgressView()',
    '还没有选择截图', '暂无识别结果', '识别完成后逐行列出文字和位置']) assert.ok(view.includes(k), k)
  const preview = view.slice(view.indexOf('private struct LumoVisualPreview'), view.indexOf('private struct LumoVisualLineRow'))
  assert.ok(preview.includes('LumoVisualCheck.fittedRect(image: image.size, in: geo.size)'))
  assert.doesNotMatch(preview, /\.frame\(width: *[0-9]|\.frame\(height: *[0-9]/) // 预览尺寸随容器与屏幕方向变化，不写死
  assert.match(view, /\.buttonStyle\(\.plain\)/)
  assert.ok(core.includes('static func downsample') && view.includes('Task.detached'))
})

test('只读体检：引擎是否链接/运行、MCP 是否打开但不读口令、是否存在 GGUF，且不自动启动', () => {
  for (const k of ['dlopen(nil, RTLD_NOW)', 'dlsym(process, name) != nil', '"lumo_gguf_default_config", "llama_backend_init"',
    'Frameworks/llama.framework/llama', 'Bundle.main.bundleURL.appendingPathComponent', 'engine.busy || engine.loadedModel != nil',
    'engine.busy ? "运行中 · 正在生成" : "运行中 · 已载入模型"', '"已链接 · 未运行"', 'server.active || server.starting',
    'let scope = server.lan ? "局域网" : "仅本机"', 'server.endpoint ?? "正在监听"', '口令不读取、不显示',
    'url.pathExtension.lowercased() == "gguf"', 'FileManager.default.contentsOfDirectory(at: directory', '.skipsHiddenFiles',
    'static func items(engine: GGUFEngine, server: MCPServer, store: LocalModelStore) -> [Item]',
    '[engineItem(engine), mcpItem(server), modelItem(store)]']) assert.ok(core.includes(k), k)
  assert.ok(core.includes('return values?.isRegularFile == true && values?.isSymbolicLink != true'))
  assert.ok(view.includes('LumoDeviceCheck.items(engine: engine, server: mcp, store: models)'))
  assert.ok(view.includes('@ObservedObject private var engine = GGUFEngine.shared') && view.includes('@ObservedObject private var mcp = MCPServer.shared'))
  for (const k of ['本机设备助手体检（只读）', '重新体检', '推理引擎是否链接 / 正在运行', 'MCP 是否打开（不读取口令）', '模型目录里有没有 GGUF', '不会自动启动引擎或打开 MCP']) assert.ok(view.includes(k), k)
  // 体检绝不启动/加载/卸载，也不碰口令、不写文件
  assert.doesNotMatch(all, /\.start\(|\.generate\(|\.unload\(|tokenForCopy|secret|UserDefaults|write\(to:|createFile|removeItem|NWConnection|URLSession/)
})

test('隐私边界：本机离线、不上传/不写相册/不写日志/不发模型、不跨应用不执行命令', () => {
  assert.doesNotMatch(all, /URLSession|https?:\/\/|NWConnection|print\(|NSLog|os_log|Logger\(|os\.log|FileHandle|Data\(contentsOf|Process\(|posix_spawn|XCUIApplication|CGEvent|UIAccessibility|UIWindow|UIScreen/)
  assert.doesNotMatch(all, /LLMRequest|LLMClient|minis-model|ToolRunner|generate\(|ToolSpec|runTool|apple-vision/)
  assert.doesNotMatch(core, /UIDocumentPicker|FilePick|CNContact|ALAssets|AVCapture|ScreenCaptureKit|ReplayKit/)
  for (const k of ['不上传、不写入相册、不写日志，也不把截图或识别全文发给任何模型', '没有跨应用控制、凭据读取、屏幕抓取或点击输入，也不执行任何命令',
    '请在来源 App 里手动完成', '不会询问模型，也不会操作其它 App', '只在本机处理', '不上传、不写入相册、不写日志']) {
    assert.ok(view.includes(k), k)
  }
  for (const k of ['不联网、不上传、不写相册、不打日志', '不截屏、不点击输入', '不调用任何模型', '不读口令、不写任何文件']) assert.ok(core.includes(k), k)
})
