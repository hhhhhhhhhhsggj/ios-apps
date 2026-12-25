// 本机开发 HTTP 服务的源码契约测试（不需要 Swift 编译器，纯静态核对）。
// 运行：node --test Tests/DevServer/*.test.mjs
// 行为测试见同目录 DevServerCheck.swift（与 Core/DevHTTPServer.swift 一起用 swiftc 编译）。

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync, existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const root = join(here, '..', '..')
const src = (rel) => readFileSync(join(root, rel), 'utf8')

const core = src('MinisKit/Core/DevHTTPServer.swift')
const view = src('MinisKit/Views/DevServerView.swift')
const check = src('Tests/DevServer/DevServerCheck.swift')
const sideload = src('MinisKit/Sideload/LocalHTTPServer.swift')

test('文件就位，Core 与视图彼此独立且不依赖 App 层', () => {
  assert.ok(existsSync(join(root, 'MinisKit/Core/DevHTTPServer.swift')))
  assert.ok(existsSync(join(root, 'MinisKit/Views/DevServerView.swift')))
  assert.ok(existsSync(join(root, 'Tests/DevServer/DevServerCheck.swift')))
  assert.match(core, /^import Foundation$/m)
  assert.match(core, /^import Network$/m)
  assert.doesNotMatch(core, /import\s+SwiftUI/)
  assert.doesNotMatch(core, /import\s+UIKit/)
  assert.doesNotMatch(core, /\bToolRunner\b|\bMockServer\b/)
  // 只在注释里提到 Sideload/LocalHTTPServer，不能有代码级引用
  assert.doesNotMatch(core, /LocalHTTPServer\s*\.|LocalHTTPServer\.shared|:\s*LocalHTTPServer/)
  assert.doesNotMatch(view, /\bLocalHTTPServer\b|\bMockServer\b/)
  assert.match(view, /struct DevServerView: View/)
  assert.match(view, /init\(\)\s*\{\s*\}/)
  assert.match(view, /DevHTTPServer\.shared\.stop\(\)/)
  // 与侧载安装用的 LocalHTTPServer 独立：不同类名/队列，互不引用
  assert.match(sideload, /final class LocalHTTPServer/)
  assert.doesNotMatch(sideload, /DevHTTPServer/)
  assert.match(core, /final class DevHTTPServer/)
  assert.match(core, /DispatchQueue\(label: "miniskit\.devserver\.state"\)/)
})

