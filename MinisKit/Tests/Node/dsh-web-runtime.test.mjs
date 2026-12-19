// DSH 网页端运行时（Resources/plugin-runtime/runtime.js）的 Node 测试。
// 运行：node --test Tests/Node/*.test.mjs
//
// 只跑我们自己写的夹具（Tests/Node/fixtures/web-*），不执行任何下载来的第三方市场包。
// 用 vm 起一个假 window + 假 React/ReactDOM，验证：真实加载契约、inject 判定、服务访问报错、
// 注册收集、视图（页面调起）映射、渲染边界、清理、以及「不联网」。

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import vm from 'node:vm'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '..', '..')
const runtimeFile = join(repo, 'MinisKit', 'Resources', 'plugin-runtime', 'runtime.js')
const htmlFile = join(repo, 'MinisKit', 'Resources', 'plugin-runtime', 'index.html')
const fixtures = join(here, 'fixtures')
const runtimeSource = readFileSync(runtimeFile, 'utf8')

const client = (name) => readFileSync(join(fixtures, name, 'lib', 'client.js'), 'utf8')

/** 起一个隔离的 window 环境（没有 document，所以运行时不会自动 boot） */
function makeRuntime() {
  const sandbox = { console }
  sandbox.window = {}
  sandbox.window.window = sandbox.window
  vm.createContext(sandbox)
  vm.runInContext(runtimeSource, sandbox, { filename: 'runtime.js' })
  return { runtime: sandbox.window.DSHWebRuntime, win: sandbox.window }
}

function makeHost(rt, win) {
  const messages = []
  const logs = []
  class Component {
    constructor(props) { this.props = props || {} }
    setState() {}
  }
  const React = {
    version: '18.3.1-fixture',
    Fragment: 'Fragment',
    Component,
    createElement: (type, props, ...children) => ({ $$el: true, type, props, children })
  }
  const ReactDOM = {
    version: '18.3.1-fixture',
    createRoot: (el) => ({
      render(node) { el.__node = node },
      unmount() { el.__node = null }
    })
  }
  const stage = {
    __node: null,
    children: [],
    replaceChildren() { this.children = []; this.__node = null },
    appendChild(n) { this.children.push(n) }
  }
  const host = rt.createHost({
    React,
    ReactDOM,
    primitives: {},
    stage,
    doc: null, // 没有 document：跳过 DOM 版 chooser，其余的注册/调起逻辑照常测
    global: win,
    post: (m) => messages.push(m),
    log: (l) => logs.push(l)
  })
  return { host, messages, logs, stage }
}

const load = async (host, name, view) => {
  const json = await host.openPlugin({
    id: name,
    title: name,
    entry: 'lib/client.js',
    source: client(name),
    view: view || ''
  })
  return JSON.parse(json)
}

test('真实 DSH 网页端插件的契约：__ModuleLoader__ + apply(ctx) + inject 注册与视图映射', async () => {
  const { runtime, win } = makeRuntime()
  const { host, messages } = makeHost(runtime, win)
  const r = await load(host, 'web-plan-note')

  assert.equal(r.ok, true, r.error)
  assert.equal(r.module, 'apply')
  assert.deepEqual(r.declaredInject, ['slots', 'sidebarRight', 'sidebarRightTabs'])
  assert.deepEqual(r.services, ['slots', 'sidebarRight', 'sidebarRightTabs', 'locale', 'layout'])
  // 注册收集：一个右侧栏标签类型 + 两个插槽
  assert.equal(r.tabs.length, 1)
  assert.equal(r.tabs[0].kind, 'plan-note')
  assert.equal(r.tabs[0].title, '计划批注')
  const slotNames = r.slots.map((s) => s.name + (s.key ? '#' + s.key : '')).sort()
  assert.deepEqual(slotNames, ['conversation.composer', 'sidebar.right.pane.tab#plan-note'])
  // ctx.inject(['sidebarRight'], …) 里调用的 openTab 被记下来，且不伪造别的能力
  assert.deepEqual(r.openTabs, ['plan-note'])

  // 视图映射：侧栏标签页可独立打开；只依赖 DSH 会话数据的插槽标成不可独立渲染并给原因
  const pane = r.views.find((v) => v.id === 'tab:plan-note')
  assert.ok(pane, JSON.stringify(r.views))
  assert.equal(pane.kind, 'pane')
  assert.equal(pane.openable, true)
  const composer = r.views.find((v) => v.kind === 'slot')
  assert.ok(composer)
  assert.equal(composer.id, 'slot:conversation.composer')
  assert.equal(composer.openable, false)
  assert.match(composer.reason, /pendingInteraction/)
  // 只有一个可打开视图 → 载入后自动调起它（真实加载后直接把界面显示出来）
  assert.equal(r.activeView, 'tab:plan-note')
  assert.ok(messages.some((m) => m.type === 'view_opened' && m.view === 'tab:plan-note'))
})

