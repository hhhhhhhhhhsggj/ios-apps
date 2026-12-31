// iSH 引擎（`MinisKit/Core/AlpineSession.swift`）的 AI 使用性能契约测试。
// 运行（在 MinisKit/ 工程目录）：node --test Tests/Alpine/*.test.mjs
//
// 说明（重要，先读）：
//   · 这里**不测任何实测性能数字**：本环境没有 Swift/Xcode 工具链，跑不了真机帧率/内存。
//     本文件只做两件事：
//     1) 源码契约：确认这一轮改动确实落在 iSH 专有的 AlpineSession.swift 里、
//        结构上确实「主线程一次只排一个 drain」「待交付有界」「路径缓存有存在性检查」、
//        并且安全/隔离语义（前台单会话、命令长度上限、交互写入上限、权限门禁、只走 4 个桥符号）没有被放宽；
//     2) 纯逻辑校验：把 `AlpineDelivery.push/take/trimLocked` 与「主队列 FIFO」按 Swift 实现逐行等价
//        移植到 JS，用真实的分片序列 + 随机调度验证「不丢字、顺序不变、重绘次数不随字节数线性增长」。
//   · 编译期与真机表现仍以 CI（xcodebuild）为准，不在本文件的证明范围内。
//   · 本文件只读源码，不写任何文件，也不联网。

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync, existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const root = join(here, '..', '..') // MinisKit/ 工程目录
const read = (rel) => readFileSync(join(root, rel), 'utf8')

const alpine = read('MinisKit/Core/AlpineSession.swift')
const bridgeC = read('MinisKit/Alpine/LumoLinux.c')
const bridgeH = read('MinisKit/Alpine/LumoLinux.h')
const terminal = read('MinisKit/Views/AlpineTerminalView.swift')

const between = (src, from, to, label = from) => {
  const a = src.indexOf(from)
  assert.ok(a >= 0, `找不到起点：${label}`)
  const b = src.indexOf(to, a + from.length)
  assert.ok(b > a, `找不到终点：${to}`)
  return src.slice(a, b)
}
const num = (src, re, label) => {
  const m = src.match(re)
  assert.ok(m, label)
  return Number(m[1].replace(/_/g, ''))
}

const LIMITS = { flush: 0.08, hard: 262_144, tail: 196_608, pending: 32_768 }

// MARK: - 1) 这一轮只动 iSH 专有 Swift，四个桥符号一个不多一个不少

