// Lumo 常驻 Node 宿主（NodeMobile 里唯一的 node_start 入口）。
//
// 一次 node_start 同时承载：
//   1) 用户脚本 Documents/node/main.js（原来 NodeRunner 的行为，CommonJS，用 vm 跑，脚本里的
//      process.exit 只会结束这次运行，不会杀掉宿主进程）；
//   2) DSH 插件宿主（Documents/dsh/dsh-host.mjs），由 Swift 通过 HTTP 控制按需启动 / 刷新 / 调用；
//   3) 本地控制通道：127.0.0.1 随机端口 + 随机 token，写在 Documents/node/ipc.json。
//
// 用法（由 NodeRunner 组装 argv）：node lumo-bootstrap.mjs <nodeDir> <dshRoot>

import { appendFileSync, existsSync, mkdirSync, readFileSync, statSync, writeFileSync, renameSync, truncateSync } from 'node:fs'
import { join } from 'node:path'
import { createServer } from 'node:http'
import { randomBytes } from 'node:crypto'
import vm from 'node:vm'
import { createRequire } from 'node:module'
import { pathToFileURL } from 'node:url'

const nodeDir = process.argv[2] || process.cwd()
const dshRoot = process.argv[3] || join(nodeDir, '..', 'dsh')
const logFile = join(nodeDir, 'node-log.txt')
const outFile = join(nodeDir, 'node-output.txt')
const mainFile = join(nodeDir, 'main.js')
const ipcFile = join(nodeDir, 'ipc.json')
const MAX_LOG_BYTES = 256 * 1024

mkdirSync(nodeDir, { recursive: true })
mkdirSync(dshRoot, { recursive: true })

let logBuffer = []

function flushLog() {
  if (logBuffer.length === 0) return
  const text = logBuffer.join('')
  logBuffer = []
  try {
    if (existsSync(logFile)) {
      const size = statSync(logFile).size
      if (size > MAX_LOG_BYTES) truncateSync(logFile, 0)
    }
    appendFileSync(logFile, text)
  } catch {}
}

function log(message) {
  const line = `[lumo-node] ${new Date().toISOString()} ${message}\n`
  logBuffer.push(line)
  if (logBuffer.length > 40) flushLog()
}

function stamp() {
  return new Date().toISOString()
}

function formatArg(a) {
  if (typeof a === 'string') return a
  if (a instanceof Error) return a.stack || a.message
  try {
    const s = JSON.stringify(a)
    return s === undefined ? String(a) : s
  } catch {
    return String(a)
  }
}

// 把 JS 侧的 console / stdout / stderr 收进日志文件，Swift 侧只读这一个文件。
// 只包 stdout/stderr：console.* 最终也走这两个口，包一次就够，不会重复。
const realStdoutWrite = process.stdout.write.bind(process.stdout)
const realStderrWrite = process.stderr.write.bind(process.stderr)
function captureWrite(chunk) {
  try {
    logBuffer.push(typeof chunk === 'string' ? chunk : String(chunk))
    if (logBuffer.length > 40) flushLog()
  } catch {}
}
process.stdout.write = function (chunk, encoding, cb) {
  captureWrite(chunk)
  return realStdoutWrite(chunk, encoding, cb)
}
process.stderr.write = function (chunk, encoding, cb) {
  captureWrite(chunk)
  return realStderrWrite(chunk, encoding, cb)
}

// 宿主进程自己不能因为没人接住的异常退出：记日志，继续服务。
process.on('uncaughtException', (err) => {
  log('未捕获异常（宿主继续运行）：' + formatArg(err))
  flushLog()
})
process.on('unhandledRejection', (reason) => {
  log('未处理的 Promise 拒绝（宿主继续运行）：' + formatArg(reason))
  flushLog()
})
process.on('exit', (code) => {
  log(`进程退出 code=${code}`)
  flushLog()
})

// MARK: - 用户脚本 main.js

let mainState = { state: 'idle', ok: null, error: '', at: 0, output: '' }

class MainExit extends Error {
  constructor(code) {
    super(`main.js 调用了 process.exit(${code})`)
    this.name = 'MainExit'
    this.code = code
  }
}

