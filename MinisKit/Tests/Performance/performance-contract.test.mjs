// 本地引擎 / 终端性能策略的契约测试（纯静态 + 纯逻辑校验，不需要 Swift/Xcode 编译器）。
// 运行（在 MinisKit/ 工程目录）：node --test Tests/Performance/*.test.mjs
//
// 说明（重要）：
//   · 这里不测、也不引用任何“实测性能数字”——本地 iSH 没有 Swift/Xcode 工具链，
//     跑不了真机帧率/内存，所以本文件只做两件事：
//     1) 源码契约：常量落在约定的区间、结构上确实有界/有节流/有释放路径/没有把 I/O 放回主线程；
//     2) 纯逻辑校验：把节流边界上的 UTF-8 切分算法按 Swift 实现逐行等价移植到 JS，用真实字节验证。
//   · 编译期与真机表现仍以 CI（xcodebuild）为准，不在本文件的证明范围内。

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync, existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const root = join(here, '..', '..') // MinisKit/ 工程目录
const read = (rel) => readFileSync(join(root, rel), 'utf8')

const engine = read('MinisKit/Core/GGUFEngine.swift')
const alpine = read('MinisKit/Core/AlpineSession.swift')
const guardSrc = read('MinisKit/Core/BackgroundProtection.swift')
const terminal = read('MinisKit/Views/AlpineTerminalView.swift')
const hub = read('MinisKit/Views/LocalModelHub.swift')

const between = (src, from, to) => {
  const a = src.indexOf(from)
  assert.ok(a >= 0, `找不到起点：${from}`)
  const b = src.indexOf(to, a + from.length)
  assert.ok(b > a, `找不到终点：${to}`)
  return src.slice(a, b)
}
const num = (src, re, label) => {
  const m = src.match(re)
  assert.ok(m, label)
  return Number(m[1])
}
const inThrottleRange = (v, label) => {
  assert.ok(v >= 0.05 && v <= 0.1, `${label} 应在 50–100ms 之间，实际 ${v}s`)
}

// MARK: - 1) 低内存设备：上下文 / 线程 / 输出缓存都收紧

