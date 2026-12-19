// Python 持续会话运行时（Resources/pyodide/session.js）的测试。
// 两部分：
//   1. JS 协议：用假的 Pyodide 驱动 createSession，验证实时输出节流、result 约定、
//      输入桥（window.prompt 前缀 / null → EOF）、错误路径、syncFiles。
//   2. Python 输入桥（PY_SHIM）：用本机 python3 真跑一遍，验证 input()/sys.stdin
//      逐行读取、多次输入、EOF、重复安装。
//
// 运行：node --test Tests/Python/*.test.mjs

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import vm from 'node:vm'

const here = dirname(fileURLToPath(import.meta.url))
const sessionJS = join(here, '..', '..', 'MinisKit', 'Resources', 'pyodide', 'session.js')
const src = readFileSync(sessionJS, 'utf8')
vm.runInThisContext(src, { filename: sessionJS })
const F = globalThis.LumoSessionFactory
assert.ok(F && typeof F.createSession === 'function', 'session.js 应导出 LumoSessionFactory')

/** 假 Pyodide：只实现 session.js 用到的那几个接口 */
function makeFakePy(behavior) {
  const seen = {
    scripts: [],
    globals: {},
    modules: {},
    stdout: null,
    stderr: null,
    fs: {},
    mkdir: [],
  }
  const py = {
    setStdout(o) { seen.stdout = o.batched },
    setStderr(o) { seen.stderr = o.batched },
    registerJsModule(name, obj) { seen.modules[name] = obj },
    globals: { set(k, v) { seen.globals[k] = v } },
    FS: {
      mkdir(p) { seen.mkdir.push(p) },
      writeFile(p, c) { seen.fs[p] = c },
    },
    runPythonAsync(code) {
      seen.scripts.push(code)
      if (code === F.PY_SHIM || code === F.SETUP || code === F.FLUSH_PY || code.trim() === '_lumo_install()') {
        return Promise.resolve(undefined)
      }
      return Promise.resolve(behavior(code, seen))
    },
  }
  return { py, seen }
}

function makeHarness(opts = {}) {
  const messages = []
  const prompts = []
  let t = 0
  let fake = null
  const session = F.createSession({
    post: (m) => messages.push(m),
    prompt: (marked) => {
      prompts.push(marked)
      const next = opts.replies && opts.replies.length ? opts.replies.shift() : null
      return next
    },
    loadPyodide: async () => fake.py,
    now: () => t,
    ...(opts.sessionOpts || {}),
  })
  return {
    session,
    messages,
    prompts,
    advance: (ms) => { t += ms },
    setFake: (f) => { fake = f },
    outputs: () => messages.filter((m) => m.type === 'output').map((m) => m.text).join(''),
    results: () => messages.filter((m) => m.type === 'result'),
  }
}

test('boot：ready 之前不能 run；boot 成功后装好 stdout 与 lumo_session 模块', async () => {
  const fake = makeFakePy(() => undefined)
  const h = makeHarness()
  h.setFake(fake)

  await h.session.run(1, 'print(1)', '[]')
  assert.equal(h.results().length, 1)
  assert.equal(h.results()[0].status, 'error')
  assert.match(h.results()[0].text, /未就绪/)

  const ok = await h.session.boot()
  assert.equal(ok, true)
  assert.equal(h.session.isReady(), true)
  assert.ok(h.messages.some((m) => m.type === 'stage'))
  assert.equal(h.messages.at(-1).type, 'ready')
  assert.ok(fake.seen.stdout, '应设置 batched stdout')
  assert.ok(fake.seen.stderr, '应设置 batched stderr')
  assert.equal(typeof fake.seen.modules.lumo_session.prompt, 'function')
  assert.ok(fake.seen.scripts.includes(F.PY_SHIM), '应执行输入桥 shim')
})

test('boot 失败：post error，state=failed，不会假报 ready', async () => {
  const messages = []
  const session = F.createSession({
    post: (m) => messages.push(m),
    prompt: () => null,
    loadPyodide: async () => { throw new Error('wasm 404') },
  })
  assert.equal(await session.boot(), false)
  assert.equal(session.stateOf(), 'failed')
  const err = messages.find((m) => m.type === 'error')
  assert.ok(err, '应发 error 消息')
  assert.match(err.text, /wasm 404/)
  assert.ok(!messages.some((m) => m.type === 'ready'))
  await session.run(1, 'print(1)', '[]')
  assert.match(messages.at(-1).text, /未就绪/)
})

