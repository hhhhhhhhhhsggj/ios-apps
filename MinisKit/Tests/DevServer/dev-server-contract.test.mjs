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

test('静态站点只读 GET/HEAD/OPTIONS、拒绝越界与符号链接、仅 work/Sites', () => {
  // 静态站点方法白名单写死在策略里：只读；方法不允许时 405 并给出 Allow
  assert.match(core, /static let siteAllowed: \[String\] = \["GET", "HEAD", "OPTIONS"\]/)
  assert.match(core, /static let apiReadOnly: \[String\] = \["GET", "HEAD", "OPTIONS"\]/)
  assert.match(core, /guard DevMethodPolicy\.methodAllowed\(request\.method, for: request\.target\) else/)
  assert.match(core, /status: 405, message: "静态站点只支持 GET \/ HEAD \/ OPTIONS", extra: \["Allow": "GET, HEAD, OPTIONS"\]/)
  assert.match(core, /不接受请求体/)
  // 只有 /api/state 与 /api/echo 允许写方法，其它路径（含未知 /api/*）都不给
  assert.match(core, /case \["api", "echo"\], \["api", "state"\]:\s*\n\s*return apiInteractive/)
  assert.match(core, /static let apiInteractive: \[String\] = \["GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"\]/)
  assert.match(core, /static let knownEndpoints: \[String\] = \["\/api\/health", "\/api\/files", "\/api\/state", "\/api\/echo"\]/)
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

test('CORS 只回显白名单内的回环源、永不通配，无公网暴露、无命令/写入/凭据接口', () => {
  // CORS：仅回环源白名单 + 显式回显，绝不下发 * 或 Allow-Credentials
  assert.match(core, /enum DevCORSPolicy/)
  assert.match(core, /guard !lanEnabled else \{ return nil \}/)
  assert.match(core, /guard hostPart == "127\.0\.0\.1" \|\| hostPart == "localhost" \|\| hostPart == "::1" else \{ return nil \}/)
  assert.match(core, /headers\["Access-Control-Allow-Origin"\] = origin/)
  assert.match(core, /headers\["Vary"\] = "Origin"/)
  assert.match(core, /extra\["Access-Control-Allow-Methods"\] = allow/)
  assert.match(core, /extra\["Access-Control-Allow-Headers"\] = DevCORSPolicy\.allowHeaders/)
  assert.match(core, /static let allowHeaders = "Content-Type, X-DevServer-Token, Authorization"/)
  assert.doesNotMatch(core, /Access-Control-Allow-Credentials/)
  // 任何地方都不允许把 CORS 源写成通配符
  assert.doesNotMatch(core + view, /Allow-Origin[^\n]*\*/)
  assert.doesNotMatch(core + view, /allowOrigin\s*[:=]\s*"\*"/)
  assert.doesNotMatch(core, /allowHeaders = "[^"]*\*/)
  assert.doesNotMatch(core, /Access-Control-Allow-Origin[^\n]*\*/)
  // 非回环来源（含局域网模式）拿不到 CORS 头
  assert.match(core, /guard let checked = DevCORSPolicy\.allowedOrigin\(origin, lanEnabled: lanEnabled\) else \{/)
  assert.match(core, /message: "CORS 源不在本机允许列表"/)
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

test('OPTIONS 预检、POST/PUT/PATCH/DELETE 与有限 JSON 请求体解析', () => {
  // 请求体上限与解析入口
  assert.match(core, /static let maxBodyBytes = 16 \* 1024/)
  assert.match(core, /static let jsonContentType = "application\/json"/)
  assert.match(core, /static func parseJSONObject\(body: Data, contentType: String\?\) throws -> \[String: Any\]/)
  // 超限在请求头阶段就 413，不读入内存
  assert.match(core, /throw DevHTTPReject\(status: 413, message: "请求体过大", note: "请求体超过上限"/)
  // 只要 application/json，其它 415；空体/非对象/非法 JSON 都是 400
  assert.match(core, /guard base == jsonContentType else \{\s*\n\s*throw DevBodyError\(status: 415, message: "只接受 application\/json 请求体", note: "Content-Type 不支持"\)/)
  assert.match(core, /message: "只接受 application\/json 请求体（缺少 Content-Type）"/)
  assert.match(core, /throw DevBodyError\(status: 400, message: "JSON 必须是对象", note: "JSON 不是对象"\)/)
  assert.match(core, /throw DevBodyError\(status: 400, message: "JSON 解析失败", note: "JSON 解析失败"\)/)
  assert.match(core, /if !value\.isEmpty && value != "identity"/)
  assert.match(core, /不接受分块传输编码/)
  assert.match(core, /不支持 Expect/)
  // GET/HEAD/OPTIONS/DELETE 一律不接受请求体
  assert.match(core, /static let bodyMethods: Set<String> = \["POST", "PUT", "PATCH"\]/)
  assert.match(core, /guard DevMethodPolicy\.acceptsBody\(request\.method\) else \{\s*\n\s*guard request\.contentLength == 0 else \{\s*\n\s*respondErrorOnQueue\(rec, status: 400, message: "不接受请求体"/)
  assert.match(core, /guard request\.contentLength > 0 else \{\s*\n\s*respondErrorOnQueue\(rec, status: 400, message: "请求体为空，需要 JSON 对象"/)
  // 有限 body 读取：按 Content-Length 收齐、多出的字节直接拒绝、带超时
  assert.match(core, /private func startBodyOnQueue\(_ rec: ConnRecord, request: DevHTTPRequest, leftover: Data\)/)
  assert.match(core, /private func receiveBodyOnQueue\(_ rec: ConnRecord\)/)
  assert.match(core, /private func handleBodyOnQueue\(_ rec: ConnRecord\)/)
  assert.match(core, /if rec\.bodyBuffer\.count \+ data\.count > rec\.bodyExpected \{/)
  assert.match(core, /message: "请求体超出 Content-Length"/)
  assert.match(core, /message: "请求体不完整"/)
  assert.match(core, /static let defaultBodyTimeout: TimeInterval = 5/)
  assert.match(core, /let bodyTimeout: TimeInterval/)
  assert.match(core, /queue\.asyncAfter\(deadline: \.now\(\) \+ bodyTimeout, execute: timer\)/)
  assert.match(core, /note: "请求体超时"/)
  // 请求头 16KB 上限只算头部，同包到达的 body 不算进 431
  assert.match(core, /guard marker\.lowerBound <= DevRequestParser\.maxHeaderBytes else/)
  // OPTIONS 预检：204 + Allow，绝不读 body
  assert.match(core, /private func respondPreflightOnQueue\(_ rec: ConnRecord, request: DevHTTPRequest\)/)
  assert.match(core, /let head = buildHead\(status: 204, contentType: nil, length: 0, extra: extra, corsOrigin: rec\.corsOrigin\)/)
  assert.match(core, /sendOnceOnQueue\(rec, data: Data\(head\.utf8\), status: 204, note: "预检"\)/)
  assert.match(core, /case 204: return "No Content"/)
  assert.match(core, /case 415: return "Unsupported Media Type"/)
  // 预检与 405 都要给出该路径真实允许的方法
  assert.match(core, /let allowed = DevMethodPolicy\.allowedMethods\(for: request\.target\)/)
  assert.match(core, /extra\["Access-Control-Max-Age"\] = "\\\(DevCORSPolicy\.maxAgeSeconds\)"/)
  assert.match(core, /message: "该接口不支持 \\\(request\.method\)"/)
})

test('/api/state 与 /api/echo 是内存里的动态端点，不落盘、不回显敏感值', () => {
  // 路由接入
  assert.match(core, /if segments == \["api", "state"\] \{/)
  assert.match(core, /if segments == \["api", "echo"\] \{/)
  assert.match(core, /private func routeStateOnQueue\(_ rec: ConnRecord, request: DevHTTPRequest, body: DevParsedBody\?\)/)
  assert.match(core, /private func routeEchoOnQueue\(_ rec: ConnRecord, request: DevHTTPRequest, body: DevParsedBody\?\)/)
  // /api/state：GET 读、POST 合并、PUT 替换、PATCH 只改已存在键、DELETE 清空
  assert.match(core, /case "GET", "HEAD":\s*\n\s*respondDataOnQueue\(rec, status: 200, body: jsonData\(statePayload\(\)\)/)
  assert.match(core, /let replaceAll = request\.method == "PUT"/)
  assert.match(core, /let onlyExisting = request\.method == "PATCH"/)
  assert.match(core, /result = try state\.merge\(body\.object, replaceAll: replaceAll, onlyExisting: onlyExisting\)/)
  assert.match(core, /let removed = state\.clear\(\)/)
  assert.match(core, /"storage": "memory"/)
  assert.match(core, /"revision": state\.revision/)
  assert.match(core, /"methods": DevMethodPolicy\.apiInteractive/)
  // 状态仅内存：DevStateStore 里没有任何文件/进程/网络 API
  const store = core.slice(core.indexOf('final class DevStateStore'), core.indexOf('// MARK: - MIME'))
  assert.match(store, /private var values: \[String: DevStateValue\] = \[:\]/)
  assert.match(store, /revision \+= 1/)
  assert.match(store, /guard next\.count <= DevStateStore\.maxKeys else \{/)
  assert.doesNotMatch(store, /FileManager|contentsOf|createFile|write\(|UserDefaults|Process\(|URLSession|posix_spawn/)
  assert.match(core, /static let maxStateKeys = 24/)
  assert.match(core, /static let maxStateValueLength = 256/)
  assert.match(store, /guard DevStateStore\.isValidKey\(key\) else \{/)
  assert.match(store, /message: "状态键非法/)
  assert.match(store, /message: "状态键过多/)
  // /api/echo：只回显请求头名与查询键名，绝不回显任何值
  const echo = core.slice(core.indexOf('private func routeEchoOnQueue'), core.indexOf('private func jsonData'))
  assert.match(echo, /"method": request\.method/)
  assert.match(echo, /"path": request\.target\.normalizedPath/)
  assert.match(echo, /"queryKeys": queryKeys/)
  assert.match(echo, /"headerNames": headerNames/)
  assert.match(echo, /payload\["bodyBytes"\] = body\.byteCount/)
  assert.match(echo, /payload\["body"\] = body\.object/)
  assert.match(echo, /payload\["json"\] = true/)
  assert.doesNotMatch(echo, /headerValues|headerMap|request\.headers\[|queryValues|cookieValue|authorization/i)
  assert.match(core, /guard !cleaned\.isEmpty, cleaned\.lowercased\(\) != "token" else \{ continue \}/)
  // echo/state 都不碰文件系统，也不写日志正文
  assert.doesNotMatch(echo, /FileManager|createFile|write\(|Process\(|URLSession/)
  const logRegion = core.slice(core.indexOf('private func appendLog'), core.indexOf('// MARK: 内部类型'))
  assert.doesNotMatch(logRegion, /bodyBuffer|pendingRequest/)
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
    '303', '401', '403', '405', '431', '503', '超时', '并发上限', 'awaitIdle',
    // 交互式 JSON 端点
    '/api/echo', '/api/state', 'PUT', 'PATCH',
    'access-control-allow-origin', 'access-control-allow-methods', 'Access-Control-Request-Method',
    'http://localhost:5173', 'https://evil.example', 'vary',
    '204', '413', '415', '只接受 application/json', '请求体过大', '请求体超时',
    '"revision"', '"headerNames"', '"queryKeys"', '"storage"'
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