test('默认只监听 127.0.0.1，端口可设，不自动启动', () => {
  assert.match(core, /static let defaultPort = 8080/)
  assert.match(core, /requiredLocalEndpoint = \.hostPort\(host: NWEndpoint\.Host\("127\.0\.0\.1"\), port: nwPort\)/)
  assert.match(core, /guard requestedPort == 0 \|\| \(1024\.\.\.65535\)\.contains\(requestedPort\)/)
  assert.match(core, /func start\(port requestedPort: Int = 8080,\s*\n\s*exposure: DevServerExposure = \.loopbackOnly\)/)
  assert.match(core, /static let shared = DevHTTPServer\(\)/)
  // shared 初始化只解析路径，不创建目录、不启动监听
  assert.match(core, /let root = workRoot \?\? DevHTTPServer\.defaultWorkRoot\(\)/)
  // 视图不主动启动；没有 .task/.onAppear 启动调用
  assert.doesNotMatch(view, /\.task\s*\{[^}]*DevHTTPServer\.shared\.start/s)
  assert.doesNotMatch(view, /\.onAppear\s*\{(?:(?!\})[\s\S])*?\.start\(/s)
  assert.match(view, /只有点「启动」才会监听/)
})

test('局域网必须显式确认，且每次启动生成随机令牌与可靠访问控制', () => {
  assert.match(core, /guard confirmed else \{\s*\n\s*throw recordFailure\(\.lanRequiresConfirmation\)/)
  assert.match(core, /DevServerCrypto\.randomHex\(byteCount: 16\)/)
  assert.match(core, /constantTimeEquals/)
  assert.match(core, /x-devserver-token/)
  assert.match(core, /authorization.*bearer/is)
  assert.match(core, /devsrv_session=/)
  assert.match(core, /HttpOnly; SameSite=Strict/)
  assert.match(core, /DevServerNetwork\.isAllowedRemote\(remote\)/)
  assert.match(core, /DevServerNetwork\.isLoopback\(remote\)/)
  assert.match(core, /isPrivateIPv4/)
  assert.match(core, /name\.hasPrefix\("en"\) \|\| name\.hasPrefix\("bridge"\)/)
  // 令牌不持久化
  assert.doesNotMatch(core, /UserDefaults/)
  assert.match(view, /confirmationDialog\("开启局域网访问？"/)
  assert.match(view, /每次启动均需确认/)
})

test('只读 GET/HEAD、拒绝越界与符号链接、仅 work/Sites', () => {
  assert.match(core, /guard request\.method == "GET" \|\| request\.method == "HEAD" else/)
  assert.match(core, /status: 405, message: "只支持 GET \/ HEAD", extra: \["Allow": "GET, HEAD"\]/)
  assert.match(core, /不接受请求体/)
  assert.match(core, /static let siteRootLabel = "work\/Sites"/)
  assert.match(core, /appendingPathComponent\(DevHTTPServer\.sitesFolderName, isDirectory: true\)/)
  assert.match(core, /static func parse\(_ raw: String\)/)
  assert.match(core, /decoded != "\.", decoded != "\.\."/)
  assert.match(core, /拒绝路径越界/)
  assert.match(core, /拒绝编码后的路径分隔符/)
  assert.match(core, /拒绝隐藏文件/)
  assert.match(core, /decoded\.contains\("\/"\) \|\| decoded\.contains\("\\\\"\)/)
  assert.match(core, /kind == S_IFLNK/)
  assert.match(core, /拒绝符号链接/)
  assert.match(core, /canonicalFinal == canonicalRoot \|\| canonicalFinal\.hasPrefix\(canonicalRoot \+ "\/"\)/)
  assert.match(core, /O_RDONLY \| O_NOFOLLOW \| O_CLOEXEC/)
  assert.match(core, /kind == S_IFREG/)
  assert.match(core, /static func checkSiteRoot/)
  assert.match(core, /work\/Sites 不能是符号链接/)
})

test('GET/HEAD、MIME、大文件分块、超时与并发限制', () => {
  assert.match(core, /static let maxHeaderBytes = 16 \* 1024/)
  assert.match(core, /status: 431, message: "请求头过大"/)
  assert.match(core, /static let defaultMaxConcurrency = 6/)
  assert.match(core, /guard records\.count < maxConcurrency else \{\s*\n\s*rejectBusy\(connection\)/)
  assert.match(core, /status: 503/)
  assert.match(core, /static let defaultHeaderTimeout: TimeInterval = 8/)
  assert.match(core, /headerDidTimeOutOnQueue/)
  assert.match(core, /armSendTimerOnQueue/)
  assert.match(core, /static let defaultChunkSize = 256 \* 1024/)
  assert.match(core, /sendNextFileChunkOnQueue/)
  assert.match(core, /Darwin\.read\(rec\.fd, base, want\)/)
  assert.match(core, /rec\.remaining <= 0/)
  assert.match(core, /rec\.conn\.send\(content: chunk, completion: \.contentProcessed/)
  assert.match(core, /"大文件分块流式传输"/)
  assert.match(core, /Accept-Ranges": "none"/)
  assert.match(core, /Cache-Control": "no-cache"/)
  const mime = {
    html: 'text/html; charset=utf-8',
    css: 'text/css; charset=utf-8',
    js: 'text/javascript; charset=utf-8',
    json: 'application/json; charset=utf-8',
    svg: 'image/svg+xml',
    png: 'image/png',
    wasm: 'application/wasm',
  }
  for (const [ext, type] of Object.entries(mime)) {
    assert.match(core, new RegExp(`"${ext}": "${type.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}"`), `MIME ${ext}`)
  }
  assert.match(core, /\?\? "application\/octet-stream"/)
  assert.match(core, /"X-Content-Type-Options": "nosniff"/)
  assert.match(core, /"Referrer-Policy": "no-referrer"/)
  assert.match(core, /"Cross-Origin-Resource-Policy": "same-origin"/)
})

test('无 CORS *、无公网暴露、无命令/写入/凭据接口', () => {
  assert.doesNotMatch(core + view, /Access-Control-Allow-Origin/i)
  assert.doesNotMatch(core + view, /"Access-Control-Allow-[A-Za-z]+"\s*[:=]/)
  assert.doesNotMatch(core, /Process\(|NSTask|posix_spawn|popen|\bsystem\(/)
  assert.doesNotMatch(core, /SecItem|Keychain|kSecClass/)
  assert.doesNotMatch(core, /URLSession|WKWebView|WebKit/)
  assert.doesNotMatch(core, /write\(to:|\.write\(content:|createFileAtPath|\.moveItem|\.removeItem/)
  assert.doesNotMatch(core, /NWListener\(using: params, on: NWEndpoint\.Port\(rawValue: requestedPort\)\)/)
  assert.doesNotMatch(core, /upnp|NAT-PMP|port map/i)
  // 唯一的写文件动作是创建专用 work/Sites 目录（且先校验符号链接）
  const prepare = core.slice(core.indexOf('private func prepareSiteRoot()'), core.indexOf('// MARK: 连接接收与限制'))
  assert.match(prepare, /createDirectory\(at: siteRoot, withIntermediateDirectories: true\)/)
  assert.doesNotMatch(prepare, /createDirectory\(at: workRoot/)
  // 视图只展示与复制，不发网络请求
  assert.doesNotMatch(view, /URLSession|URLRequest|NWConnection/)
})

test('/api/health 与 /api/files 真实状态，日志脱敏', () => {
  assert.match(core, /segments == \["api", "health"\]/)
  assert.match(core, /segments == \["api", "files"\]/)
  assert.match(core, /"bind": lanEnabled \? "lan" : "loopback"/)
  assert.match(core, /"siteReady": DevSiteResolver\.checkSiteRoot\(siteRoot\) == nil/)
  assert.match(core, /"activeConnections": records\.count/)
  assert.match(core, /"maxConcurrency": maxConcurrency/)
  assert.match(core, /"bytesSent": bytesSent/)
  assert.match(core, /DevSiteListing\.list\(siteRoot: siteRoot, maxEntries: 500\)/)
  assert.match(core, /"available": false/)
  assert.match(core, /"entries": \[\] as \[Any\]/)
  // health/files 不返回令牌、绝对路径
  const apiSection = core.slice(core.indexOf('private func routeAPIOnQueue'), core.indexOf('private func jsonData'))
  assert.doesNotMatch(apiSection, /"(token|pairingToken|filePath|absolutePath|siteRootPath)"\s*:/)
  // 日志只写方法/路径/状态/字节/耗时/说明，路径先脱敏
  assert.match(core, /enum DevLogSanitizer/)
  assert.match(core, /if let cut = value\.firstIndex\(of: "\?"\)/)
  assert.match(core, /path: DevLogSanitizer\.path\(path\)/)
  assert.match(core, /func appendLog\(method: String, path: String, status: Int, bytes: Int, ms: Int, note: String\)/)
  const logSection = core.slice(core.indexOf('private func appendLog'), core.indexOf('// MARK: 内部类型'))
  assert.doesNotMatch(logSection, /query|headers|cookie|token/i)
  assert.match(core, /if logs\.count > maxLogs \{\s*\n\s*logs\.removeFirst\(logs\.count - maxLogs\)/)
})

test('行为测试覆盖关键路径，且不扫描/探测真机网络', () => {
  assert.match(check, /DevHTTPServer\(workRoot: work, maxConcurrency: 2, headerTimeout: 0\.4/)
  assert.match(check, /exposure: \.loopbackOnly/)
  assert.match(check, /exposure: \.lan\(confirmed: false\)/)
  assert.match(check, /exposure: \.lan\(confirmed: true\)/)
  for (const needle of [
    '/api/health', '/api/files', '/api/nope', '/leak.txt', '/leakdir/secret.txt', '/.env',
    '/../secret.txt', '/%2e%2e/secret.txt', '/%252e%252e/secret.txt', '/index.html%00.txt',
    'Content-Length: 3', 'evil.example', 'missingHost', 'HEAD', 'POST', 'DELETE', 'OPTIONS',
    '"large.bin"', 'X-DevServer-Token', 'devsrv_session=', 'SameSite=Strict', 'HttpOnly',
    '303', '401', '403', '405', '431', '503', '超时', '并发上限', 'awaitIdle'
  ]) {
    assert.ok(check.includes(needle), `行为测试缺少 ${needle}`)
  }
  // 测试仅连接 127.0.0.1，不使用任何扫描/外部网络工具
  assert.match(check, /inet_addr\("127\.0\.0\.1"\)/)
  assert.doesNotMatch(check, /URLSession|NWBrowser|nmap|curl /)
})

test('重启等待旧 listener 释放，端口冲突明确提示（不伪装成功）', () => {
  assert.match(core, /static let listenerReleaseTimeout: TimeInterval = 2\.5/)
  assert.match(core, /awaitRetiredListenerRelease\(\)/)
  assert.match(core, /private func awaitRetiredListenerRelease\(timeout: TimeInterval = DevHTTPServer\.listenerReleaseTimeout\)/)
  assert.match(core, /private final class ListenerLifecycle/)
  assert.match(core, /func markReleased\(\)/)
  assert.match(core, /func waitForRelease\(timeout: TimeInterval\)/)
  // 等待发生在调用线程而不是状态队列，旧 listener 的取消回调才不会被自己的队列堵住
  assert.match(core, /guard let lifecycle = queue\.sync\(execute: \{ retiredLifecycle \}\) else \{ return \}/)
  assert.match(core, /old\.stateUpdateHandler = \{ \[weak lifecycle\] state in/)
  // 端口冲突：waiting / failed 里的 EADDRINUSE 都要立刻给出 portInUse，而不是等到超时
  assert.match(core, /^    case portInUse\(UInt16\)$/m)
  assert.match(core, /端口 \\\(port\) 已被占用/)
  assert.match(core, /static func isAddressInUse\(_ error: NWError\) -> Bool/)
  assert.match(core, /code == \.EADDRINUSE/)
  assert.match(core, /case \.waiting\(let error\):\s*\n\s*\/\/ 端口被占用时系统会先进入 waiting/)
  assert.match(core, /gate\.signalPortConflict\(\)/)
  assert.match(core, /if gate\.portConflict \{/)
  assert.match(core, /throw recordFailure\(\.portInUse\(UInt16\(clamping: requestedPort\)\)\)/)
  // 运行期 waiting 不再直接丢弃服务：只记录原因，恢复 ready 后清空
  assert.match(core, /private func listenerDidWaitOnQueue\(_ error: NWError\)/)
  assert.match(core, /private func listenerDidRecoverOnQueue\(\)/)
  assert.match(core, /value\.listenerIssue = listenerIssue/)
  assert.match(core, /value\.portConflict = portConflict/)
  // 视图把端口冲突与暂不可用明确显示出来，并区分端口占用/超时文案
  assert.match(view, /snapshot\.portConflict/)
  assert.match(view, /snapshot\.listenerIssue/)
  assert.match(view, /case \.portInUse\(let busyPort\):/)
  assert.match(view, /不会假装连接成功/)
})

test('work/Sites 走持久回环服务器，不再用一次性端口或 loadFileURL', () => {
  assert.match(core, /func siteURL\(relativePath: String\) throws -> URL/)
  assert.match(core, /running \? \(port, lanEnabled, token\) : nil/)
  assert.match(core, /actualPort = try start\(port: DevHTTPServer\.defaultPort, exposure: \.loopbackOnly\)/)
  assert.match(core, /http:\/\/127\.0\.0\.1:\\\(actualPort\)\\\(path\)/)
  const bus = src('MinisKit/Core/BrowserBus.swift')
  assert.match(bus, /static func isLoopbackOrigin\(_ url: URL\) -> Bool/)
  assert.match(bus, /try DevHTTPServer\.shared\.siteURL\(relativePath: path\)/)
  assert.match(bus, /private func openLocalSite\(_ url: URL, reveal show: Bool\)/)
  assert.match(bus, /self\.webView\.loadHTMLString\(Self\.siteErrorHTML\(text\), baseURL: nil\)/)
  // 本地站点不再走短生命周期的 loadFileURL（只有非 Sites 的本地文件预览仍保留）
  assert.match(bus, /func openFile\(_ u: URL, reveal: Bool = true\)/)
})