test('实时输出：运行中就能收到 output；每行带换行；result 里只带最后一个表达式的值', async () => {
  let sawOutputDuringRun = false
  const fake = makeFakePy((code, seen) => {
    // 模拟 print()：batched 回调给的是「不含换行的一行」
    for (let i = 0; i < 3; i++) seen.stdout('第 ' + i + ' 行')
    // 关键断言：Python 还没跑完（runPythonAsync 还没 resolve），output 已经 post 出去了
    sawOutputDuringRun = true
    return '42'
  })
  const h = makeHarness()
  h.setFake(fake)
  await h.session.boot()
  await h.session.run(7, 'print(...)', '["a","b"]')

  const outs = h.messages.filter((m) => m.type === 'output')
  assert.equal(sawOutputDuringRun, true)
  assert.equal(h.outputs(), '第 0 行\n第 1 行\n第 2 行\n')
  assert.deepEqual(h.messages.find((m) => m.type === 'started'), { type: 'started', id: 7 })
  assert.deepEqual(h.results()[0], { type: 'result', id: 7, text: '42', status: 'ok' })
  assert.deepEqual(fake.seen.globals.__lumo_argv, ['a', 'b'])
  assert.ok(fake.seen.scripts.includes(F.FLUSH_PY), '结束前应 flush 掉 Python 侧缓冲里的残行')
})

test('stderr 也进同一条输出流；异常带完整 traceback 并标 status=error', async () => {
  const fake = makeFakePy((code, seen) => {
    if (code !== '1/0') return undefined
    seen.stdout('先出一行')
    seen.stderr('警告：这是 stderr')
    const e = new Error('Traceback (most recent call last):\n  File "<exec>", line 1\nZeroDivisionError: division by zero')
    e.type = 'ZeroDivisionError'
    throw e
  })
  const h = makeHarness()
  h.setFake(fake)
  await h.session.boot()
  await h.session.run(3, '1/0', '[]')

  const out = h.outputs()
  assert.match(out, /先出一行/)
  assert.match(out, /警告：这是 stderr/)
  assert.match(out, /ZeroDivisionError/)
  const r = h.results()[0]
  assert.equal(r.status, 'error')
  assert.equal(r.text, '')
  assert.equal(h.session.isBusy(), false, '出错后也要把 busy 放开')
  await h.session.run(4, 'print(1)', '[]')
  assert.equal(h.results()[1].status, 'ok')
})

test('节流：行数少时先攒着、跑完一次 flush；量大时边跑边按 4KB 分出多条消息', async () => {
  // 1) 小输出 + 时间不前进 → 运行中不刷屏，结束时一次性 flush
  const small = makeFakePy((code, seen) => { seen.stdout('a'); seen.stdout('b') })
  const h1 = makeHarness()
  h1.setFake(small)
  await h1.session.boot()
  const before = h1.messages.length
  await h1.session.run(1, 'x', '[]')
  const outMsgs = h1.messages.slice(before).filter((m) => m.type === 'output')
  assert.equal(outMsgs.length, 1)
  assert.equal(outMsgs[0].text, 'a\nb\n')

  // 2) 大输出 → 每攒够 FLUSH_CHARS 发一条，单条不超过 MAX_MESSAGE
  const big = makeFakePy((code, seen) => {
    for (let i = 0; i < 600; i++) seen.stdout('x'.repeat(40))
  })
  const h2 = makeHarness()
  h2.setFake(big)
  await h2.session.boot()
  await h2.session.run(2, 'y', '[]')
  const chunks = h2.messages.filter((m) => m.type === 'output').map((m) => m.text)
  assert.ok(chunks.length > 1, '大量输出应分成多条消息，而不是一条巨型消息')
  for (const c of chunks) assert.ok(c.length <= F.MAX_MESSAGE + 1, '单条消息应有上限')
  assert.equal(chunks.join(''), 'x'.repeat(40).concat('\n').repeat(600))

  // 3) 时间前进也触发 flush（长时间不换行的输出也能尽快出来）
  let clockNow = 0
  const msgs = []
  const s = F.createSession({
    post: (m) => msgs.push(m),
    prompt: () => null,
    now: () => clockNow,
    loadPyodide: async () => makeFakePy((code, seen) => {
      seen.stdout('A')          // 攒着（还没到 4KB，时间也没动）
      clockNow += 500
      seen.stdout('B')          // 距上次 flush 已超过 50ms → A、B 一起发出去
      seen.stdout('C')          // 又攒住，等 run 结束 flush
    }).py,
  })
  await s.boot()
  await s.run(9, 'z', '[]')
  const texts = msgs.filter((m) => m.type === 'output').map((m) => m.text)
  assert.deepEqual(texts, ['A\nB\n', 'C\n'])
})