test('面板型插件（dsh-cyberegg 0.1.8 的注册形状）：locale + main 面板 + 侧栏入口 → 可直接打开', async () => {
  const { runtime, win } = makeRuntime()
  const { host, messages } = makeHost(runtime, win)
  const r = await load(host, 'web-panel-page')

  assert.equal(r.ok, true, r.error)
  assert.deepEqual(r.declaredInject, ['slots', 'locale'])
  assert.deepEqual(r.localeNamespaces, ['fixture-panel'])

  // main 插槽 → 可打开的整页面，标题来自 sidebar.panellist 的 label()（由插件自己的文案给出）
  const page = r.views.find((v) => v.id === 'page:panel-fixture')
  assert.ok(page, JSON.stringify(r.views))
  assert.equal(page.kind, 'page')
  assert.equal(page.title, '面板')
  assert.equal(page.openable, true)

  // sidebar.panellist 只是入口按钮：识别为入口，并指向对应的 main 面板
  const entry = r.views.find((v) => v.id === 'entry:panel-fixture')
  assert.ok(entry, JSON.stringify(r.views))
  assert.equal(entry.kind, 'entry')
  assert.equal(entry.openable, true)

  // 只有一个真正可渲染的页面 → 载入后自动调起它
  assert.equal(r.activeView, 'page:panel-fixture')
  assert.ok(messages.some((m) => m.type === 'view_opened' && m.view === 'page:panel-fixture'))

  // 从侧栏入口也能调起同一个面板（别名解析）
  const viaEntry = JSON.parse(host.openView('entry:panel-fixture'))
  assert.equal(viaEntry.ok, true, viaEntry.error)
  assert.equal(viaEntry.view, 'page:panel-fixture')
  assert.equal(viaEntry.kind, 'page')
  assert.equal(viaEntry.title, '面板')
})

test('locale / layout：t() 只用插件自己的文案，缺文案原样返回；selectPanel(null) 表示返回对话', async () => {
  const { runtime, win } = makeRuntime()
  const { host, messages } = makeHost(runtime, win)
  const source = `
    window.__ModuleLoader__.load({ id: 'svc', factory(require) {
      const React = require('react')
      return {
        inject: ['locale', 'layout'],
        apply(ctx) {
          ctx.locale.register('ns', { zh: { hello: '你好 {name}', only: '只有中文' }, en: { hello: 'hi {name}' } })
          const t = ctx.locale.bind('ns')
          const unbound = ctx.locale.bind('not-registered')
          window.__svcOut = [t('hello', { name: '世界' }), t('only'), t('nope'), unbound('nope')]
          window.__layoutKind = typeof ctx.get('layout').selectPanel
          ctx.get('layout').selectPanel(null)
        }
      }
    }})`
  const r = JSON.parse(await host.openPlugin({ id: 'svc', title: 'svc', entry: '', source, view: '' }))
  assert.equal(r.ok, true, r.error)
  assert.deepEqual(Array.from(win.__svcOut), ['你好 世界', '只有中文', 'nope', 'nope'])
  assert.equal(win.__layoutKind, 'function')
  assert.equal(r.selectedPanel, '')
  assert.ok(messages.some((m) => m.type === 'panel_select' && m.text === ''))
})

test('页面调起：openView 渲染已注册视图，不可渲染的插槽如实报原因', async () => {
  const { runtime, win } = makeRuntime()
  const { host, stage } = makeHost(runtime, win)
  await load(host, 'web-plan-note')

  // 自动调起后 stage 上有渲染出来的元素（走 ReactDOM.createRoot().render）
  assert.ok(stage.__node && stage.__node.$$el, '视图应该被渲染到 stage')

  const opened = JSON.parse(host.openView('tab:plan-note'))
  assert.equal(opened.ok, true, opened.error)
  assert.equal(opened.kind, 'pane')
  assert.equal(opened.title, '计划批注')

  const refused = JSON.parse(host.openView('slot:conversation.composer'))
  assert.equal(refused.ok, false)
  assert.match(refused.error, /pendingInteraction/)

  const unknown = JSON.parse(host.openView('slot:nope'))
  assert.equal(unknown.ok, false)
  assert.match(unknown.error, /没有注册视图/)

  // 关闭视图后 stage 被清掉
  JSON.parse(host.closeView())
  assert.equal(stage.__node, null)
})

test('缺客户端服务：调用 apply 之前就停下，并说出缺什么（不伪造 webServer）', async () => {
  const { runtime, win } = makeRuntime()
  const { host } = makeHost(runtime, win)
  const r = await load(host, 'web-needs-service')

  assert.equal(r.ok, false)
  assert.deepEqual(r.needs, ['webServer'])
  assert.match(r.error, /webServer/)
  assert.match(r.error, /slots \/ sidebarRight \/ sidebarRightTabs/)
  assert.equal(win.__lumoNeedsServiceApplied, undefined, '注入不满足时不应该执行 apply')
  assert.equal(r.views.length, 0)
})

