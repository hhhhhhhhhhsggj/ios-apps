// 网页端「异步回传 / 错误 / 结果规范化」与「dsh-emotion 配置入口」的夹具测试。
//
// 背景（用户实测）：四个网页插件都报「网页运行时没有返回可解析的结果（空）」。
// WebKit 的 callAsyncJavaScript 回传值不一定是字符串，插件 apply 也可能永不 resolve；
// 所以现在：JS 侧永远 resolve 成 JSON 字符串并记进 token 邮箱，Swift 侧拆信封 + 兜底读邮箱 + 带类型诊断。
// 这里只读源码文本 + 跑我们自己的夹具，不执行任何下载来的第三方包。
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import vm from 'node:vm'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '..', '..')
const read = (...p) => readFileSync(join(repo, ...p), 'utf8')
const runtimeSource = read('MinisKit', 'Resources', 'plugin-runtime', 'runtime.js')
const webSwift = read('MinisKit', 'Core', 'DSHWeb.swift')
const configSwift = read('MinisKit', 'Core', 'DSHConfig.swift')
const configView = read('MinisKit', 'Views', 'DSHConfigView.swift')
const hubSwift = read('MinisKit', 'Views', 'PluginHubView.swift')
const webView = read('MinisKit', 'Views', 'DSHWebView.swift')
const client = (name) => read('Tests', 'Node', 'fixtures', name, 'lib', 'client.js')

function makeHost() {
  const sandbox = { console, setTimeout, clearTimeout }
  sandbox.window = {}
  sandbox.window.window = sandbox.window
  vm.createContext(sandbox)
  vm.runInContext(runtimeSource, sandbox, { filename: 'runtime.js' })
  const rt = sandbox.window.DSHWebRuntime
  const messages = []
  class Component { constructor(props) { this.props = props || {} } setState() {} }
  const React = { version: 'fixture', Fragment: 'Fragment', Component, createElement: (t, p, ...c) => ({ t, p, c }) }
  const ReactDOM = { version: 'fixture', createRoot: (el) => ({ render(n) { el.__n = n }, unmount() { el.__n = null } }) }
  const stage = { children: [], replaceChildren() { this.children = [] }, appendChild(n) { this.children.push(n) } }
  const host = rt.createHost({
    React, ReactDOM, primitives: {}, stage, doc: null, global: sandbox.window,
    post: (m) => messages.push(m), log: () => {}
  })
  return { host, messages }
}

test('openPlugin 一定 resolve 成 JSON 字符串，并记进 token 邮箱（WebKit 丢返回值时宿主可以补读）', async () => {
  const { host } = makeHost()
  const token = 'fixture-token-1'
  const out = await host.openPlugin({
    id: 'web-plan-note', title: 'web-plan-note', entry: 'lib/client.js',
    source: client('web-plan-note'), view: '', token
  })
  assert.equal(typeof out, 'string')
  const parsed = JSON.parse(out)
  assert.equal(parsed.ok, true, parsed.error)
  // 邮箱里是同一条结果，取一次就清掉
  assert.equal(host.takeOutcome(token), out)
  assert.equal(host.takeOutcome(token), '')
  assert.equal(host.lastOutcome(), out)
})

test('插件 factory 抛错：回同形状的失败 JSON（有 ok/error/views 字段），不是 undefined', async () => {
  const { host, messages } = makeHost()
  const out = await host.openPlugin({
    id: 'web-throw-async', title: 'throw', entry: 'lib/client.js',
    source: client('web-throw-async'), view: '', token: 'tok-throw'
  })
  assert.equal(typeof out, 'string')
  assert.notEqual(out, '')
  const r = JSON.parse(out)
  assert.equal(r.ok, false)
  assert.match(r.error, /factory 故意抛错/)
  // 规范化需要的字段一个都不能少
  for (const k of ['id', 'title', 'module', 'exports', 'views', 'notes', 'needs', 'activeView', 'error', 'stack']) {
    assert.ok(k in r, '缺少字段 ' + k)
  }
  assert.ok(messages.some((m) => m.type === 'module_error'))
  // 邮箱照样可读
  assert.equal(host.takeOutcome('tok-throw'), out)
})