test('输入桥：带前缀的 window.prompt 请求；返回值原样回给 Python；null 代表 EOF', async () => {
  let got = null
  let eof = null
  const fake = makeFakePy((code, seen) => {
    got = [
      seen.modules.lumo_session.prompt('姓名：'),
      seen.modules.lumo_session.prompt(''),
      seen.modules.lumo_session.prompt('第三行'),
    ]
    eof = seen.modules.lumo_session.prompt('EOF 了吗')
    return undefined
  })
  const h = makeHarness({ replies: ['小明', '第二行', '第三行', null] })
  h.setFake(fake)
  await h.session.boot()
  await h.session.run(1, 'input()', '[]')

  assert.deepEqual(got, ['小明', '第二行', '第三行'])
  assert.equal(eof, null)
  assert.deepEqual(h.prompts, [
    F.INPUT_MARK + '姓名：',
    F.INPUT_MARK + '',
    F.INPUT_MARK + '第三行',
    F.INPUT_MARK + 'EOF 了吗',
  ])
})

test('同一时刻只允许一个 run；busy 时第二个 run 立刻报错而不是排队', async () => {
  let release = null
  const fake = makeFakePy(() => new Promise((r) => { release = () => r('done') }))
  const h = makeHarness()
  h.setFake(fake)
  await h.session.boot()

  const first = h.session.run(1, '长时间脚本', '[]')
  await new Promise((r) => setTimeout(r, 0))
  assert.equal(h.session.isBusy(), true)
  await h.session.run(2, '另一个', '[]')
  const busyResult = h.results().find((m) => m.id === 2)
  assert.ok(busyResult)
  assert.match(busyResult.text, /还在运行/)
  assert.equal(busyResult.status, 'error')

  release()
  await first
  assert.equal(h.session.isBusy(), false)
  assert.equal(h.results().find((m) => m.id === 1).status, 'ok')
})

test('连续两次 run：解释器复用，每次都重装输入桥；每次前导脚本都会带上新 argv', async () => {
  const fake = makeFakePy(() => undefined)
  const h = makeHarness()
  h.setFake(fake)
  await h.session.boot()
  const bootCount = fake.seen.scripts.filter((c) => c === F.PY_SHIM).length
  await h.session.run(1, 'a = 1', '["x"]')
  await h.session.run(2, 'print(a)', '["y"]')
  assert.equal(fake.seen.scripts.filter((c) => c === F.PY_SHIM).length, bootCount, 'boot 后不应重复 loadPyodide/shim')
  assert.ok(fake.seen.scripts.includes(F.SETUP), '每次 run 前应重置 sys.argv')
  assert.deepEqual(fake.seen.globals.__lumo_argv, ['y'], 'argv 应被新一轮覆盖')
})

test('syncFiles：写进 /work，只接受 text 内容，脏 JSON 不炸', async () => {
  const fake = makeFakePy(() => undefined)
  const h = makeHarness()
  h.setFake(fake)
  await h.session.boot()
  assert.equal(h.session.syncFiles(JSON.stringify([{ name: 'calculator.py', content: 'x=1' }, { name: '' }])), 'ok:2')
  assert.equal(fake.seen.fs['/work/calculator.py'], 'x=1')
  assert.deepEqual(fake.seen.mkdir, ['/work'])
  assert.match(h.session.syncFiles('{oops'), /^err:/)
  assert.equal(h.session.syncFiles(''), 'ok:0')
})

