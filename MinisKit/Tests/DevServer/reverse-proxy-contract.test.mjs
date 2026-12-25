// 本机开发服务 · 反代（Trae / WorkBuddy）的源码契约测试（纯静态核对）。
// 运行（在 MinisKit/ 工程目录）：node --test Tests/DevServer/reverse-proxy-contract.test.mjs

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync, existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const root = join(here, '..', '..')
const src = (rel) => readFileSync(join(root, rel), 'utf8')

const server = src('MinisKit/Core/ReverseProxyServer.swift')
const view = src('MinisKit/Views/ReverseProxyView.swift')
const devView = src('MinisKit/Views/DevServerView.swift')
const loginView = src('MinisKit/Views/AccountLoginView.swift')
const codemagic = src('../codemagic.yaml')

test('反代文件就位，独立于 DevHTTPServer 且只监听回环地址', () => {
  for (const rel of ['MinisKit/Core/ReverseProxyServer.swift', 'MinisKit/Views/ReverseProxyView.swift', 'MinisKit/Views/AccountLoginView.swift']) {
    assert.ok(existsSync(join(root, rel)), `缺少 ${rel}`)
  }
  assert.doesNotMatch(server, /DevHTTPServer\.shared|\bDevHTTPServer\s*\(/)
  assert.match(server, /NWParameters\.tcp/)
  assert.match(server, /requiredLocalEndpoint = \.hostPort\(host: NWEndpoint\.Host\("127\.0\.0\.1"\), port: NWEndpoint\.Port\(rawValue: port\)!\)/)
  assert.match(server, /static let defaultPort = 8091|@Published var port: Int = 8091/)
  assert.doesNotMatch(server, /0\.0\.0\.0/)
})

test('目标：Trae / WorkBuddy，配置保存在带文件保护的 DevProxy/config.json', () => {
  assert.match(server, /id: "trae", name: "Trae"/)
  assert.match(server, /id: "workbuddy", name: "WorkBuddy"/)
  assert.match(server, /DevProxy/)
  assert.match(server, /config\.json/)
  assert.match(server, /FileProtectionType\.complete/)
  assert.doesNotMatch(server, /UserDefaults/)
  assert.match(server, /maxBodyBytes = 4 \* 1024 \* 1024/)
  assert.match(server, /maxResponseBytes = 16 \* 1024 \* 1024/)
})

test('路由与转发：/proxy/<id>/<rest> → 上游，POST 可用，额外请求头生效，日志不记查询串', () => {
  assert.match(server, /segs\[0\] == "proxy"/)
  assert.match(server, /let rest = segs\.dropFirst\(2\)\.joined\(separator: "\/"\)/)
  assert.match(server, /req\.httpMethod = method/)
  assert.match(server, /req\.httpBody = body\.isEmpty \? nil : body/)
  assert.match(server, /for \(k, v\) in target\.parsedHeaders \{ req\.setValue\(v, forHTTPHeaderField: k\) \}/)
  assert.match(server, /URLSession\.shared\.dataTask/)
  assert.match(server, /method == "OPTIONS"/)
  // 日志只写方法 / 路径 / 主机，不含 query 与请求头
  const logCall = server.match(/onLog\?\([^\n]+\)/)
  assert.ok(logCall, '应记录请求日志')
  assert.ok(!/query|headers|headersJSON|Authorization/.test(logCall[0]), '日志不应包含查询串或请求头')
})

test('界面入口：本机开发服务 → 本机反代，含启用、上游地址、额外请求头', () => {
  assert.match(devView, /NavigationLink \{\s*ReverseProxyView\(\)/)
  assert.match(devView, /本机反代（Trae \/ WorkBuddy）/)
  assert.match(view, /struct ReverseProxyView: View/)
  assert.match(view, /Toggle\("启用 \\\(t\.name\)", isOn: \$t\.enabled\)/)
  assert.match(view, /TextField\("上游 Base URL/)
  assert.match(view, /TextEditor\(text: \$t\.headersJSON\)/)
  assert.match(view, /store\.endpointURL\(for: t\)/)
  assert.match(view, /store\.start\(\)/)
  assert.match(view, /store\.stop\(\)/)
})

test('云端 Swift 类型检查覆盖反代服务', () => {
  assert.match(codemagic, /Core\/ReverseProxyServer\.swift/)
})

test('账号绑定：打开登录页 → 完成绑定 → Cookie 写入受保护文件并随转发带上', () => {
  assert.match(loginView, /import WebKit/)
  assert.match(loginView, /WKWebView\(frame: \.zero, configuration: config\)/)
  assert.match(loginView, /WKWebsiteDataStore\.default\(\)\.httpCookieStore\.getAllCookies/)
  assert.match(loginView, /store\.bindAccount\(targetID: target\.id, cookies: cookies, host: host\)/)
  assert.match(loginView, /登录并绑定 · \\\(target\.name\)/)
  assert.match(server, /func bindAccount\(targetID: String, cookies: \[HTTPCookie\], host: String\) -> BoundAccount\?/)
  assert.match(server, /cookies-\\\(id\)\.txt/)
  assert.match(server, /FileProtectionType\.complete/)
  assert.match(server, /req\.setValue\(ck, forHTTPHeaderField: "Cookie"\)/)
  assert.match(server, /func unbindAccount\(_ id: String\)/)
  // 日志不打印 Cookie 内容
  assert.doesNotMatch(server, /log\([^\n]*header/)
  // 设置页提供登录入口与解绑
  assert.match(view, /网页登录并绑定 Cookie/)
  assert.match(view, /WorkBuddy OAuth 登录并绑定 Token/)
  assert.match(server, /func beginWorkBuddyLogin\(\) async/)
  assert.match(server, /func completeWorkBuddyLogin\(state: String\) async/)
  assert.match(server, /get-user-resource/)
  assert.match(server, /v2\/plugin\/auth\/token\?state=/)
  assert.match(server, /forHTTPHeaderField: "Authorization"\)/)
  assert.match(view, /store\.unbindAccount\(t\.id\)/)
  assert.match(view, /AccountLoginView\(target: t\)/)
  assert.match(view, /TextField\("登录页 URL/)
})