test('GGUFBudget 承认低内存设备并有更紧的一档', () => {
  assert.match(engine, /public static var physicalGiB: Double/)
  assert.match(engine, /public static var isLowMemoryDevice: Bool \{ physicalGiB < 3\.5 \}/)
  // 低内存设备：上下文 1024 / 新 token 192
  assert.match(engine, /if gib < 3\.5 \{\s*budget\.maxContextTokens = 1024\s*budget\.maxNewTokens = 192/)
  // 线程上限随内存收紧：低内存 2、其它 4
  assert.match(engine, /let threadCap = gib < 3\.5 \? 2 : 4/)
  assert.match(engine, /budget\.threads = max\(1, min\(threadCap, cores \/ 2\)\)/)
  // 低电量/热状态直接降档
  assert.match(engine, /if info\.isLowPowerModeEnabled \{\s*budget\.threads = min\(2, budget\.threads\)/)
  assert.match(engine, /if info\.thermalState == \.serious \{\s*budget\.threads = 1/)
  assert.match(engine, /thermalState == \.critical \{[\s\S]{0,120}budget\.maxNewTokens = min\(48, budget\.maxNewTokens\)/)
})

test('输出缓存上限按设备内存收敛，并真的用来停止追加', () => {
  assert.match(engine, /public var maxCapturedBytes: Int = 0/)
  assert.match(engine, /public var capturedByteLimit: Int \{\s*maxCapturedBytes > 0 \? maxCapturedBytes : \(GGUFBudget\.isLowMemoryDevice \? 49_152 : 98_304\)/)
  const generate = between(engine, 'public func generate(', '/// 停止当前生成')
  assert.match(generate, /let byteLimit = max\(4_096, budgetSnapshot\.capturedByteLimit\)/)
  assert.match(generate, /if capturedBytes >= byteLimit \{[\s\S]{0,200}self\.stopFlag\.set\(true\)\s*slot\.requestStop\(\)/)
  // 单条增量超限时按字符边界截断，不会越过上限，也不会把字符切成一半
  assert.match(generate, /piece = Self\.utf8Prefix\(piece, maxBytes: room\)/)
  assert.match(engine, /nonisolated private static func utf8Prefix\(_ text: String, maxBytes: Int\) -> String/)
})

// MARK: - 2) 流式 UI：50–100ms 节流，而不是每个 token 一次

test('引擎把增量合并到 50–100ms 再交付，且返回值始终等于片段拼接', () => {
  const generate = between(engine, 'public func generate(', '/// 停止当前生成')
  const m = generate.match(/let emitInterval: TimeInterval = GGUFBudget\.isLowMemoryDevice \? ([\d.]+) : ([\d.]+)/)
  assert.ok(m, 'emitInterval 需要按设备给出明确常量')
  inThrottleRange(Number(m[1]), '引擎（低内存）emitInterval')
  inThrottleRange(Number(m[2]), '引擎 emitInterval')
  // 不再每来一个增量就回调一次
  assert.ok(!generate.includes('onToken(delta)'), '不允许每个 delta 都直接回调 onToken')
  assert.match(generate, /func emitPending\(\)[\s\S]{0,160}onToken\(piece\)/)
  // 流结束/被停止后一定要把合并中的尾巴交付出去
  assert.ok((generate.match(/emitPending\(\)/g) || []).length >= 2, 'emitPending() 至少要在循环内与循环后各调用')
  assert.match(generate, /emitPending\(\)\s*\n\s*\n\s*if Task\.isCancelled/)
  // 截断提示也走同一条交付路径，保证“返回值 = onToken 拼接”不被破坏
  assert.match(generate, /pendingText \+= marker/)
})

test('Alpine 回显与本地模型的界面更新都在 50–100ms 区间', () => {
  inThrottleRange(num(alpine, /static let flushInterval: TimeInterval = ([\d.]+)/, 'Alpine flushInterval'), 'Alpine flushInterval')
  inThrottleRange(num(hub, /if Date\(\)\.timeIntervalSince\(last\) >= ([\d.]+)/, 'LocalModelHub 界面节流'), 'LocalModelHub 界面节流')
  // 终端视图的滚动仍然跟随同一份转录，没有另起一条每字节更新的通道
  assert.match(terminal, /onChange\(of:linux\.transcript\)/)
})

// MARK: - 3) 避免主线程 I/O

test('主线程不做文件/系统调用：模型可读性检查与交互写入都在后台队列', () => {
  const generate = between(engine, 'public func generate(', '/// 停止当前生成')
  assert.doesNotMatch(generate, /isReadableFile/, 'generate 入口不允许在主线程查文件')
  assert.match(engine, /guard FileManager\.default\.isReadableFile\(atPath: modelPath\) else \{\s*let name = URL\(fileURLWithPath: modelPath\)\.lastPathComponent\s*resultBox\.set\(\.failure\(GGUFError\.modelMissing\(name\)\)\)/)
  assert.match(engine, /guard model\.isFileURL else \{\s*throw GGUFError\.modelMissing/)

  const hubGenerate = between(hub, 'private func generate()', 'let query = prompt')
  assert.doesNotMatch(hubGenerate, /LocalModelKit\.fileSize/, '模型体积检查不能留在主线程')
  assert.match(hub, /Task\.detached\(priority: \.userInitiated\) \{ LocalModelKit\.fileSize\(target\) \?\? 0 \}/)

  assert.match(alpine, /func send\(_ line:String\) async -> Bool/)
  assert.match(alpine, /worker\.async \{\s*let n = data\.withUnsafeBufferPointer/)
  assert.match(terminal, /if await linux\.send\(line\)/)
})

// MARK: - 4) 模型切换 / 预算变化：先卸载旧模型

test('会话槽按（路径, 加载指纹）复用：换模型或换参数都会先释放旧会话', () => {
  assert.match(engine, /fileprivate struct GGUFLoadKey: Equatable/)
  assert.match(engine, /private var loadedKey: GGUFLoadKey\?/)
  assert.match(engine, /let newKey = GGUFLoadKey\(config\.pointee\)/)
  assert.match(engine, /if let current, currentPath == newPath, currentKey == newKey \{\s*return current\s*\}/)
  // 指纹覆盖会被 session 固化的字段（桥在 open 时建上下文与采样器链）
  for (const field of ['nCtx', 'nBatch', 'threads', 'gpuLayers', 'maxTokens', 'maxSeconds', 'temperature', 'topP', 'topK', 'repeatPenalty', 'repeatLastN', 'seed', 'flags']) {
    assert.match(engine, new RegExp(`(let ${field}:|${field} = c\\.)`), `GGUFLoadKey 需要包含 ${field}`)
  }
  // 引擎侧：切换前把旧会话的释放排进同一条串行队列，且排在本次加载之前
  const generate = between(engine, 'public func generate(', '/// 停止当前生成')
  assert.match(generate, /if loadedModel != modelPath \|\| loadedKey != keySnapshot \{\s*loadedModel = nil\s*loadedKey = nil\s*worker\.async \{\s*slot\.close\(\)\s*\}\s*\}/)
  const closeAt = generate.indexOf('slot.close()')
  const runAt = generate.indexOf('Self.runWorker(')
  assert.ok(closeAt > 0 && runAt > closeAt, '关闭旧会话必须排在本次加载之前')
  assert.ok(!generate.includes('lumo_gguf_close('), '主线程不许直接释放模型')
  // 卸载与内存压力入口都会清掉驻留标记
  const unload = between(engine, 'public func unload()', '/// 内存警告 / 过热时的统一入口')
  assert.match(unload, /loadedModel = nil\s*loadedKey = nil/)
  // 收尾中的 generate 不许把已被 unload() 的模型标回“已驻留”
  assert.match(engine, /private var unloadEpoch = 0/)
  assert.match(unload, /unloadEpoch &?\+?= 1/)
  assert.ok((generate.match(/if unloadEpoch == epoch \{/g) || []).length >= 2, '正常结束与被停止两条收尾路径都要核对卸载版本号')
})

test('LocalModelHub 在模型切换或预算变化时显式卸载', () => {
  const hubTask = between(hub, 'Task { @MainActor in', 'let answer = try await engine.generate')
  assert.match(hubTask, /if budget != engine\.budget \{[\s\S]{0,240}engine\.unload\(\); engine\.budget = budget\s*\}/)
  assert.match(hubTask, /\} else if let current = engine\.loadedModel, current != target\.path \{[\s\S]{0,240}engine\.unload\(\)/)
  assert.match(hub, /\.onDisappear \{ engine\.unload\(\) \}/)
})

// MARK: - 5) 内存警告 / 热状态释放

test('内存警告与过热都会释放模型和 Alpine 缓存，且只动可再生内存', () => {
  assert.match(guardSrc, /UIApplication\.didReceiveMemoryWarningNotification/)
  assert.match(guardSrc, /NotificationCenter\.default\.publisher\(for:n\)/)
  const relieve = between(guardSrc, 'private func relieve(', 'func refresh()')
  assert.match(relieve, /if memoryWarning \|\| thermal == \.critical \{/)
  assert.match(relieve, /GGUFEngine\.shared\.releaseMemory\(\)/)
  assert.match(relieve, /AlpineSession\.shared\.releaseMemory\(\)/)
  assert.match(relieve, /PythonRunner\.shared\.releaseIfIdle\(\)/)
  // 较热时只在引擎空闲时释放，不打断正在跑的那一次生成
  assert.match(relieve, /if thermal == \.serious \{[\s\S]{0,200}if !GGUFEngine\.shared\.busy \{ GGUFEngine\.shared\.releaseMemory\(\) \}/)
  // 释放路径不删用户数据
  for (const banned of [/removeItem\(/, /rm\b/, /deleteFile/]) {
    assert.doesNotMatch(relieve, banned, '压力释放不得删除用户文件')
  }
  // unload 仍然只在后台队列释放
  const unload = between(engine, 'public func unload()', '/// 内存警告 / 过热时的统一入口')
  assert.match(unload, /worker\.async \{\s*slot\.close\(\)\s*\}/)
  // releaseMemory 是 unload 的语义别名，不新增任何假状态
  assert.match(engine, /public func releaseMemory\(\) \{\s*unload\(\)\s*\}/)
})

test('Alpine 释放内存只裁剪转录，不动会话与工作区', () => {
  const release = between(alpine, 'func releaseMemory()', 'fileprivate func append(')
  assert.match(release, /if transcript\.count > AlpineLimits\.transcriptTail \{\s*transcript = String\(transcript\.suffix\(AlpineLimits\.transcriptTail\)\)/)
  assert.doesNotMatch(release, /FileManager|removeItem|lumo_linux_cancel/, 'releaseMemory 不能删文件或中断会话')
})

// MARK: - 6) Linux 输出有界、不丢字、停止及时

test('Alpine 输出缓冲有硬上限，攒满会立刻交付而不是静默丢字', () => {
  const limits = between(alpine, 'enum AlpineLimits {', '/// 收集一次 guest 运行的输出')
  const tail = limits.match(/tailBytes = lowMemory \? ([\d_]+) : ([\d_]+)/)
  const hard = limits.match(/hardBytes = lowMemory \? ([\d_]+) : ([\d_]+)/)
  const pending = limits.match(/pendingBytes = lowMemory \? ([\d_]+) : ([\d_]+)/)
  assert.ok(tail && hard && pending, '三个上限都要有低内存/常规两档')
  const n = (s) => Number(s.replace(/_/g, ''))
  assert.ok(n(tail[1]) < n(hard[1]) && n(tail[2]) < n(hard[2]), '保留长度必须小于触发裁剪的长度')
  assert.ok(n(hard[2]) <= 262144, '常规设备的上限也不得超过 256 KiB')
  assert.ok(n(hard[1]) <= 131072, '低内存设备的上限再减半')
  assert.ok(n(pending[1]) <= 16384 && n(pending[2]) <= 32768, '待发缓冲同样有界')
  assert.match(alpine, /if pending\.count >= AlpineLimits\.pendingBytes \|\| now - last >= AlpineLimits\.flushInterval \{\s*last = now\s*flush\(\)\s*\}/)
  assert.ok(!alpine.includes('pending = Data(pending.suffix'), '待发缓冲不允许直接丢弃尾部输出')
  assert.match(alpine, /if bytes\.count > AlpineLimits\.hardBytes \{\s*var tail = Data\(bytes\.suffix\(AlpineLimits\.tailBytes\)\)/)
  // 自检输出不需要回显 → 一次多余的主线程投递都不发
  assert.match(alpine, /let test = AlpineOutput\(0,nil,echo:false\)/)
})

test('Alpine 转录在追加与结束时都被裁剪', () => {
  assert.match(alpine, /if transcript\.utf8\.count > AlpineLimits\.transcriptChars \{\s*transcript = String\(transcript\.suffix\(AlpineLimits\.transcriptTail\)\)\s*\}/)
  const tailOfRun = between(alpine, 'status = note; transcript += "\\n[\\(note)]\\n"', 'return code == 0 ?')
  assert.match(tailOfRun, /if transcript\.utf8\.count > AlpineLimits\.transcriptChars/)
})

test('结束输出在 worker 上解码，主线程只收成品字符串', () => {
  assert.match(alpine, /capture\.flush\(final:true\)/)
  assert.match(alpine, /let text = capture\.text\s*\n\s*DispatchQueue\.main\.async \{ continuation\.resume\(returning:\(code,text,true\)\) \}/)
  assert.ok(!alpine.includes('returning:(code,capture.text'), '不允许把 capture.text 的解码留到主线程闭包里')
  // 停止仍然走原子取消，且不必等主线程
  assert.match(alpine, /func stop\(\) \{\s*guard busy else \{ return \}\s*status = "正在停止…"; lumo_linux_cancel\(next\)/)
  assert.match(alpine, /onCancel:\{ lumo_linux_cancel\(id\) \}/)
})

// MARK: - 7) 节流边界上的 UTF-8 切分（算法等价移植的真实字节校验）

// 与 AlpineSession.swift 的 AlpineOutput.completePrefixLength 逐行等价。
function completePrefixLength(buf) {
  const n = buf.length
  if (n === 0) return 0
  let i = n - 1
  let back = 0
  while (i >= 0 && back < 4) {
    const b = buf[i]
    if (b < 0x80) return n
    if ((b & 0xc0) === 0xc0) {
      let need
      if ((b & 0xf8) === 0xf0) need = 4
      else if ((b & 0xf0) === 0xe0) need = 3
      else if ((b & 0xe0) === 0xc0) need = 2
      else return n
      return n - i >= need ? n : i
    }
    i -= 1
    back += 1
  }
  return n
}

// 与 GGUFEngine.swift 的 utf8Prefix 逐行等价。
function utf8Prefix(text, maxBytes) {
  if (maxBytes <= 0) return ''
  if (Buffer.byteLength(text) <= maxBytes) return text
  let out = ''
  let used = 0
  for (const ch of text) {
    const w = Buffer.byteLength(ch)
    if (used + w > maxBytes) break
    out += ch
    used += w
  }
  return out
}

test('任何字节切点都不会把多字节字符切断或解出替换字符', () => {
  assert.match(alpine, /private static func completePrefixLength\(_ data: Data\) -> Int/)
  assert.match(alpine, /let usable = final \? pending\.count : AlpineOutput\.completePrefixLength\(pending\)/)
  const samples = ['阿尔卑斯 aarch64 终端 🙂', 'plain ascii only', 'éàü—中文🙂🙃混合']
  for (const s of samples) {
    const bytes = Buffer.from(s, 'utf8')
    // 参考实现：只按字符串自己的字符边界能取到多少字节
    const boundary = (len) => {
      let n = 0
      for (const ch of s) {
        const w = Buffer.byteLength(ch)
        if (n + w > len) break
        n += w
      }
      return n
    }
    for (let cut = 1; cut <= bytes.length; cut++) {
      const head = bytes.subarray(0, cut)
      const usable = completePrefixLength(head)
      assert.equal(usable, boundary(cut), `切点 ${cut} 的完整前缀长度应落在字符边界上`)
      const decoded = head.subarray(0, usable).toString('utf8')
      assert.ok(decoded.startsWith('\u0000') === false)
      assert.ok(!decoded.includes('\uFFFD'), `切点 ${cut} 不应解出替换字符`)
      assert.equal(decoded, s.slice(0, decoded.length))
      // 保留半截的字节拼上后续数据后，必须还原成剩余全文
      const rest = Buffer.concat([head.subarray(usable), bytes.subarray(cut)])
      assert.equal(rest.toString('utf8'), s.slice(decoded.length), `切点 ${cut} 之后的数据不能丢`)
    }
  }
})

test('裁剪末尾输出后丢掉无主续字节，开头的替换字符不会出现', () => {
  assert.match(alpine, /private static func leadingContinuationCount\(_ data: Data\) -> Int/)
  assert.match(alpine, /let skip = AlpineOutput\.leadingContinuationCount\(tail\)\s*\n\s*if skip > 0 \{ tail = Data\(tail\.dropFirst\(skip\)\) \}/)
  const count = (buf) => {
    let skip = 0
    while (skip < buf.length && skip < 3 && (buf[skip] & 0xc0) === 0x80) skip += 1
    return skip
  }
  const s = '阿尔卑斯🙂aarch64'
  const bytes = Buffer.from(s, 'utf8')
  for (let start = 1; start < 12; start++) {
    const tail = bytes.subarray(start)
    const skip = count(tail)
    const decoded = tail.subarray(skip).toString('utf8')
    assert.ok(s.endsWith(decoded), `从 ${start} 开始裁剪后应是原文的后缀`)
    assert.ok(!decoded.startsWith('\uFFFD'), `从 ${start} 开始裁剪后不应出现替换字符`)
  }
})

test('输出上限截断按字节且不切断字符', () => {
  // 独立参考实现：逐个字符累加，直到再加一个就超字节上限。
  const reference = (text, limit) => {
    if (limit <= 0) return ''
    let out = ''
    for (const ch of text) {
      if (Buffer.byteLength(out) + Buffer.byteLength(ch) > limit) break
      out += ch
    }
    return out
  }
  const s = '中文abc🙂xyz'
  const total = Buffer.byteLength(s)
  for (let limit = 0; limit <= total + 4; limit++) {
    const out = utf8Prefix(s, limit)
    assert.equal(out, reference(s, limit), `limit=${limit} 应取到能装下的最长字符前缀`)
    assert.ok(Buffer.byteLength(out) <= Math.max(0, limit), `limit=${limit} 不得超字节上限`)
    assert.ok(s.startsWith(out), `limit=${limit} 必须是原文前缀`)
    assert.ok(!out.includes('\uFFFD'))
  }
  // 真超过上限时（不是“刚好装下”）必须比原文短，且不是整条丢弃
  assert.equal(utf8Prefix(s, 4), '中')
  assert.equal(utf8Prefix(s, 2), '')
  assert.equal(utf8Prefix(s, total), s)
})

// MARK: - 8) 只动策略，不造假数据、不改真实能力

test('没有模拟输出/假性能数字，也没有把推理改成假异步', () => {
  for (const src of [engine, alpine, guardSrc, hub]) {
    assert.doesNotMatch(src, /模拟回答|mock\s*response|fake[_-]?output/i)
    assert.doesNotMatch(src, /benchmark|fps\b|throughput\s*=|tokensPerSecond/i, '不得写入编造的性能数字')
  }
  assert.doesNotMatch(engine, /Task\.sleep/)
  assert.doesNotMatch(engine, /URLSession/)
  assert.doesNotMatch(alpine, /Thread\.sleep|usleep/)
  // 真实调用链仍在：桥接调用、单会话串行、取消通道
  assert.match(engine, /lumo_gguf_generate\(/)
  assert.match(engine, /lumo_gguf_request_stop\(/)
  assert.match(engine, /guard !busy else \{ throw GGUFError\.busy \}/)
  assert.match(alpine, /lumo_linux_run\(id,/)
  assert.match(alpine, /lumo_linux_write\(id, base, buffer\.count\)/)
  // 权限门禁没有因为性能改动被放宽
  assert.match(terminal, /guard permission == 2/)
  assert.doesNotMatch(hub, /URLSession|LLMService\.shared/)
})

test('受保护的文件与新增测试都在预期位置', () => {
  for (const rel of [
    'MinisKit/Core/AlpineSession.swift',
    'MinisKit/Core/GGUFEngine.swift',
    'MinisKit/Core/BackgroundProtection.swift',
    'MinisKit/Views/AlpineTerminalView.swift',
    'MinisKit/Views/LocalModelHub.swift',
    'Tests/Performance/performance-contract.test.mjs',
  ]) {
    assert.ok(existsSync(join(root, rel)), `${rel} 应存在`)
  }
})
