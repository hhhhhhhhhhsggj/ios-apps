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