test('opts：name 写进 /work 并替换 traceback 的 <exec>；echo=false 时不返回最后表达式', async () => {
  const fake = makeFakePy((code, seen) => {
    if (code === 'boom') {
      const e = new Error('Traceback (most recent call last):\n  File "<exec>", line 2\nValueError: 坏了')
      e.type = 'ValueError'
      throw e
    }
    return '7'
  })
  const h = makeHarness()
  h.setFake(fake)
  await h.session.boot()

  await h.session.run(1, 'print(1)\n', '[]', JSON.stringify({ name: 'hello.py', echo: false }))
  assert.equal(fake.seen.fs['/work/hello.py'], 'print(1)\n', '源码应写进 /work/<脚本名>')
  assert.equal(h.results()[0].text, '', 'echo=false 时不要把最后一个表达式当结果')

  await h.session.run(2, 'boom', '[]', JSON.stringify({ name: 'bad.py' }))
  const r = h.results()[1]
  assert.equal(r.status, 'error')
  assert.match(h.outputs(), /File "bad\.py", line 2/, 'traceback 应显示真实脚本名')
  assert.ok(!h.outputs().includes('<exec>'))

  // 缺省：名字含非法字符时不写文件，REPL（<repl>）也不写
  await h.session.run(3, 'x', '[]', JSON.stringify({ name: '<repl>', echo: true }))
  assert.equal(h.results()[2].text, '7', 'echo=true（REPL）要回最后表达式的值')
  assert.ok(!Object.keys(fake.seen.fs).some((k) => k.includes('repl')))
})

test('PY_SHIM：真 CPython 跑 input()/sys.stdin（逐行、多次、EOF、重复安装）', () => {
  const dir = mkdtempSync(join(tmpdir(), 'lumo-py-'))
  try {
    // 假 lumo_session：从 replies 里按顺序回值，记录 prompt 文案
    writeFileSync(join(dir, 'lumo_session.py'), [
      'replies = []',
      'seen = []',
      'def prompt(text=""):',
      '    seen.append(str(text))',
      '    if not replies:',
      '        return None',
      '    return replies.pop(0)',
      '',
    ].join('\n'))
    writeFileSync(join(dir, 'shim.py'), F.PY_SHIM + '\n')

    writeFileSync(join(dir, 'check.py'), [
      'import io, sys, lumo_session',
      'ns = {"__name__": "__main__"}',
      'exec(compile(open("shim.py", encoding="utf-8").read(), "shim.py", "exec"), ns)',
      'import builtins',
      '',
      'buf = io.StringIO()',
      'old = sys.stdout',
      'sys.stdout = buf',
      'lumo_session.replies.extend(["alice", "1+1", "第三行"])',
      'a = input("姓名：")',
      'b = input()',
      'c = input("请输入：")',
      'sys.stdout = old',
      'assert a == "alice", a',
      'assert b == "1+1", b',
      'assert c == "第三行", c',
      'assert buf.getvalue() == "姓名：请输入：", repr(buf.getvalue())',
      'assert lumo_session.seen == ["姓名：", "", "请输入："], lumo_session.seen',
      '',
      '# sys.stdin 逐行读（带换行），读完返回空串',
      'lumo_session.replies.extend(["l1", "", "l3"])',
      'assert sys.stdin.readline() == "l1\\n"',
      'assert sys.stdin.readline() == "\\n"',
      'assert sys.stdin.readline() == "l3\\n"',
      'assert sys.stdin.readline() == ""',
      'assert sys.stdin.readlines() == []',
      'assert sys.stdin.read() == ""',
      '',
      '# EOF → input() 抛 EOFError，而不是死循环',
      'try:',
      '    input("x")',
      '    raise AssertionError("应该抛 EOFError")',
      'except EOFError:',
      '    pass',
      '',
      '# for line in sys.stdin 可迭代',
      'lumo_session.replies.extend(["p", "q"])',
      'lines = []',
      'for line in sys.stdin:',
      '    lines.append(line)',
      'assert lines == ["p\\n", "q\\n"], lines',
      '',
      '# read(n) 截断，read() 读到底',
      'lumo_session.replies.extend(["abcdef", "gh"])',
      'assert sys.stdin.read(3) == "abc"',
      'assert sys.stdin.read() == "def\\ngh\\n"',
      '',
      '# 用户代码覆盖过 input 之后，_lumo_install() 能装回来',
      'builtins.input = lambda *a: "被覆盖"',
      'ns["_lumo_install"]()',
      'lumo_session.replies.extend(["还给我"])',
      'assert input("again") == "还给我"',
      'assert lumo_session.seen[-1] == "again"',
      'print("PY_SHIM_OK")',
      '',
    ].join('\n'))

    const r = spawnSync('python3', ['check.py'], { cwd: dir, encoding: 'utf8' })
    const detail = `stdout=${r.stdout}\nstderr=${r.stderr}`
    assert.equal(r.status, 0, 'PY_SHIM 行为不符合预期：\n' + detail)
    assert.match(r.stdout, /PY_SHIM_OK/, detail)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