function writeMainStatus(patch) {
  mainState = { ...mainState, ...patch, at: Date.now() }
  try { writeFileSync(outFile, mainState.output || '') } catch {}
  try {
    writeFileSync(join(nodeDir, 'main-status.json'), JSON.stringify({
      state: mainState.state,
      ok: mainState.ok,
      error: mainState.error,
      at: mainState.at,
    }, null, 1))
  } catch {}
}

function runMain() {
  if (!existsSync(mainFile)) {
    writeMainStatus({ state: 'missing', ok: null, error: 'Documents/node/main.js 不存在', output: '' })
    log('main.js 不存在，跳过')
    return { ok: false, state: 'missing', error: 'main.js 不存在' }
  }

  const lines = []
  const capture = (level) => (...args) => {
    lines.push(args.map(formatArg).join(' '))
    console[level](...args)
  }
  const scopedConsole = {
    log: capture('log'), info: capture('info'), warn: capture('warn'),
    error: capture('error'), debug: capture('debug'),
  }

  // 用户脚本拿到的 process：exit 变成抛出，其它照旧（脚本自己的 process.exit 不该杀宿主）。
  const sandboxProcess = new Proxy(process, {
    get(target, key, receiver) {
      if (key === 'exit') {
        return (code) => { throw new MainExit(code === undefined ? 0 : code) }
      }
      if (key === 'argv') return ['node', mainFile, ...process.argv.slice(4)]
      const value = Reflect.get(target, key, target)
      return typeof value === 'function' ? value.bind(target) : value
    },
    set(target, key, value) {
      try { target[key] = value } catch {}
      return true
    },
  })

  const code = readFileSync(mainFile, 'utf8')
  const module = { exports: {}, filename: mainFile, id: mainFile, loaded: false }
  let requireFn
  try {
    requireFn = createRequire(mainFile)
  } catch (e) {
    writeMainStatus({ state: 'failed', ok: false, error: '无法创建 require：' + formatArg(e), output: '' })
    return { ok: false, state: 'failed', error: formatArg(e) }
  }

  writeMainStatus({ state: 'running', ok: null, error: '', output: lines.join('\n') })

  const finish = (ok, error) => {
    const output = lines.join('\n')
    writeMainStatus({ state: ok ? 'done' : 'failed', ok, error: error || '', output })
    return { ok, state: ok ? 'done' : 'failed', error: error || '', output }
  }

  try {
    const fn = vm.compileFunction(
      code,
      ['exports', 'require', 'module', '__filename', '__dirname', 'process', 'console', 'Buffer'],
      { filename: mainFile }
    )
    const returned = fn.call(module.exports, module.exports, requireFn, module, mainFile, nodeDir, sandboxProcess, scopedConsole, Buffer)
    module.loaded = true

    if (returned && typeof returned.then === 'function') {
      return returned.then(
        () => finish(true, ''),
        (e) => {
          if (e instanceof MainExit) return finish(true, `main.js 调用了 process.exit(${e.code})（已拦住，宿主继续运行）`)
          const msg = formatArg(e)
          log('main.js 异步失败：' + msg)
          return finish(false, msg)
        }
      )
    }
    const exported = module.exports && Object.keys(module.exports).length > 0
      ? '\n[exports] ' + JSON.stringify(module.exports, (k, v) => (typeof v === 'function' ? '[Function]' : v))
      : ''
    if (exported) lines.push(exported)
    return finish(true, '')
  } catch (e) {
    if (e instanceof MainExit) {
      return finish(true, `main.js 调用了 process.exit(${e.code})（已拦住，宿主继续运行）`)
    }
    const msg = formatArg(e)
    log('main.js 失败：' + msg)
    return finish(false, msg)
  }
}

// MARK: - DSH 宿主（按需载入）

let dsh = null
let dshLoading = null

async function ensureDsh() {
  if (dsh) return dsh
  if (dshLoading) return dshLoading
  dshLoading = (async () => {
    const hostPath = join(dshRoot, 'dsh-host.mjs')
    if (!existsSync(hostPath)) throw new Error('缺少 Documents/dsh/dsh-host.mjs（App 资源没拷贝成功）')
    const mod = await import(pathToFileURL(hostPath).href)
    dsh = await mod.createDshHost({ root: dshRoot, log: (line) => log(line) })
    return dsh
  })()
  try {
    return await dshLoading
  } finally {
    dshLoading = null
  }
}

