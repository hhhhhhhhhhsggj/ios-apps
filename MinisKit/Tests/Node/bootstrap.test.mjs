// 常驻 Node 宿主（Resources/node/bootstrap.mjs）的 Node 测试：
// 一次启动同时承载 main.js 与 DSH 宿主，process.exit / 抛错都不杀宿主，HTTP 控制通道要鉴权。
//
// 运行：node --test Tests/Node/*.test.mjs

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { spawn } from 'node:child_process'
import { cpSync, existsSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '..', '..')
const nodeRes = join(repo, 'MinisKit', 'Resources', 'node')
const fixtures = join(here, 'fixtures')

function makeSandbox(mainSource) {
  const base = mkdtempSync(join(tmpdir(), 'lumo-node-'))
  const nodeDir = join(base, 'node')
  const dshRoot = join(base, 'dsh')
  mkdirSync(nodeDir, { recursive: true })
  mkdirSync(join(dshRoot, 'plugins'), { recursive: true })
  cpSync(join(nodeRes, 'bootstrap.mjs'), join(nodeDir, 'lumo-bootstrap.mjs'))
  cpSync(join(nodeRes, 'dsh-host.mjs'), join(dshRoot, 'dsh-host.mjs'))
  cpSync(join(nodeRes, 'shims', 'dsh-tools'), join(dshRoot, 'node_modules', '@deepseek-ai', 'dsh-tools'), { recursive: true })
  cpSync(join(fixtures, 'sample-tool'), join(dshRoot, 'plugins', 'sample-tool'), { recursive: true })
  if (mainSource !== null) writeFileSync(join(nodeDir, 'main.js'), mainSource)
  return { base, nodeDir, dshRoot }
}

function startNode(nodeDir, dshRoot) {
  const child = spawn(process.execPath, [join(nodeDir, 'lumo-bootstrap.mjs'), nodeDir, dshRoot], {
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  return child
}

async function waitFor(fn, timeoutMs = 8000, label = '条件') {
  const start = Date.now()
  for (;;) {
    const value = await fn()
    if (value) return value
    if (Date.now() - start > timeoutMs) throw new Error(`等待超时：${label}`)
    await new Promise((r) => setTimeout(r, 60))
  }
}

async function ipc(nodeDir) {
  const file = join(nodeDir, 'ipc.json')
  return waitFor(() => {
    if (!existsSync(file)) return null
    try {
      const obj = JSON.parse(readFileSync(file, 'utf8'))
      return obj && obj.port ? obj : null
    } catch {
      return null
    }
  }, 8000, 'ipc.json')
}

async function call(ipcInfo, method, path, body) {
  const res = await fetch(`http://127.0.0.1:${ipcInfo.port}${path}`, {
    method,
    headers: {
      'x-lumo-token': ipcInfo.token,
      ...(body ? { 'content-type': 'application/json' } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  })
  return { status: res.status, json: await res.json() }
}

test('一次 node 启动同时跑 main.js 与 DSH 宿主；main.js 调 process.exit 不会杀掉宿主', async () => {
  const { base, nodeDir, dshRoot } = makeSandbox(
    [
      "const fs = require('fs');",
      "console.log('main.js 跑了');",
      "process.exit(3);",
    ].join('\n')
  )
  const child = startNode(nodeDir, dshRoot)
  try {
    const info = await ipc(nodeDir)
    assert.equal((await call(info, 'GET', '/status')).json.main.state, 'idle')
    await call(info, 'POST', '/run-main', {})
    assert.ok(info.port > 0)
    assert.ok(info.token.length >= 32)

    // main.js 的 process.exit 被拦住，宿主还活着
    const status = await waitFor(async () => {
      const r = await call(info, 'GET', '/status')
      return r.json.main && r.json.main.state === 'done' ? r : null
    }, 8000, 'main.js 跑完')
    assert.equal(status.json.ok, true)
    assert.equal(status.json.main.ok, true)
    assert.match(status.json.main.error, /process\.exit/)

    // 没带 token 的请求被拒
    const unauth = await fetch(`http://127.0.0.1:${info.port}/status`)
    assert.equal(unauth.status, 401)

    // DSH 宿主在同一个进程里按需启动
    const started = await call(info, 'POST', '/dsh/start', {})
    assert.equal(started.json.ok, true)
    assert.equal(started.json.status.state, 'running')
    assert.ok(started.json.status.tools.some((t) => t.name === 'echo_upper_case'))

    const called = await call(info, 'POST', '/dsh/call', { name: 'dsh_echo_upper_case', args: { text: 'lumo' } })
    assert.equal(called.json.ok, true)
    assert.equal(called.json.out, '结果：LUMO')

    // 刷新走同一进程，不需要第二次 node_start
    const refreshed = await call(info, 'POST', '/dsh/refresh', {})
    assert.equal(refreshed.json.ok, true)
    assert.equal(refreshed.json.status.toolCount, 3)

    // 重跑 main.js
    const rerun = await call(info, 'POST', '/run-main', {})
    assert.equal(rerun.json.ok, true)

    assert.equal(child.exitCode, null, '宿主进程应该还活着')
  } finally {
    child.kill('SIGKILL')
    rmSync(base, { recursive: true, force: true })
  }
})

test('main.js 抛错只影响它自己；DSH 宿主照常可用', async () => {
  const { base, nodeDir, dshRoot } = makeSandbox("throw new Error('main 挂了')\n")
  const child = startNode(nodeDir, dshRoot)
  try {
    const info = await ipc(nodeDir)
    assert.equal((await call(info, 'GET', '/status')).json.main.state, 'idle')
    await call(info, 'POST', '/run-main', {})
    const status = await waitFor(async () => {
      const r = await call(info, 'GET', '/status')
      return r.json.main && r.json.main.state === 'failed' ? r : null
    }, 8000, 'main.js 报错')
    assert.equal(status.json.main.ok, false)
    assert.match(status.json.main.error, /main 挂了/)

    const started = await call(info, 'POST', '/dsh/start', {})
    assert.equal(started.json.ok, true)
    assert.equal(started.json.status.state, 'running')
    assert.equal(child.exitCode, null)
  } finally {
    child.kill('SIGKILL')
    rmSync(base, { recursive: true, force: true })
  }
})

test('没有 main.js 也能只跑 DSH 宿主', async () => {
  const { base, nodeDir, dshRoot } = makeSandbox(null)
  const child = startNode(nodeDir, dshRoot)
  try {
    const info = await ipc(nodeDir)
    const status = await call(info, 'GET', '/status')
    assert.equal(status.json.ok, true)
    assert.equal(status.json.main.state, 'idle')
    await call(info, 'POST', '/run-main', {})
    assert.equal((await call(info, 'GET', '/status')).json.main.state, 'missing')
    const started = await call(info, 'POST', '/dsh/start', {})
    assert.equal(started.json.ok, true)
    const unknown = await call(info, 'POST', '/dsh/call', { name: 'nope', args: {} })
    assert.equal(unknown.json.ok, false)
    assert.equal(unknown.json.code, 'UNKNOWN_TOOL')
    assert.equal(child.exitCode, null)
  } finally {
    child.kill('SIGKILL')
    rmSync(base, { recursive: true, force: true })
  }
})