test('iSH 专有文件只调用原有的 4 个 bridge 符号（没有新增 C/内核接口）', () => {
  // 只认 `lumo_linux_*` 家族（自检串里还有 `lumo_pipe` 这种普通文本，不算符号）
  const symbols = [...new Set(alpine.match(/lumo_linux_[a-z_]+/g) || [])].sort()
  assert.deepEqual(symbols, [
    'lumo_linux_boot',
    'lumo_linux_cancel',
    'lumo_linux_run',
    'lumo_linux_write',
  ])
  // 头文件里声明的仍然是这 4 个，签名没被这一轮改过
  for (const fn of ['lumo_linux_boot', 'lumo_linux_run', 'lumo_linux_write', 'lumo_linux_cancel']) {
    assert.match(bridgeH, new RegExp(`\\b${fn}\\s*\\(`), `${fn} 应仍在 LumoLinux.h 里声明`)
    assert.match(bridgeC, new RegExp(`^int ${fn}|^void ${fn}`, 'm'), `${fn} 应仍在 LumoLinux.c 里定义`)
  }
  // 没有偷渡宿主进程 / 网络 / 动态代码（JIT、spawn、越权）
  for (const banned of [
    /URLSession/, /posix_spawn/, /\bProcess\(/, /\bsystem\s*\(/, /mprotect/, /\bmmap\b/,
    /setuid|setgid|persona|requestAuthorization/, /removeItem/, /\bJIT\b/,
  ]) {
    assert.doesNotMatch(alpine, banned, `AlpineSession.swift 不允许出现 ${banned}`)
  }
})

// MARK: - 2) 输出节流常量与输出上限：一个都没动

test('节流与内存上限保持原值（50–100ms / 256 KiB / 32 KiB 待发）', () => {
  assert.equal(num(alpine, /static let flushInterval: TimeInterval = ([\d.]+)/, 'flushInterval'), LIMITS.flush)
  const limits = between(alpine, 'enum AlpineLimits {', '/// 收集一次 guest 运行的输出')
  assert.equal(num(limits, /tailBytes = lowMemory \? ([\d_]+) : [\d_]+/, 'tailBytes'), 98_304)
  assert.equal(num(limits, /tailBytes = lowMemory \? [\d_]+ : ([\d_]+)/, 'tailBytes'), LIMITS.tail)
  assert.equal(num(limits, /hardBytes = lowMemory \? ([\d_]+) : [\d_]+/, 'hardBytes'), 131_072)
  assert.equal(num(limits, /hardBytes = lowMemory \? [\d_]+ : ([\d_]+)/, 'hardBytes'), LIMITS.hard)
  assert.equal(num(limits, /pendingBytes = lowMemory \? ([\d_]+) : [\d_]+/, 'pendingBytes'), 16_384)
  assert.equal(num(limits, /pendingBytes = lowMemory \? [\d_]+ : ([\d_]+)/, 'pendingBytes'), LIMITS.pending)
  assert.ok(LIMITS.tail < LIMITS.hard && LIMITS.hard <= 262_144 && LIMITS.pending <= 32_768)
  // 触发条件、裁剪方式、UTF-8 前缀切分全部原样保留
  assert.match(alpine, /if pending\.count >= AlpineLimits\.pendingBytes \|\| now - last >= AlpineLimits\.flushInterval \{\s*last = now\s*flush\(\)\s*\}/)
  assert.match(alpine, /if bytes\.count > AlpineLimits\.hardBytes \{\s*var tail = Data\(bytes\.suffix\(AlpineLimits\.tailBytes\)\)/)
  assert.match(alpine, /let usable = final \? pending\.count : AlpineOutput\.completePrefixLength\(pending\)/)
  assert.ok(!alpine.includes('pending = Data(pending.suffix'), '待发缓冲不允许直接丢弃尾部输出')
  assert.match(alpine, /let test = AlpineOutput\(0,nil,echo:false\)/)
})

// MARK: - 3) 主线程交付：一次只排一个 drain（重绘次数不再随输出字节数线性增长）

test('flush 交给合并器，不再每次 flush 各排一个主线程任务', () => {
  const flush = between(alpine, 'func flush(final: Bool = false)', 'var text: String')
  assert.match(flush, /AlpineDelivery\.shared\.push\(text, ticket: ticket, trace: key\)/)
  // 旧写法（每 32KB 一次 main.async → 一次转录拼接 + 一次 SwiftUI 重排）必须已经消失
  assert.ok(!flush.includes('DispatchQueue.main.async'), 'flush 里不应再有直接的主线程投递')
  assert.ok(!alpine.includes('AlpineSession.shared.append(text, ticket: token, trace: trace)'))
  assert.ok(!alpine.includes('let token = ticket, trace = key'))
  // 全文件唯一的 main.async 投递点：合并器里那一个，且只在「此前没有排队」时才排
  const code = alpine.split('\n').filter((l) => !l.trimStart().startsWith('///')).join('\n')
  const mainAsync = code.match(/DispatchQueue\.main\.async/g) || []
  assert.equal(mainAsync.length, 3, '主线程投递点：echo、合并器 drain、run 结果回主线程，共 3 处')
  assert.match(alpine, /let schedule = !scheduled && !segments\.isEmpty\s*\n\s*if schedule \{ scheduled = true \}/)
  assert.match(alpine, /if schedule \{ DispatchQueue\.main\.async \{ AlpineSession\.shared\.deliver\(AlpineDelivery\.shared\.take\(\)\) \} \}/)
  // 顺序：run 的结果仍然在最后一次 flush 之后排同一条主队列（FIFO），所以「尾部提示」不会跑到输出前面
  const run = between(alpine, 'func run(_ command: String', 'let (rawCode,output,ok) = result')
  const flushAt = run.indexOf('capture.flush(final:true)')
  const resumeAt = run.indexOf('DispatchQueue.main.async { continuation.resume(returning:(code,text,true)) }')
  assert.ok(flushAt > 0 && resumeAt > flushAt, '结果回主线程必须排在最后一次 flush 之后')
})

test('合并器：同一 (ticket, trace) 合并、取走即放开标记、待交付有界', () => {
  const delivery = between(alpine, 'private final class AlpineDelivery', '/// 收集一次 guest 运行的输出')
  assert.match(delivery, /struct Segment \{ let ticket: UInt64; let trace: String\?; var text: String \}/)
  assert.match(delivery, /if var last = segments\.last, last\.ticket == ticket, last\.trace == trace \{\s*last\.text \+= text/)
  assert.match(delivery, /chars \+= text\.count/)
  assert.match(delivery, /func take\(\) -> \[Segment\]/)
  assert.match(delivery, /scheduled = false\s*\n\s*lock\.unlock\(\)\s*\n\s*return batch/)
  assert.ok(delivery.includes('while chars > AlpineLimits.transcriptChars, !segments.isEmpty'), '待交付必须按字符上限丢头留尾')
  assert.ok(!/removeAll\(/.test(delivery.split('func take()')[0]), 'push 路径不允许清空待交付（只在 take 里整体取走）')
  // 主线程上一批只落一次转录（一次 @Published → 一次重绘）
  assert.match(alpine, /fileprivate func deliver\(_ batch: \[AlpineDelivery\.Segment\]\) \{\s*for segment in batch \{\s*append\(segment\.text, ticket: segment\.ticket, trace: segment\.trace\)/)
  const append = between(alpine, 'fileprivate func append(', '/// 主线程上一次落完整批待交付输出')
  assert.equal((append.match(/transcript \+= text/g) || []).length, 1, 'append 里只允许一次转录追加')
})

// MARK: - 4) 逐行等价移植 + 随机调度：不丢字、顺序不变、drain 次数受主线程节奏约束

// Swift 的 `String.count` 是「字符（grapheme cluster）数」：代理对（emoji）算 1 个。
const charLen = (s) => {
  let n = s.length
  for (let i = 0; i < s.length - 1; i++) {
    const c = s.charCodeAt(i)
    if (c >= 0xd800 && c <= 0xdbff) {
      const d = s.charCodeAt(i + 1)
      if (d >= 0xdc00 && d <= 0xdfff) { n -= 1; i += 1 }
    }
  }
  return n
}
// Swift `String.dropFirst(n)` 按字符丢头，不能把代理对切成一半。
const dropHead = (s, n) => {
  let i = 0
  let dropped = 0
  while (i < s.length && dropped < n) {
    const c = s.charCodeAt(i)
    i += (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) ? 2 : 1
    dropped += 1
  }
  return s.slice(i)
}

// 与 AlpineSession.swift 的 AlpineDelivery.push / take / trimLocked 逐行等价。
class Delivery {
  constructor(limit) {
    this.limit = limit
    this.segments = []
    this.scheduled = false
    this.chars = 0
    this.drains = 0
    this.maxChars = 0
  }
  push(text, ticket, trace) {
    if (!text) return false
    const last = this.segments[this.segments.length - 1]
    if (last && last.ticket === ticket && last.trace === trace) last.text += text
    else this.segments.push({ ticket, trace, text })
    this.chars += charLen(text) // Swift String.count 是字符数
    this.trimLocked()
    const schedule = !this.scheduled && this.segments.length > 0
    if (schedule) this.scheduled = true
    this.maxChars = Math.max(this.maxChars, this.chars)
    return schedule // true 表示「排了一个 main.async drain」
  }
  take() {
    const batch = this.segments
    this.segments = []
    this.chars = 0
    this.scheduled = false
    this.drains += 1
    return batch
  }
  trimLocked() {
    while (this.chars > this.limit && this.segments.length) {
      const overflow = this.chars - this.limit
      const head = charLen(this.segments[0].text)
      if (head <= overflow) {
        this.chars -= head
        this.segments.shift()
      } else {
        this.segments[0].text = dropHead(this.segments[0].text, overflow)
        this.chars -= overflow
      }
    }
  }
}

// 随机数生成器（固定种子，结果可复现）
function rng(seed) {
  let a = seed >>> 0
  return () => {
    a = (a + 0x6d2b79f5) >>> 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

// 主队列：FIFO 的闭包队列。drain 一次 = 弹出一个。
function makeMain(delivery) {
  const queue = []
  return {
    queue,
    post(fn) { queue.push(fn) },
    runOne() { const fn = queue.pop(); if (fn) fn() },
    drainAll() { while (queue.length) queue.pop()() },
    get pending() { return queue.length },
  }
}

test('随机调度下：没有任何一个字节被丢在缓冲里、顺序不变、排队 drain 数始终 ≤ 1', () => {
  const alphabet = ['a', 'b', 'c', '中', '文', '🙂', 'é', '\n', ' ']
  const rand = rng(20261226)
  for (let round = 0; round < 16; round++) {
    const cap = 64 + Math.floor(rand() * 400)
    const d = new Delivery(cap)
    const main = makeMain(d)
    let produced = ''
    let delivered = ''
    let maxQueued = 0
    for (let step = 0; step < 220; step++) {
      if (rand() < 0.65) {
        // worker：push 一段输出
        let chunk = ''
        const n = 1 + Math.floor(rand() * 30)
        for (let i = 0; i < n; i++) chunk += alphabet[Math.floor(rand() * alphabet.length)]
        produced += chunk
        if (d.push(chunk, 7, 'owner:call')) main.post(() => { for (const s of d.take()) delivered += s.text })
        maxQueued = Math.max(maxQueued, main.pending)
        assert.ok(main.pending <= 1, `round ${round}: 同时排队的 drain 不允许超过 1 个`)
      } else {
        // 主线程：消化一个排队任务（可能慢，也可能快）
        main.runOne()
      }
      assert.ok(d.chars <= cap, `round ${round}: 待交付 ${d.chars} 不许超过上限 ${cap}`)
    }
    main.drainAll()
    assert.equal(main.pending, 0)
    assert.equal(d.segments.length, 0, `round ${round}: 结束时缓冲必须被取空（尾部不丢）`)
    const chars = Array.from(produced)
    if (chars.length <= cap) {
      assert.equal(delivered, produced, `round ${round}: 未触及上限时一个字都不能丢`)
    } else {
      // 触及上限：交付内容是原文的保序子序列，且结尾必须与原文结尾一致
      let i = 0
      for (const ch of delivered) {
        while (i < chars.length && chars[i] !== ch) i++
        assert.ok(i < chars.length, `round ${round}: 交付内容必须是原文的保序子序列`)
        i++
      }
      assert.ok(delivered.endsWith(chars[chars.length - 1]), `round ${round}: 末尾字符必须交付`)
      assert.ok(Array.from(delivered).length <= chars.length)
    }
    assert.ok(maxQueued <= 1)
  }
})

test('高吞吐输出：主线程慢时 drain 次数远小于 flush 次数（不再每 32KB 一次重绘）', () => {
  // 一次 512 KiB 输出、每次 flush 1 KiB（旧实现：512 次主线程追加 + 512 次重绘）
  const flushBytes = 1024
  const total = 512 * 1024
  const deliveries = Math.ceil(total / flushBytes)
  const d = new Delivery(4096) // 缩小参数只是为了在 iSH 里跑得快；比例与线上一致
  const main = makeMain(d)
  let appends = 0
  let handedChars = 0
  let pushed = 0
  const chunk = 'x'.repeat(flushBytes)
  const frames = Math.ceil(deliveries / 12) + 4
  // 主线程每「一帧」只能消化一个任务（≈ 16ms），worker 每帧推 12 次 flush（≈ 高吞吐）
  for (let frame = 0; frame < frames; frame++) {
    for (let k = 0; k < 12 && pushed < deliveries; k++) {
      if (d.push(chunk, 1, null)) {
        main.post(() => { for (const s of d.take()) { handedChars += s.text.length; appends += 1 } })
      }
      pushed += 1
    }
    main.runOne()
  }
  main.drainAll()
  assert.equal(pushed, deliveries)
  // 旧实现：每个 flush 一个主线程追加（≈ deliveries 次转录拼接 + 重排）。新实现：一帧最多追加一次。
  assert.ok(appends <= frames, `主线程追加次数 ${appends} 应 ≤ 帧数 ${frames}`)
  assert.ok(appends < deliveries / 4, `主线程追加次数 ${appends} 必须远小于 flush 次数 ${deliveries}`)
  assert.ok(handedChars > 0)
  assert.ok(handedChars <= total, '交付出去的字节不会比产出的多')
  assert.ok(d.chars <= 4096, '待交付量始终有界')
})

test('多 job / 多 trace 混合时顺序与分组都不串', () => {
  const d = new Delivery(100_000)
  const main = makeMain(d)
  const seen = []
  const schedule = () => main.post(() => { for (const s of d.take()) seen.push([s.ticket, s.trace, s.text]) })
  if (d.push('A1', 1, 'o:1')) schedule()
  if (d.push('A2', 1, 'o:1')) schedule()      // 同 ticket+trace → 合并
  if (d.push('B1', 2, 'o:2')) schedule()      // 新 job → 另起一段
  if (d.push('B2', 2, 'o:2')) schedule()      // 与 B1 合并
  if (d.push('C', 3, null)) schedule()        // 无 trace 也必须保留
  assert.equal(main.pending, 1, '连续 push 也只有一个排队的 drain')
  main.drainAll()
  assert.deepEqual(seen, [[1, 'o:1', 'A1A2'], [2, 'o:2', 'B1B2'], [3, null, 'C']])
})

// MARK: - 5) 短命令延迟：根文件系统路径缓存仍然带存在性检查与失效路径

test('prepare 结果可复用，但命中前检查目录、失败即失效、交换目录仍每次重新解析', () => {
  const cache = between(alpine, 'private final class AlpineRootCache', '/// 主线程交付合并器')
  assert.match(cache, /static let shared = AlpineRootCache\(\)/)
  assert.match(cache, /if let known, AlpineRootCache\.isDirectory\(known\) \{ return known \}/)
  assert.match(cache, /let url = try AlpineRoot\.prepare\(\)\s*\n\s*lock\.lock\(\); cached = url; lock\.unlock\(\)/)
  assert.match(cache, /func invalidate\(\) \{ lock\.lock\(\); cached = nil; lock\.unlock\(\) \}/)
  assert.match(cache, /fileExists\(atPath: url\.path, isDirectory: &isDirectory\) && isDirectory\.boolValue/)
  assert.doesNotMatch(cache, /removeItem|createDirectory|write\(/, '缓存只做读检查，不写任何文件')

  const run = between(alpine, 'func run(_ command: String', 'let (rawCode,output,ok) = result')
  assert.match(run, /let dir = try AlpineRootCache\.shared\.path\(\)/)
  // 安全相关的路径解析每次都要重新做（含符号链接检查），不能被缓存
  assert.match(run, /guard let exchange = ToolPath\("work\/Alpine"\)\.url else \{ throw CocoaError\(\.fileWriteInvalidFileName\) \}/)
  assert.match(run, /try FileManager\.default\.createDirectory\(at:exchange,withIntermediateDirectories:true\)/)
  assert.ok(!run.includes('AlpineRootCache.shared.path().path'), '缓存的只能是 AlpineRoot 的返回值')
  // 挂载失败立刻失效，避免缓存指向被清理/换掉的目录
  assert.match(run, /guard boot == 0 else \{[\s\S]{0,400}AlpineRootCache\.shared\.invalidate\(\)/)
  assert.ok(run.indexOf('AlpineRootCache.shared.invalidate()') > run.indexOf('let boot = lumo_linux_boot('))
  // 仍然先 boot 再自检，自检通过才 verified
  assert.ok(run.indexOf('lumo_linux_boot(') < run.indexOf('if needsTest {'), 'boot 必须排在自检之前')
})

test('引擎不可复用时给出可执行提示（不改语义，仍然报错并清 verified）', () => {
  const run = between(alpine, 'func run(_ command: String', 'let (rawCode,output,ok) = result')
  assert.match(run, /let hint = \(boot == -EIO && !needsTest\) \? "（引擎上一次异常结束后不可复用，重启 App 再试）" : ""/)
  assert.match(run, /continuation\.resume\(returning:\(boot,"挂载或初始化失败：\\\(boot\)" \+ hint,false\)\); return/)
  assert.match(alpine, /if !ok \|\| code == -EIO \{ verified = false \}/)
})

// MARK: - 6) 取消/超时不再被误判成会话损坏

test('取消导致的 -EIO 归类为「已中断」，不再清 verified 也不触发重跑自检', () => {
  const tail = between(alpine, 'let (rawCode,output,ok) = result', 'let note: String')
  assert.match(tail, /let code: Int32 = \(ok && rawCode == -EIO && Task\.isCancelled\) \? -ECANCELED : rawCode/)
  assert.ok(!/if code == -EIO \{ verified = false \}/.test(tail.replace('if !ok || code == -EIO { verified = false }', '')), '只有真失败或真 -EIO 才清 verified')
  assert.match(alpine, /case -ECANCELED: note = "已中断"/)
  // 取消通道原样保留：原子取消 + onCancel 直接调 bridge
  assert.match(alpine, /func stop\(\) \{\s*guard busy else \{ return \}\s*status = "正在停止…"; lumo_linux_cancel\(next\)/)
  assert.match(alpine, /onCancel:\{ lumo_linux_cancel\(id\) \}/)
  assert.match(alpine, /guard !Task\.isCancelled else \{ return "error: 已取消" \}/)
})

// MARK: - 7) 安全 / 隔离 / 语义：一条都没有放宽

test('前台单会话、命令与写入上限、重定向与工作目录约束都保持不变', () => {
  assert.match(alpine, /guard !busy else \{ return "error: 实验终端已有前台会话，请先结束它" \}/)
  assert.match(alpine, /guard !command\.isEmpty, command\.utf8\.count <= 32000, !command\.utf8\.contains\(0\) else \{ return "error: 命令为空、过长或含无效字符" \}/)
  assert.match(alpine, /guard data\.count <= 4096 else \{ return false \}/)
  assert.match(alpine, /guard interactive && busy else \{ return false \}/)
  assert.match(alpine, /worker\.async \{\s*let n = data\.withUnsafeBufferPointer/)
  assert.match(alpine, /return lumo_linux_write\(id, base, buffer\.count\)/)
  // 每条命令仍然先 cd /work，失败就退出（不让命令跑在别的目录）
  assert.match(alpine, /lumo_linux_run\(id,"cd \/work \|\| exit 125\\n" \+ command,wantsInput \? 1 : 0,UInt32\(max\(1,min\(timeout,3600\)\)\)\)/)
  // 视图层的权限门禁仍然是 permission == 2，这一轮没碰
  assert.match(terminal, /guard permission == 2/)
  // 没有新增任何权限字符串
  for (const banned of [/NS[A-Za-z]+UsageDescription/, /Info\.plist/, /plistbuddy/i]) {
    assert.doesNotMatch(alpine, banned)
  }
  // 自检仍然真的去跑 guest 命令并核对结果，不是假装通过
  assert.match(alpine, /test -x \/bin\/busybox; test -x \/sbin\/apk; test -d \/work; uname -m; cat \/etc\/alpine-release; printf 'LUMO_PIPE' \| tr A-Z a-z/)
  assert.match(alpine, /guard code == 0, test\.text\.contains\("aarch64"\), test\.text\.contains\("3\.21\."\), test\.text\.contains\("lumo_pipe"\) else \{/)
  // 没有任何 sleep / 忙等 / 假异步
  assert.doesNotMatch(alpine, /Thread\.sleep|usleep|Task\.sleep|模拟回答|mock\s*response|fake[_-]?output/i)
  assert.doesNotMatch(alpine, /benchmark|fps\b|throughput\s*=|tokensPerSecond/i)
})

test('workers 队列与主线程边界没有变化：所有阻塞调用仍在 worker 上', () => {
  assert.match(alpine, /private let worker = DispatchQueue\(label:"lumo\.ish\.worker",qos:\.userInitiated\)/)
  const run = between(alpine, 'func run(_ command: String', 'let (rawCode,output,ok) = result')
  const workerAt = run.indexOf('worker.async {')
  for (const call of ['AlpineRootCache.shared.path()', 'lumo_linux_boot(', 'lumo_linux_run(']) {
    const at = run.indexOf(call)
    assert.ok(at > workerAt, `${call} 必须在 worker 队列上调用`)
  }
  // 主线程上只做状态与字符串更新
  const mainBlock = between(alpine, 'DispatchQueue.main.async {\n                            let s = AlpineSession.shared', '}\n                        let capture')
  assert.doesNotMatch(mainBlock, /FileManager|lumo_linux_|AlpineRoot/)
  // 结果字符串仍在 worker 上解码好再回主线程
  assert.match(alpine, /capture\.flush\(final:true\)/)
  assert.match(alpine, /let text = capture\.text\s*\n\s*DispatchQueue\.main\.async \{ continuation\.resume\(returning:\(code,text,true\)\) \}/)
  assert.ok(!alpine.includes('returning:(code,capture.text'))
})

test('受影响的文件仍然在预期位置，且没有新增工程文件依赖', () => {
  for (const rel of [
    'MinisKit/Core/AlpineSession.swift',
    'MinisKit/Alpine/LumoLinux.c',
    'MinisKit/Alpine/LumoLinux.h',
    'MinisKit/Views/AlpineTerminalView.swift',
    'Tests/Alpine/ish-ai-performance.test.mjs',
  ]) {
    assert.ok(existsSync(join(root, rel)), `${rel} 应存在`)
  }
})
