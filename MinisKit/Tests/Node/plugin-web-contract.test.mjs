// 网页端插件（以真实 npm 包 dsh-cyberegg 0.1.8 为样本）的静态契约测试。
//
// 只读源码文本，不执行、不下载任何第三方包：
//   - 样本事实（2026-12 静态核对 registry.npmjs.org/dsh-cyberegg@0.1.8）：
//       package.json: exports['./client'] = './client.js', dsh.client.platform = 'web',
//                     dsh.client.inject = [@deepseek-ai/dsh-client-ui-conversation, @deepseek-ai/dsh-client-locale]
//       client.js:    window.__ModuleLoader__.load({ id, factory(require) })；只 require('react')；
//                     inject = ['slots','locale']；ctx.locale.register/bind；ctx.get('layout')?.selectPanel?.(null)；
//                     slots.inject('sidebar.panellist', …) + slots.inject('main', …)；
//                     用相对 fetch('/plugins/…' / '/api/…') 读各平台数据（需要宿主 HTTP 路由）
//       index.js:     只导出 apply(ctx)，ctx.inject(['webServer'], …) 注册宿主路由，不注册任何工具
//   我们只验证「本仓库的运行时 / 宿主 / 桥」对这一形状的适配是否到位，夹具是我们自己写的。
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '..', '..')
const read = (...p) => readFileSync(join(repo, ...p), 'utf8')

const runtime = read('MinisKit', 'Resources', 'plugin-runtime', 'runtime.js')
const host = read('MinisKit', 'Resources', 'node', 'dsh-host.mjs')
const webSwift = read('MinisKit', 'Core', 'DSHWeb.swift')
const pageSwift = read('MinisKit', 'Core', 'PluginPage.swift')
const hubSwift = read('MinisKit', 'Views', 'PluginHubView.swift')
const statusSwift = read('MinisKit', 'Views', 'DSHStatusView.swift')
const webViewSwift = read('MinisKit', 'Views', 'DSHWebView.swift')

test('运行时提供面板型插件需要的两个客户端服务：locale 与 layout', () => {
  assert.match(runtime, /AVAILABLE_SERVICES = \['slots', 'sidebarRight', 'sidebarRightTabs', 'locale', 'layout'\]/)
  // locale：register / bind，缺文案时原样返回 key（不编造文案）
  assert.match(runtime, /register: function \(ns, messages\)/)
  assert.match(runtime, /bind: function \(ns\)/)
  assert.match(runtime, /if \(value === undefined\) return String\(key\)/)
  // layout：selectPanel，空 id = 返回对话
  assert.match(runtime, /selectPanel: function \(id\)/)
  assert.match(runtime, /post\(\{ type: 'panel_select', text: key \}\)/)
  // ctx.get('layout') 可用（Cordis 语义：有就拿、没有就 undefined）
  assert.match(runtime, /get: function \(name\) \{/)
})

test('运行时把 main 面板映射成可打开的页面，把 sidebar.panellist 识别成入口', () => {
  assert.match(runtime, /s\.name !== 'main'/)
  assert.match(runtime, /s\.name !== 'sidebar\.panellist'/)
  assert.match(runtime, /(var viewID = |id: )'page:' \+ s\.key/)
  assert.match(runtime, /id: 'entry:' \+ p\.id/)
  assert.match(runtime, /titleText\(meta\.label, pid\)/)
  assert.match(runtime, /if \(view\.alias\)/)
})

test('网页端持久化：WKWebView 用默认（磁盘）数据仓，插件 localStorage 不会每次启动清空', () => {
  assert.match(webSwift, /cfg\.websiteDataStore = \.default\(\)/)
  assert.equal(/cfg\.websiteDataStore = \.nonPersistent\(\)/.test(webSwift), false)
})

test('网页端登记直接扫 package.json，不再依赖 status.json 这个旧缓存', () => {
  assert.match(webSwift, /static func clientEntryOf\(pkg:/)
  assert.match(webSwift, /static func installed\(\) -> \[DSHWebPlugin\]/)
  assert.match(webSwift, /contentsOfDirectory\(at: pluginsDir/)
  assert.match(webSwift, /exp\["\.\/client"\]/)
  // 没有 status.json 记录时，宿主状态单独标成 unknown，而不是让插件消失
  assert.match(webSwift, /case "unknown": return "宿主未扫描"/)
  assert.match(webSwift, /hostState: hostState/)
})

test('宿主没提供的 HTTP 路由如实回 404（插件会显示「未安装 / 读不到」），不是 501 假故障', () => {
  assert.equal(/status: 501/.test(webSwift), false)
  assert.match(webSwift, /"code": "NO_WEB_SERVER"/)
  assert.match(webSwift, /respond\(task, url: url, status: 404, mime: "application\/json; charset=utf-8", body: body\)/)
})

test('layout.selectPanel(null)（返回对话）在 Lumo 里对应真动作：关掉网页端页面', () => {
  assert.match(webSwift, /case "panel_select":/)
  assert.match(webSwift, /if text\.isEmpty \{\s*\n\s*dismiss\(\)/)
})

test('过时的宿主提示已改掉：没有工具不等于坏了，也不再声称不提供 Web 客户端运行时', () => {
  assert.equal(/Lumo 不提供 DSH Web 客户端运行时/.test(host), false)
  assert.equal(/不提供 DSH Web 客户端运行时/.test(webSwift + hubSwift + statusSwift + pageSwift), false)
  assert.match(host, /status\.webOnly = status\.hasClient/)
  assert.match(host, /dsh_web_open/)
  assert.match(host, /插件页/)
  assert.match(host, /webOnly: p\.webOnly === true/)
})

test('「宿主 / 工具」与「网页端」在界面上分开显示，并且都能直接打开已装插件', () => {
  // 宿主页：无工具时的说明改成正常情况，并指向网页端
  assert.match(statusSwift, /只带网页界面的插件（例如 dsh-cyberegg）不会有工具，这是正常的/)
  assert.match(statusSwift, /网页端和宿主半侧互不影响/)
  assert.match(statusSwift, /DSHWebBridge\.shared\.requestOpen/)
  // 插件页 / 插件总览：直接扫描 + 直接打开
  assert.match(pageSwift, /DSHWebRegistry\.installed\(\)/)
  assert.match(pageSwift, /DSHWebBridge\.shared\.requestOpen/)
  assert.match(hubSwift, /DSHWebBridge\.shared\.requestOpen/)
  assert.match(hubSwift, /DSHWebRegistry\.installed\(\)/)
  assert.match(hubSwift, /网页端 · /)
  assert.match(hubSwift, /宿主 · /)
  // 客户端服务清单在界面文案里同步更新
  assert.match(pageSwift, /slots \/ sidebarRight \/ sidebarRightTabs \/ locale \/ layout/)
  assert.equal(/三个客户端服务/.test(pageSwift + statusSwift), false)
})

test('网页端页面（DSHWebScreen）把真实结果、失败原因和边界展开给用户看', () => {
  assert.match(webViewSwift, /插件网页端已真实载入/)
  assert.match(webViewSwift, /插件网页端载入失败/)
  assert.match(webViewSwift, /缺少的客户端服务/)
  assert.match(webViewSwift, /\/plugins\/… \/api\/… 路由会 404/)
})