// MARK: - 本地控制通道

const TOKEN = randomBytes(24).toString('hex')
const routes = {
  'GET /status': async () => ({
    ok: true,
    node: process.version,
    dsh: dsh ? dsh.snapshot() : null,
    main: { state: mainState.state, ok: mainState.ok, error: mainState.error, at: mainState.at },
  }),
  'GET /main/status': async () => ({ ok: true, main: mainState }),
  'POST /run-main': async () => {
    const r = await runMain()
    return { ok: r.ok !== false, main: r, error: r.error || undefined }
  },
  'POST /dsh/start': async () => {
    const host = await ensureDsh()
    const status = await host.start()
    return { ok: true, status }
  },
  'POST /dsh/refresh': async () => {
    const host = await ensureDsh()
    const status = await host.refresh()
    return { ok: true, status }
  },
  'GET /dsh/status': async () => {
    if (!dsh) return { ok: true, status: null, state: 'idle' }
    return { ok: true, status: dsh.snapshot(), state: dsh.state }
  },
  'POST /dsh/call': async (body) => {
    const host = await ensureDsh()
    const r = await host.call(body && body.name, body && body.args, body && body.timeoutMs)
    return r
  },
}

function send(res, code, payload) {
  const text = JSON.stringify(payload === undefined ? null : payload)
  res.writeHead(code, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(text),
    'Cache-Control': 'no-store',
  })
  res.end(text)
}

const server = createServer((req, res) => {
  const url = (req.url || '/').split('?')[0]
  const key = `${req.method} ${url}`
  if ((req.headers['x-lumo-token'] || '') !== TOKEN) {
    send(res, 401, { ok: false, error: 'unauthorized' })
    return
  }
  const handler = routes[key]
  if (!handler) {
    send(res, 404, { ok: false, error: 'no route ' + key })
    return
  }
  const chunks = []
  let size = 0
  req.on('data', (chunk) => {
    size += chunk.length
    if (size > 2 * 1024 * 1024) {
      req.destroy()
      return
    }
    chunks.push(chunk)
  })
  req.on('end', () => {
    let body = null
    if (chunks.length > 0) {
      try {
        body = JSON.parse(Buffer.concat(chunks).toString('utf8'))
      } catch {
        send(res, 400, { ok: false, error: '请求体不是合法 JSON' })
        return
      }
    }
    Promise.resolve()
      .then(() => handler(body || {}))
      .then((payload) => send(res, 200, payload))
      .catch((e) => {
        log(`请求 ${key} 失败：${formatArg(e)}`)
        send(res, 200, { ok: false, error: e && e.message ? e.message : String(e) })
      })
  })
  req.on('error', () => {})
})

server.on('error', (e) => {
  log('控制通道监听失败：' + formatArg(e))
  writeMainStatus({ state: mainState.state, error: '控制通道监听失败：' + formatArg(e) })
})

server.listen(0, '127.0.0.1', () => {
  const address = server.address()
  const port = address && typeof address === 'object' ? address.port : 0
  try {
    const tmp = ipcFile + '.tmp'
    writeFileSync(tmp, JSON.stringify({ port, token: TOKEN, pid: process.pid, node: process.version, startedAt: Date.now() }))
    renameSync(tmp, ipcFile)
  } catch (e) {
    log('写 ipc.json 失败：' + formatArg(e))
  }
  log(`控制通道已就绪 port=${port} node=${process.version}`)

  // Do not execute user code when only the plugin host was requested.

})

// 心跳：定期把缓冲日志落盘，同时让事件循环保持存活。
const heartbeat = setInterval(() => {
  flushLog()
}, 2000)
if (heartbeat && typeof heartbeat.unref === 'function') {
  // 不 unref：这个定时器本身就是宿主存活的一部分。
}

process.on('SIGTERM', () => {
  log('收到 SIGTERM')
  flushLog()
  process.exit(0)
})