test('异步 apply(ctx)：等 Promise 完成后再回结果，注册的 main 面板成为可打开页面', async () => {
  const { host } = makeHost()
  const out = await host.openPlugin({
    id: 'web-slow-apply', title: 'slow', entry: 'lib/client.js',
    source: client('web-slow-apply'), view: '', token: 'tok-slow'
  })
  const r = JSON.parse(out)
  assert.equal(r.ok, true, r.error)
  const page = r.views.find((v) => v.kind === 'page')
  assert.ok(page, JSON.stringify(r.views))
  assert.equal(page.openable, true)
  assert.equal(r.activeView, page.id)
})

test('没有 token 也照常返回字符串（老调用方式不被破坏）', async () => {
  const { host } = makeHost()
  const out = await host.openPlugin({ id: 'web-page', title: 'p', entry: 'lib/client.js', source: client('web-page'), view: '' })
  assert.equal(typeof out, 'string')
  assert.equal(JSON.parse(out).ok, true)
  assert.equal(host.takeOutcome(''), '')
})

test('dsh-emotion 的注册形状（只 inject slots + conversation.input.left chip）：载入成功、无可独立渲染视图、且如实给原因', async () => {
  const { host } = makeHost()
  const out = await host.openPlugin({
    id: 'web-emotion-like', title: 'emotion-like', entry: 'lib/client.js',
    source: client('web-emotion-like'), view: '', token: 'tok-emo'
  })
  const r = JSON.parse(out)
  assert.equal(r.ok, true, r.error)
  assert.deepEqual(r.declaredInject, ['slots'])
  assert.equal(r.views.filter((v) => v.openable).length, 0)
  const chip = r.views.find((v) => v.kind === 'slot')
  assert.ok(chip, JSON.stringify(r.views))
  assert.equal(chip.openable, false)
  assert.ok(chip.reason, '不可渲染的视图必须给原因')
})

test('Swift：不再把空回传当成唯一错误，而是拆信封 + 兜底读邮箱 + 写清回传类型', () => {
  // 信封 / 邮箱
  assert.match(webSwift, /nonisolated static func unwrapResult\(_ value: Any\?\)/)
  assert.match(webSwift, /nonisolated static func stringify\(_ value: Any\?\) -> String\?/)
  assert.match(webSwift, /nonisolated static func typeName\(_ value: Any\?\) -> String/)
  assert.match(webSwift, /nonisolated static func parse\(value: Any\?, plugin: DSHWebPlugin\)/)
  assert.match(webSwift, /takeOutcome\(web, token: token\)/)
  assert.match(webSwift, /window\.DSHWeb\.takeOutcome\(token\)/)
  assert.match(webSwift, /WebKit 回传类型：/)
  // 带 token 传给运行时，并处理缺失 openPlugin 的情况
  assert.match(webSwift, /token: token/)
  assert.match(webSwift, /window\.DSHWeb\.openPlugin 不存在|没有 window\.DSHWeb\.openPlugin/)
  // 超时，不让永不完成的 Promise 卡住界面
  assert.match(webSwift, /DSHWebBridgeError/)
  assert.match(webSwift, /网页端执行插件代码超时/)
  // 老的那句「（空）」不再是不带信息的唯一出口
  assert.equal(/json\.isEmpty \? "空"/.test(webSwift), false)
  // openView 也走同一套解包
  assert.match(webSwift, /let unwrapped = Self\.unwrapResult\(value\)/)
})

test('Swift：结果规范化——视图去重、activeView 必须真的注册过、诊断细节收进 notes', () => {
  assert.match(webSwift, /nonisolated static func normalize\(_ d: \[String: Any\], plugin: DSHWebPlugin\)/)
  assert.match(webSwift, /if seen\.contains\(id\) \{ continue \}/)
  assert.match(webSwift, /if !activeView\.isEmpty, !views\.contains\(where: \{ \$0\.id == activeView \}\) \{ activeView = "" \}/)
  assert.match(webSwift, /插件声明的客户端服务：/)
  assert.match(webSwift, /跳过的 inject 回调：/)
  assert.match(webSwift, /插件请求打开的侧栏标签：/)
  assert.match(webSwift, /case "outcome":/)
})

