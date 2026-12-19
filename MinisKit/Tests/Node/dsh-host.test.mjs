// DSH 插件宿主（Resources/node/dsh-host.mjs）的 Node 测试。
// 运行：node --test Tests/Node/*.test.mjs
//
// 只跑我们自己写的夹具插件（Tests/Node/fixtures），不执行任何下载来的第三方市场包。

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { cpSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '..', '..')
const nodeRes = join(repo, 'MinisKit', 'Resources', 'node')
const fixtures = join(here, 'fixtures')

/** 按 Swift NodeHost 的做法铺一个 Documents/dsh 沙盒 */
function makeSandbox(names) {
  const base = mkdtempSync(join(tmpdir(), 'lumo-dsh-'))
  const root = join(base, 'dsh')
  const plugins = join(root, 'plugins')
  mkdirSync(plugins, { recursive: true })
  cpSync(join(nodeRes, 'dsh-host.mjs'), join(root, 'dsh-host.mjs'))
  cpSync(join(nodeRes, 'shims', 'dsh-tools'), join(root, 'node_modules', '@deepseek-ai', 'dsh-tools'), { recursive: true })
  for (const name of names) {
    cpSync(join(fixtures, name), join(plugins, name), { recursive: true })
  }
  return { base, root }
}

async function createHost(root) {
  const mod = await import(pathToFileURL(join(root, 'dsh-host.mjs')).href + '?t=' + Math.random())
  const logs = []
  const host = await mod.createDshHost({ root, log: (l) => logs.push(l) })
  return { host, logs }
}

const find = (status, name) => status.plugins.find((p) => p.name === name)