test('没 inject 就取服务属性 → 按 Cordis 语义抛 without inject', async () => {
  const { runtime, win } = makeRuntime()
  const { host } = makeHost(runtime, win)
  const r = await load(host, 'web-no-inject')

  assert.equal(r.ok, false)
  assert.match(r.error, /apply\(ctx\) 抛错/)
  assert.match(r.error, /cannot get property "sidebarRightTabs" without inject/)
})

test('factory 抛错 / ESM 源码 / 非模块脚本 → 失败原因能看懂', async () => {
  const { runtime, win } = makeRuntime()
  const { host } = makeHost(runtime, win)

  const broken = await load(host, 'web-broken')
  assert.equal(broken.ok, false)
  assert.match(broken.error, /模块 factory 执行失败/)
  assert.match(broken.error, /fixture factory 故意失败/)

  const esm = await load(host, 'web-esm')
  assert.equal(esm.ok, false)
  assert.match(esm.error, /ESM 模块|没有调用 window\.__ModuleLoader__\.load/)

  // 根本不是 __ModuleLoader__ 产物的普通脚本
  const json = JSON.parse(await host.openPlugin({
    id: 'plain', title: 'plain', entry: '', source: 'window.__notALoader = 1', view: ''
  }))
  assert.equal(json.ok, false)
  assert.match(json.error, /没有调用 window\.__ModuleLoader__\.load/)
})

test('兼容形态：没有 apply(ctx)，导出 React 页面组件（Page/App/default）', async () => {
  const { runtime, win } = makeRuntime()
  const { host, stage } = makeHost(runtime, win)
  const r = await load(host, 'web-page')

  assert.equal(r.ok, true, r.error)
  assert.equal(r.module, 'react-page')
  assert.deepEqual(r.exports, ['default'])
  assert.equal(r.views.length, 1)
  assert.equal(r.views[0].id, 'page')
  assert.equal(r.views[0].openable, true)
  // 只有 page 这一个视图 → 自动调起
  assert.equal(r.activeView, 'page')
  assert.ok(stage.__node && stage.__node.$$el)
})

test('重新载入会先清理上一个插件（注册 disposer 被调用）', async () => {
  const { runtime, win } = makeRuntime()
  const { host } = makeHost(runtime, win)

  await load(host, 'web-plan-note')
  assert.equal(win.__lumoFixtureTabDisposed, undefined)

  await load(host, 'web-page')
  assert.equal(win.__lumoFixtureTabDisposed, 1, '换插件时必须调用上一个插件注册的清理函数')
  assert.equal(win.__ModuleLoader__ !== undefined, true)
})

test('运行时与页面不联网：没有远程脚本、没有 fetch/http 地址', () => {
  const html = readFileSync(htmlFile, 'utf8')
  for (const source of [runtimeSource, html]) {
    assert.equal(/https?:\/\//.test(source), false, '运行时资源里不能出现 http(s) 地址')
    assert.equal(/\bfetch\s*\(/.test(source), false, '网页端宿主不应该发起网络请求')
  }
  // 只从本地包加载 react / react-dom / primitives
  for (const name of ['react.js', 'react-dom.js', 'primitives.js', 'runtime.js']) {
    assert.ok(html.includes('src="' + name + '"'), 'index.html 缺少本地脚本 ' + name)
  }
  assert.equal(/<script[^>]+src="[^"]*\/\//.test(html), false, 'index.html 不能引用远程脚本')
})

test('工具名边界：网页端桥的工具都以 dsh_web_ 开头、只接受 ID 不接受代码', () => {
  const swift = readFileSync(join(repo, 'MinisKit', 'Core', 'DSHWeb.swift'), 'utf8')
  const names = [...swift.matchAll(/ToolSpec\(name: "([^"]+)"/g)].map((m) => m[1]).sort()
  assert.deepEqual(names, ['dsh_web_close', 'dsh_web_list', 'dsh_web_open', 'dsh_web_status'])
  for (const n of names) assert.ok(n.startsWith('dsh_web_'))
  // open 的参数只有 plugin / view，没有任何脚本/代码参数键
  const openBlock = swift.slice(swift.indexOf('ToolSpec(name: "dsh_web_open"'), swift.indexOf('ToolSpec(name: "dsh_web_status"'))
  const paramsBlock = openBlock.slice(openBlock.indexOf('parameters: ['), openBlock.indexOf('required:'))
  const paramNames = [...paramsBlock.matchAll(/"([a-zA-Z_]+)":\s*\[\s*"type"/g)].map((m) => m[1]).sort()
  assert.deepEqual(paramNames, ['plugin', 'view'])
  for (const banned of ['code', 'script', 'source', 'js', 'javascript', 'eval']) {
    assert.equal(paramNames.includes(banned), false, 'dsh_web_open 不能有 ' + banned + ' 参数')
  }
})