test('dsh-emotion 配置：字段与默认值全部来自 npm 包 dsh-emotion@0.4.1 的 schemastery Config（不造设置）', () => {
  // 包名/版本门槛：只对 0.4.x 给配置表
  assert.match(configSwift, /guard name == "dsh-emotion" else \{ return nil \}/)
  assert.match(configSwift, /guard version\.hasPrefix\("0\.4\."\) else \{ return nil \}/)
  // 五个真实字段 + 真实默认值
  for (const [key, def] of [
    ['decayPerHour', '0.15'],
    ['llmRecheckEvery', '6'],
    ['expressionStyle', 'subtle'],
    ['llmProvider', 'minimax'],
    ['llmModel', 'MiniMax-M2']
  ]) {
    assert.match(configSwift, new RegExp(`key: "${key}"`), '缺少字段 ' + key)
    assert.match(configSwift, new RegExp(`defaultValue: "${def}"`), '缺少默认值 ' + def)
  }
  // 枚举来自 sz.union(['subtle','explicit','off'])
  assert.match(configSwift, /\.choice\(\["subtle", "explicit", "off"\]\)/)
  // 出处写清楚
  assert.match(configSwift, /dsh-emotion@.*的 schemastery Config/)
  assert.match(configSwift, /scope.*lumo-local-only/)
  // 只有用户明确保存才写盘
  assert.match(configSwift, /只在用户点「保存」时写盘/)
  assert.match(configView, /Button\("保存"\) \{ model\.save\(\) \}/)
  assert.equal(/\.onChange\(.*save\(\)/.test(configView), false)
  // 不碰密钥类字段
  for (const bad of ['apiKey', 'token', 'password', 'secret']) {
    assert.equal(new RegExp(`key: "${bad}"`).test(configSwift), false, '不该造密钥类字段 ' + bad)
  }
})

test('dsh-emotion 配置入口：插件页与网页端都能进，并且说清「只在本机、不是宿主已生效」', () => {
  assert.match(hubSwift, /DSHPluginConfigButton\(plugin: w, compact: false\)/)
  assert.match(webView, /DSHPluginConfigButton\(plugin: p\)/)
  assert.match(configView, /struct DSHPluginConfigButton/)
  assert.match(configView, /struct DSHPluginConfigSheet/)
  assert.match(configSwift, /只在本机生效，Lumo 不会把它当成宿主已加载/)
  assert.match(configView, /cordis\.patch\.yml/)
  // 生成的片段照 npm 包里真实的 bundle patch 形状（id: emotion / name: dsh-emotion）
  assert.match(configSwift, /- insert:/)
  assert.match(configSwift, /- id: emotion/)
  assert.match(configSwift, /name: dsh-emotion/)
})

// ---------------------------------------------------------------------------
// 受限兼容层：插件自己的 /plugins/<id>/ 与 /api/<id>/ 路由。
// 真实 WorkBuddy 包（dsh-go-workbuddy 1.9.22）在页面里请求 /plugins/dsh-go-workbuddy/oauth，
// 它的 package.json 与入口都没有在 Lumo 可识别的静态清单里声明路由，所以这里必须拿到
// 真实的 JSON 404（status + body），而不是空回调、也不是任意代理。
// ---------------------------------------------------------------------------

function makeRouteHost(opts = {}) {
  const calls = []
  const sandbox = { console, setTimeout, clearTimeout }
  sandbox.window = {}
  sandbox.window.window = sandbox.window
  sandbox.window.fetch = async (url, init) => {
    calls.push({ url: String(url), init: init || {} })
    if (opts.throwOnFetch) throw new Error(opts.throwOnFetch)
    return { ok: true, status: 200, json: async () => ({ ok: true }) }
  }
  sandbox.fetch = sandbox.window.fetch
  vm.createContext(sandbox)
  vm.runInContext(runtimeSource, sandbox, { filename: 'runtime.js' })
  const rt = sandbox.window.DSHWebRuntime
  const messages = []
  class Component { constructor(props) { this.props = props || {} } setState() {} }
  const React = { version: 'fixture', Fragment: 'Fragment', Component, createElement: (t, p, ...c) => ({ t, p, c }) }
  const ReactDOM = { version: 'fixture', createRoot: (el) => ({ render(n) { el.__n = n }, unmount() { el.__n = null } }) }
  const stage = { children: [], replaceChildren() { this.children = [] }, appendChild(n) { this.children.push(n) } }
  const host = rt.createHost({
    React, ReactDOM, primitives: {}, stage, doc: null, global: sandbox.window,
    post: (m) => messages.push(m), log: () => {}
  })
  return { host, messages, sandbox, calls, rt }
}

test('WorkBuddy 路由失败：/plugins/dsh-go-workbuddy/oauth 没有静态声明 → 真实 JSON 404 ROUTE_NOT_DECLARED（不是空回调）', async () => {
  const { host, rt, messages } = makeRouteHost()
  // 已载入插件 = dsh-go-workbuddy，但没有任何静态声明的路由（routes 缺省）
  await host.openPlugin({
    id: 'dsh-go-workbuddy', title: 'WorkBuddy', entry: 'lib/client.js',
    source: client('web-page'), view: '', token: 'tok-wb'
  })
  assert.equal(host.routes().routes.length, 0, '没声明就应该是空路由表')
  const res = await host.fetchRoute('/plugins/dsh-go-workbuddy/oauth', { method: 'GET' })
  assert.equal(res.status, 404)
  assert.equal(res.ok, false)
  const body = await res.json()
  assert.equal(body.ok, false)
  assert.equal(body.code, 'ROUTE_NOT_DECLARED')
  assert.match(body.error, /dsh-go-workbuddy/)
  assert.match(body.error, /webServer/)
  assert.match(body.error, /dsh-go-workbuddy\/oauth/)
  assert.equal(body.declared, 0)
  assert.equal(body.declaredRoutes.length, 0)
  assert.equal(res.headers.get('content-type'), 'application/json; charset=utf-8')
  // 页面确实收到了「被拒绝」的反馈，而不是静默
  assert.ok(messages.some((m) => m.type === 'route_denied' && /ROUTE_NOT_DECLARED/.test(m.text)))
  // 其它真实 WorkBuddy 路由同样如实 404，绝不代理
  for (const p of ['/api/dsh-go-workbuddy/credits', '/api/dsh-go-workbuddy/checkin', '/plugins/dsh-go-workbuddy/callback']) {
    const r = rt.routeModel.resolveRoute({ url: p, method: 'GET' }, host.routes())
    assert.equal(r.allowed, false)
    assert.equal(r.status, 404, p)
    assert.equal(r.json.code, 'ROUTE_NOT_DECLARED', p)
  }
})

test('页面 fetch 接管：WorkBuddy 的 fetch 拿到真实 404 JSON，且一次网络转发都没发生（不任意代理）', async () => {
  const { host, sandbox, calls, rt } = makeRouteHost()
  await host.openPlugin({
    id: 'dsh-go-workbuddy', title: 'WorkBuddy', entry: 'lib/client.js',
    source: client('web-page'), view: '', token: 'tok-wb-fetch'
  })
  assert.equal(host.installRouteBridge(), true)
  const res = await sandbox.window.fetch('/plugins/dsh-go-workbuddy/oauth')
  assert.equal(res.status, 404)
  const body = await res.json()
  assert.equal(body.code, 'ROUTE_NOT_DECLARED')
  assert.equal(calls.length, 0, '未声明的路由绝不能发出任何网络请求')
  // 非插件地址仍然走原来的本地 fetch（页面运行时资源不受影响）
  const local = await sandbox.window.fetch('index.html')
  assert.equal(local.status, 200)
  assert.equal(calls.length, 1)
  host.uninstallRouteBridge()
  assert.equal(typeof sandbox.fetch, 'function')
  assert.equal(typeof rt.routeModel.resolveRoute, 'function')
})

test('越权路径：只能访问自己的 /plugins/<自身 id>/ 与 /api/<自身 id>/，别的插件 id / 穿越 / 怪路径一律拒绝', async () => {
  const { host, rt } = makeRouteHost()
  const table = {
    pluginID: 'dsh-plan-note',
    routes: ['GET /plugins/dsh-plan-note/state', 'GET /api/dsh-plan-note/list'],
    base: 'http://127.0.0.1:9'
  }
  const denied = (url, method, status, code) => {
    const r = rt.routeModel.resolveRoute({ url, method: method || 'GET' }, table)
    assert.equal(r.allowed, false, url)
    assert.equal(r.status, status, url)
    assert.equal(r.json.code, code, url)
    return r
  }
  // 越权：别的插件（WorkBuddy）的路由，从 dsh-plan-note 里请求
  const foreign = denied('/plugins/dsh-go-workbuddy/oauth', 'GET', 403, 'FORBIDDEN_PLUGIN')
  assert.match(foreign.json.error, /dsh-plan-note/)
  assert.match(foreign.json.error, /dsh-go-workbuddy/)
  denied('/api/dsh-go-workbuddy/credits', 'GET', 403, 'FORBIDDEN_PLUGIN')
  denied('/plugins/other/x', 'GET', 403, 'FORBIDDEN_PLUGIN')
  denied('/api/other', 'GET', 403, 'FORBIDDEN_PLUGIN')
  // 路径穿越 / 编码穿越 / 双斜杠 / 反斜杠 / 绝对 URL 也不能绕过
  denied('/plugins/dsh-plan-note/../dsh-go-workbuddy/oauth', 'GET', 400, 'BAD_PATH')
  denied('/plugins/dsh-plan-note/%2e%2e/dsh-go-workbuddy/oauth', 'GET', 400, 'BAD_PATH')
  denied('/plugins/dsh-plan-note/a%2fb', 'GET', 400, 'BAD_PATH')
  denied('/plugins/dsh-plan-note/a//b', 'GET', 400, 'BAD_PATH')
  denied('/plugins/dsh-plan-note/a\\b', 'GET', 400, 'BAD_PATH')
  // 非插件路径：不动，交给运行时自己
  denied('/index.html', 'GET', 404, 'NOT_PLUGIN_ROUTE')
  denied('/plugins/dsh-plan-note', 'GET', 404, 'ROUTE_NOT_DECLARED')
  denied('/plugins', 'GET', 400, 'BAD_PATH')
  // 自己声明的路由命中才放行，并且只发往本机回环（HEAD 可由 GET 路由回答）
  const ok = rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/state?since=1', method: 'GET' }, table)
  assert.equal(ok.allowed, true)
  assert.equal(ok.dispatch.url, 'http://127.0.0.1:9/plugins/dsh-plan-note/state?since=1')
  assert.equal(ok.dispatch.credentials, 'omit')
  assert.deepEqual([...Object.keys(ok.dispatch.headers)], ['Accept'])
  const head = rt.routeModel.resolveRoute({ url: '/api/dsh-plan-note/list', method: 'HEAD' }, table)
  assert.equal(head.allowed, true)
  // 没载入插件（空路由表）：任何插件路由都不放行
  const none = rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/state', method: 'GET' }, { pluginID: '', routes: [] })
  assert.equal(none.allowed, false)
  assert.equal(none.json.code, 'NO_PLUGIN_LOADED')
  // 换插件载入后，上一个插件的路由不会留在表里
  await host.openPlugin({ id: 'dsh-timekeeper', title: 'timekeeper', entry: 'lib/client.js', source: client('web-page'), view: '', token: 't1' })
  assert.equal(host.routes().routes.length, 0)
  assert.equal(host.routes().pluginID, 'dsh-timekeeper')
  assert.equal(rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/state', method: 'GET' }, host.routes()).json.code, 'FORBIDDEN_PLUGIN')
})

test('写方法默认只读：POST/PUT 必须配置声明 + 用户确认；未知方法 405；声明了但没配回环 503；外网 base 403', async () => {
  const { rt } = makeRouteHost()
  const base = { pluginID: 'dsh-plan-note', routes: ['GET /plugins/dsh-plan-note/state', 'POST /plugins/dsh-plan-note/save'], allowWrite: false, confirmed: false, base: 'http://127.0.0.1:9' }
  // POST 在静态清单里声明了，但配置没允许写 → 403 WRITE_NOT_ENABLED
  const w1 = rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/save', method: 'POST' }, base)
  assert.equal(w1.status, 403)
  assert.equal(w1.json.code, 'WRITE_NOT_ENABLED')
  // 配置允许写，但这一次没用户确认 → 403 WRITE_NEEDS_CONFIRMATION（不静默转发）
  const w2 = rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/save', method: 'POST' }, { ...base, allowWrite: true, confirmed: false })
  assert.equal(w2.status, 403)
  assert.equal(w2.json.code, 'WRITE_NEEDS_CONFIRMATION')
  // 配置允许写 + 用户确认 → 才进 dispatch，而且只发往本机回环
  const w3 = rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/save', method: 'POST' }, { ...base, allowWrite: true, confirmed: true })
  assert.equal(w3.allowed, true)
  assert.equal(w3.dispatch.url, 'http://127.0.0.1:9/plugins/dsh-plan-note/save')
  assert.equal(w3.dispatch.credentials, 'omit')
  // 没声明的 POST 仍然是 404，不会因为方法就放行
  const w4 = rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/delete', method: 'POST' }, { ...base, allowWrite: true, confirmed: true })
  assert.equal(w4.status, 404)
  assert.equal(w4.json.code, 'ROUTE_NOT_DECLARED')
  // PUT / DELETE 没声明 → 404 ROUTE_NOT_DECLARED；DELETE 不在允许方法里 → 405
  assert.equal(rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/state', method: 'PUT' }, base).json.code, 'ROUTE_NOT_DECLARED')
  const del = rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/state', method: 'DELETE' }, base)
  assert.equal(del.status, 405)
  assert.equal(del.json.code, 'METHOD_NOT_ALLOWED')
  assert.match(del.headers['Content-Type'], /json/)
  // 声明了路由但没配本机回环地址 → 503（绝不猜地址）
  const noBase = rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/state', method: 'GET' }, { ...base, base: '' })
  assert.equal(noBase.status, 503)
  assert.equal(noBase.json.code, 'WEB_SERVER_UNCONFIGURED')
  // 配了非回环地址 → 403（不会把请求发到外网，也不会带上 Cookie）
  for (const bad of ['https://api.workbuddy.example.com', 'http://intranet:8080', 'ftp://127.0.0.1:9', '127.0.0.1:9']) {
    const r = rt.routeModel.resolveRoute({ url: '/plugins/dsh-plan-note/state', method: 'GET' }, { ...base, base: bad })
    assert.equal(r.allowed, false, bad)
    assert.equal(r.status, 403, bad)
    assert.equal(r.json.code, 'NON_LOOPBACK_BASE')
  }
  // 路由表归一化：不接受非法条目
  assert.equal(JSON.stringify(rt.routeModel.normalizeRoutes([
    'GET /plugins/x/a', 'POST /plugins/x/b', 'delete /plugins/x/c', '/plugins/x/d',
    'GET relative', 'GET /plugins/x/../y', { method: 'HEAD', path: '/plugins/x/h' }, 'GET /plugins/x/a'
  ])), JSON.stringify([
    { method: 'GET', path: '/plugins/x/a', write: false },
    { method: 'POST', path: '/plugins/x/b', write: true },
    { method: 'GET', path: '/plugins/x/d', write: false },
    { method: 'HEAD', path: '/plugins/x/h', write: false }
  ]))
})

test('4xx / 超时：转发失败回真实 JSON（502 WEB_SERVER_UNREACHABLE / 504 WEB_SERVER_TIMEOUT），不是空回调', async () => {
  const { host, sandbox, rt } = makeRouteHost({ throwOnFetch: 'connect ECONNREFUSED 127.0.0.1:9' })
  await host.openPlugin({
    id: 'dsh-plan-note', title: 'plan-note', entry: 'lib/client.js', source: client('web-page'), view: '', token: 'tok-4xx',
    routes: ['GET /plugins/dsh-plan-note/state'], base: 'http://127.0.0.1:9'
  })
  assert.equal(host.routes().routes.length, 1)
  host.installRouteBridge()
  // 已声明 + 本机回环，但本机没有 webServer 在监听：页面拿到真实 502 JSON，而不是空 / 未定义
  const res = await sandbox.window.fetch('/plugins/dsh-plan-note/state')
  assert.equal(res.status, 502)
  const body = await res.json()
  assert.equal(body.ok, false)
  assert.equal(body.code, 'WEB_SERVER_UNREACHABLE')
  assert.match(body.error, /127\.0\.0\.1:9/)
  // 真 4xx 直通：本机 webServer 自己回 404/401 时，状态码与 body 原样交给页面
  const direct = rt.routeModel.makeResponse(sandbox, { status: 401, headers: { 'Content-Type': 'application/json' }, body: '{"error":"not logged in"}' })
  assert.equal(direct.status, 401)
  assert.equal((await direct.json()).error, 'not logged in')
  // 超时/限制常量与 Swift 侧一致
  assert.equal(rt.routeModel.TIMEOUT_MS, 10000)
  assert.equal(rt.routeModel.MAX_RESPONSE_BYTES, 2 * 1024 * 1024)
  assert.equal(rt.routeModel.MAX_CONCURRENCY, 2)
  assert.equal(JSON.stringify(rt.routeModel.WRITE_METHODS), JSON.stringify(['POST', 'PUT']))
  assert.equal(JSON.stringify(rt.routeModel.READ_METHODS), JSON.stringify(['GET', 'HEAD']))
})

test('Swift：受限兼容层只扫静态清单 / 本机配置，只连本机回环，超时/2MB/并发 2/不转发 Cookie，缺 route 给 JSON 404', () => {
  // 路由只会从静态输入来：package.json dsh.webServer.routes、入口 webServer.get(…)、本机配置 web.routes
  assert.match(webSwift, /static func manifestRoutes\(pkg: \[String: Any\], pluginID: String\) -> \[DSHWebRoute\]/)
  assert.match(webSwift, /"package\.json dsh\.webServer\.routes"/)
  assert.match(webSwift, /static func entryRoutes\(fileURL: URL, pluginID: String\) -> \[DSHWebRoute\]/)
  assert.match(webSwift, /webServer\\s\*\\\.\\s\*\(get\|post\|put\|head\)/)
  assert.match(webSwift, /static func configured\(pluginID: String\)/)
  assert.match(webSwift, /"web"\] as\? \[String: Any\]/)
  // 自有路径白名单：/plugins/<id>/ 与 /api/<id>/ 才算自己的；别的插件 id → 403
  assert.match(webSwift, /path\.hasPrefix\("\/plugins\/\\\(pluginID\)\/"\) \|\| path\.hasPrefix\("\/api\/\\\(pluginID\)\/"\)/)
  assert.match(webSwift, /403, "FORBIDDEN_PLUGIN"/)
  assert.match(webSwift, /"ROUTE_NOT_DECLARED"/)
  assert.match(webSwift, /"REFUSED|webServer 宿主服务，也不会代理任意 URL/)
  // 只读默认 + 写方法要配置声明 + 用户确认
  assert.match(webSwift, /static let readMethods: Set<String> = \["GET", "HEAD"\]/)
  assert.match(webSwift, /static let writeMethods: Set<String> = \["POST", "PUT"\]/)
  assert.match(webSwift, /"WRITE_NOT_ENABLED"/)
  assert.match(webSwift, /"WRITE_NEEDS_CONFIRMATION"/)
  assert.match(webSwift, /requestWriteConfirmation\(route:/)
  assert.match(webSwift, /WRITE_DENIED_BY_USER/)
  assert.match(webView, /bridge\.answerWrite\(false\)/)
  assert.match(webView, /bridge\.answerWrite\(true\)/)
  // 本机回环 / 超时 / 2MB / 并发 2 / 不转发 Cookie、API key
  assert.match(webSwift, /static let maxResponseBytes = 2 \* 1024 \* 1024/)
  assert.match(webSwift, /static let maxConcurrent = 2/)
  assert.match(webSwift, /static let timeout: TimeInterval = 10/)
  assert.match(webSwift, /static let loopbackHosts: Set<String> = \["127\.0\.0\.1", "localhost", "::1"/)
  assert.match(webSwift, /"NON_LOOPBACK_BASE"/)
  assert.match(webSwift, /cfg\.httpShouldSetCookies = false/)
  assert.match(webSwift, /httpCookieAcceptPolicy = \.never/)
  assert.match(webSwift, /req\.httpShouldHandleCookies = false/)
  assert.equal(/forHTTPHeaderField: "(Cookie|Authorization|X-Api-Key)"/.test(webSwift), false, '不能转发 Cookie / Authorization / API key')
  assert.match(webSwift, /"WEB_SERVER_TIMEOUT"/)
  assert.match(webSwift, /"WEB_SERVER_UNREACHABLE"/)
  assert.match(webSwift, /"RESPONSE_TOO_LARGE"/)
  // 路由兼容层接在 scheme handler 上；并且表每次载入都重设
  assert.match(webSwift, /DSHWebRouteCompat\.shared\.handle\(method:/)
  assert.match(webSwift, /DSHWebRouteCompat\.shared\.setTable\(routeTable\)/)
  assert.match(webSwift, /let routeTable = DSHWebRouteScanner\.table\(for: plugin\)/)
  assert.match(webSwift, /"routes": routeTable\.routes\.map/)
  // runtime.js 侧：路由表随每次 openPlugin 重置成 payload 的（没有就是空表）
  assert.match(runtimeSource, /routes: Array\.isArray\(payload\.routes\) \? payload\.routes : \[\]/)
  assert.match(runtimeSource, /ROUTE_NOT_DECLARED/)
  assert.match(runtimeSource, /FORBIDDEN_PLUGIN/)
})