test('按真实协议加载插件：工具注册、inject 判定、失败原因、嵌套 tarball 布局', async () => {
  const { base, root } = makeSandbox(['sample-tool', 'needs-web', 'client-only', 'host-routes-only', 'broken-dep', 'throws-apply', 'nested-tarball'])
  try {
    const { host, logs } = await createHost(root)
    const status = await host.start()
    assert.equal(status.state, 'running')

    // defineTool 风格 + 手写 JSON Schema 都被收进来，名字里的非法字符被规范化
    const sample = find(status, 'sample-tool')
    assert.equal(sample.state, 'loaded', sample.reason)
    assert.deepEqual(sample.tools.slice().sort(), ['boom', 'echo_upper_case', 'sum_numbers'])
    assert.ok(!sample.tools.includes('never_registered'), 'ctx.inject 依赖不满足时回调不该执行')
    assert.ok(sample.skippedInjects.includes('dshGo'), '未满足的 inject 要如实记下来')

    // 真实 dsh-timekeeper 的 inject 形态：声明 webServer/commands → 不执行它的代码
    const needs = find(status, 'needs-web')
    assert.equal(needs.state, 'needs')
    assert.deepEqual(needs.needs, ['webServer', 'commands'])
    assert.match(needs.reason, /webServer/)
    assert.ok(!needs.tools.includes('should_not_load'))

    // 真实 dsh-plan-note 的形态：宿主半侧空，功能全在 lib/client.js
    const clientOnly = find(status, 'client-only')
    assert.equal(clientOnly.state, 'loaded')
    assert.equal(clientOnly.tools.length, 0)
    assert.equal(clientOnly.hasClient, true)
    assert.equal(clientOnly.clientPlatform, 'web')
    assert.match(clientOnly.reason, /浏览器半侧/)

    // 真实 dsh-cyberegg 0.1.8 的形态：宿主半侧只挂 webServer 路由、不注册工具，界面在浏览器半侧
    const routesOnly = find(status, 'host-routes-only')
    assert.equal(routesOnly.state, 'loaded', routesOnly.reason)
    assert.equal(routesOnly.tools.length, 0)
    assert.equal(routesOnly.webOnly, true)
    assert.equal(routesOnly.hasClient, true)
    assert.equal(routesOnly.clientEntry, './client.js')
    // 旧提示（「Lumo 不提供 DSH Web 客户端运行时」）已经过时，不能再出现；要指出能打开网页界面的入口
    assert.doesNotMatch(routesOnly.reason, /不提供 DSH Web 客户端运行时/)
    assert.match(routesOnly.reason, /dsh_web_open/)
    assert.match(routesOnly.reason, /插件页/)
    assert.ok(routesOnly.skippedInjects.includes('webServer'))
    assert.ok(routesOnly.notes.some((n) => /webServer/.test(n) && /宿主 HTTP 路由不提供/.test(n)), JSON.stringify(routesOnly.notes))

    // 缺 npm 依赖要说清是缺哪个包
    const broken = find(status, 'broken-dep')
    assert.equal(broken.state, 'failed')
    assert.match(broken.reason, /yaml/)

    // apply 里访问未提供的服务 → 失败原因指出 apply(ctx)
    const throwsApply = find(status, 'throws-apply')
    assert.equal(throwsApply.state, 'failed')
    assert.match(throwsApply.reason, /apply\(ctx\)/)

    // npm tarball 解压出的 package/ 嵌套布局
    const nested = find(status, 'nested-tarball')
    assert.equal(nested.state, 'loaded', nested.reason)
    assert.deepEqual(nested.tools, ['ping'])

    // tools.json 必须满足 Tools.swift 读的形状
    const file = JSON.parse(readFileSync(join(root, 'tools.json'), 'utf8'))
    const echo = file.find((t) => t.name === 'echo_upper_case')
    assert.ok(echo, 'tools.json 里应有规范化后的 echo_upper_case')
    assert.equal(echo.schema.type, 'object')
    assert.deepEqual(echo.schema.required, ['text'])
    assert.equal(echo.schema.properties.text.type, 'string')
    assert.equal(echo.originalName, 'echo.upper case')
    assert.ok(file.every((t) => !String(t.name).startsWith('dsh_')), 'tools.json 里的名字不带 dsh_ 前缀')
    assert.ok(logs.some((l) => l.includes('注册工具')), '日志里应记录注册')
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})

test('调用：走真实的 execute + output.render 契约，失败给真实原因', async () => {
  const { base, root } = makeSandbox(['sample-tool', 'nested-tarball'])
  try {
    const { host } = await createHost(root)
    await host.start()

    // defineTool：参数校验通过 → execute 返回值 → output.render 渲染
    const ok = await host.call('echo_upper_case', { text: 'hi', times: 2 })
    assert.equal(ok.ok, true)
    assert.equal(ok.out, '结果：HI|HI')

    // 带 dsh_ 前缀也能调
    const prefixed = await host.call('dsh_echo_upper_case', { text: 'a' })
    assert.equal(prefixed.ok, true)
    assert.equal(prefixed.out, '结果：A')

    // 参数不合法：defineTool 的校验抛 ToolArgsError，不是假装成功
    const invalid = await host.call('echo_upper_case', {})
    assert.equal(invalid.ok, false)
    assert.equal(invalid.code, 'INVALID_ARGS')
    assert.match(invalid.error, /text/)

    // execute 抛错
    const boom = await host.call('boom', {})
    assert.equal(boom.ok, false)
    assert.equal(boom.code, 'EXEC_FAILED')
    assert.match(boom.error, /fixture 故意失败/)

    // 手写 JSON Schema + handler，无 output.render → 返回 JSON
    const sum = await host.call('sum_numbers', { numbers: [1, 2, 3] })
    assert.equal(sum.ok, true)
    assert.match(sum.out, /"total": 6/)

    const ping = await host.call('ping', { x: 1 })
    assert.equal(ping.ok, true)
    assert.equal(ping.out, 'pong:{"x":1}')

    // 不存在的工具：列出当前有什么
    const unknown = await host.call('nope', {})
    assert.equal(unknown.ok, false)
    assert.equal(unknown.code, 'UNKNOWN_TOOL')
    assert.match(unknown.error, /echo_upper_case/)
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})

test('刷新：重新扫描插件目录并重写 tools.json；disabled.json 生效', async () => {
  const { base, root } = makeSandbox(['sample-tool'])
  try {
    const { host } = await createHost(root)
    let status = await host.start()
    assert.equal(status.toolCount, 3)

    // 新装一个插件 → 刷新后出现
    cpSync(join(fixtures, 'nested-tarball'), join(root, 'plugins', 'nested-tarball'), { recursive: true })
    status = await host.refresh()
    assert.ok(status.tools.some((t) => t.name === 'ping'))
    assert.ok(JSON.parse(readFileSync(join(root, 'tools.json'), 'utf8')).some((t) => t.name === 'ping'))

    // 关掉一个插件
    writeFileSync(join(root, 'disabled.json'), JSON.stringify(['sample-tool']))
    status = await host.refresh()
    assert.equal(find(status, 'sample-tool').state, 'disabled')
    assert.ok(!status.tools.some((t) => t.plugin === 'lumo-fixture-sample'))
    const call = await host.call('echo_upper_case', { text: 'x' })
    assert.equal(call.ok, false)
    assert.equal(call.code, 'UNKNOWN_TOOL')
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})
