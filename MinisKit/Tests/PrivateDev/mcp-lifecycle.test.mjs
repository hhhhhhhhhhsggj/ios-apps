import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

// 本机没有 Swift 编译器，沿用 Tests/PrivateDev 的做法：读 Swift 源码做契约断言。
// 这里只覆盖本机 MCPServer 的防卡顿改造（收包/分帧/解析离开主线程、运行槽位有界回收、
// 界面不查磁盘、忙/失败提示与前台切换）；协议与 17 项白名单仍由 mcp-effort.test.mjs 把关。
const read = p => readFileSync(new URL('../../MinisKit/' + p, import.meta.url), 'utf8')
const srv = read('Core/MCPServer.swift')
const wire = read('Core/MCPWire.swift')
const transport = read('Core/MCPTransport.swift')
const view = read('Views/MCPServerView.swift')

const slice = (text, start, end) => {
  const a = text.indexOf(start)
  const b = text.indexOf(end, a + 1)
  assert.ok(a >= 0 && b > a, `找不到片段：${start} … ${end}`)
  return text.slice(a, b)
}

test('监听、收包、分帧与 JSON 解析都在传输队列，主线程不碰套接字', () => {
  assert.match(transport, /final class MCPTransport/)
  assert.match(transport, /private let queue = DispatchQueue\(label: "lumo\.mcp\.transport", qos: \.userInitiated\)/)
  assert.match(transport, /listener\.start\(queue: self\.queue\)/)
  assert.match(transport, /connection\.start\(queue: queue\)/)
  assert.match(transport, /receive\(minimumIncompleteLength: 1, maximumLength: chunk\)/)
  assert.match(transport, /switch MCPWire\.frame\(link\.buffer, authority: authority, secret: secret\)/)
  assert.match(transport, /let action = MCPWire\.parse\(body\)/)
  assert.match(transport, /let data = response\.data/)
  // MCPServer 自己不再启动连接、收包、分帧或解析 JSON。
  assert.doesNotMatch(srv, /NWConnection|receive\(|MCPWire\.frame|MCPWire\.parse|\.start\(queue:|queue\.sync|\.wait\(/)
  // MCPWire 保持原样，仍然只有 entry 的 frame / parse。
  assert.match(wire, /static func frame\(_ bytes: Data, authority: String, secret: String\) -> Frame/)
  assert.match(wire, /static func parse\(_ data: Data\) -> Action/)
})

test('解析完成先回 MainActor 复核 epoch 与连接身份再派发', () => {
  assert.match(srv, /transport\.deliver = \{ \[weak self\] events in\s*\n\s*Task \{ @MainActor in self\?\.handle\(events\) \}/)
  assert.match(srv, /private func handle\(_ batch: \[MCPTransport\.Event\]\)/)
  assert.match(srv, /case \.state\(let generation, let state\):\s*\n\s*guard generation == epoch else \{ continue \}/)
  assert.match(srv, /case \.opened\(let generation, let key, let peer\):\s*\n\s*guard generation == epoch, endpoint != nil else \{ transport\.close\(key\); continue \}/)
  assert.match(srv, /case \.action\(let generation, let key, let peer, let action\):\s*\n\s*guard generation == epoch, sockets\[key\] == peer else \{ close\(key\); continue \}\s*\n\s*route\(action, key, peer\)/)
  // 连接上限与令牌校验结论都保留在 MCPServer 侧。
  assert.match(srv, /guard sockets\.count < 8 else \{/)
  assert.match(srv, /transport\.adopt\(epoch: generation, authority: authority, secret: secret\)/)
  // 传输层不回头读主线程状态，也没有同步等待。
  assert.doesNotMatch(transport, /MainActor|@Published|MCPServer\.shared|UserDefaults|Keychain|queue\.sync|@unchecked|nonisolated/)
  assert.equal((transport.match(/self\.deliver\?\(/g) || []).length, 1)
})

test('传输层限速、限制缓冲并合并回调，读超时与回包期限有界', () => {
  assert.match(transport, /private let chunk = 65_536/)
  assert.match(transport, /private let maxLinks = 8/)
  assert.match(transport, /private let readSeconds: TimeInterval = 12/)
  assert.match(transport, /private let writeSeconds: TimeInterval = 8/)
  assert.match(transport, /private let holdSeconds: TimeInterval = 480/)
  assert.match(transport, /private let bufferLimit = DevRequestParser\.maxHeaderBytes \+ MCPWire\.bodyLimit \+ 4096/)
  assert.match(transport, /link\.buffer\.append\(part\)/)
  assert.match(transport, /guard link\.buffer\.count <= bufferLimit else \{/)
  assert.match(transport, /guard admit\(\) else \{/)
  assert.match(transport, /burst = min\(24, burst \+ elapsed \* 6\)/)
  assert.match(transport, /now\.timeIntervalSince\(refusalAt\) >= 1/)
  // 一轮队列工作里的事件只排一次主线程回调。
  assert.match(transport, /guard !flushScheduled else \{ return \}/)
  assert.match(transport, /let batch = self\.outbox/)
  // 每条连接只回一个响应，写完即关闭。
  assert.match(transport, /guard !link\.closed, !link\.answered else \{ return \}/)
  assert.match(transport, /var answered = false/)
  // 记录合并：短时间内相同的记录不重复插。
  assert.match(srv, /Date\(\)\.timeIntervalSince\(first\.time\) < 1 \{ return \}/)
})

test('运行槽位在关闭、超时、取消后立刻回收，迟到结果按 token 丢弃', () => {
  assert.match(srv, /private var runToken = UUID\(\)/)
  assert.match(srv, /private func claim\(_ key: UUID, _ peer: String, _ request: Any, _ name: String\) -> UUID/)
  assert.match(srv, /private func releaseSlot\(_ token: UUID\) \{\s*\n\s*guard runToken == token else \{ return \}/)
  assert.match(srv, /private func reclaim\(_ token: UUID, _ key: UUID, reply text: String\?, failure hint: String\?\) \{\s*\n\s*guard runToken == token, running == key else \{ return \}/)
  assert.match(srv, /private func armRunTimer\(_ token: UUID, _ key: UUID, seconds: UInt64\)/)
  assert.match(srv, /guard let self, self\.runToken == token, self\.running == key else \{ return \}/)
  // 连接关闭（含对端 reset）、看门狗超时、界面与客户端取消走同一条回收路径。
  assert.match(srv, /if running == key \{ releaseSlot\(runToken\) \}/)
  assert.match(srv, /func cancelActive\(\) \{\s*\n\s*guard let key = running else \{ return \}/)
  assert.match(srv, /private func cancelRunningFromClient\(\) \{\s*\n\s*guard let key = running else \{ return \}/)
  assert.match(srv, /if running != nil, origin == peer, callID == requestKey\(id\) \{ cancelRunningFromClient\(\) \}/)
  // 迟到的工具结果不记录、不答复、不动新槽位。
  assert.match(srv, /guard self\.epoch == generation, self\.runToken == token, self\.sockets\[key\] != nil, !Task\.isCancelled else \{ return \}/)
  assert.match(srv, /if self\.runToken == token \{ self\.releaseSlot\(token\) \}/)
  // 审批回来后再核对一次，超时/取消之后才到的确认不会执行第二次。
  assert.match(srv, /guard epoch == generation, runToken == token, sockets\[key\] != nil, !Task\.isCancelled,\s*\n\s*tools\.contains\(where:\{ \$0\.name == name \}\), tool\.validate\(args\) != nil else \{ return "error: 权限已变化或调用已取消" \}/)
  // 看门狗上限：声明的 timeout + 60（审批 45 加收尾），其余沿用 420 秒。
  assert.match(srv, /if let requested = args\["timeout"\] as\? Int, requested >= 1 \{ return UInt64\(min\(300, requested\) \+ 60\) \}/)
  assert.match(srv, /return 420/)
  // 每条连接只答复一次，避免多重写。
  assert.match(srv, /answered\.insert\(key\)\s*\n\s*transport\.send\(reply, for: key\)/)
})

test('每次审批只解析一次；过期、后台或非前台都不会放行', () => {
  assert.match(srv, /guard let item = pending, item\.id == id else \{ return \}/)
  assert.match(srv, /let decision = allow && item\.expires > Date\(\) && foreground && UIApplication\.shared\.applicationState == \.active/)
  assert.match(srv, /let continuation = approval; approval = nil; pending = nil\s*\n\s*approvalTimer\?\.cancel\(\); approvalTimer = nil\s*\n\s*continuation\?\.resume\(returning:decision\)/)
  assert.equal((srv.match(/\.resume\(returning:/g) || []).length, 1)
  assert.match(srv, /guard !Task\.isCancelled, pending == nil, foreground else \{ return false \}/)
  // 仍然逐次审批：批准检查在 perform 之前，参数与权限在批准之后复查。
  assert.ok(srv.indexOf('guard await ask(item)') < srv.indexOf('return await perform(tool,'))
  assert.ok(srv.indexOf('tool.validate(args)') > srv.indexOf('guard await ask(item)'))
})

test('前台切换只清理未完成的连接与待确认请求，不自动启停、不轮换令牌', () => {
  const start = srv.indexOf('func foregroundChanged')
  assert.ok(start > 0, '缺少 foregroundChanged')
  assert.match(srv.slice(Math.max(0, start - 300), start), /@MainActor\s*$/)
  const body = slice(srv, 'func foregroundChanged', '// MARK: 传输队列回调')
  assert.match(body, /func foregroundChanged\(_ active: Bool\)/)
  assert.match(body, /foreground = active/)
  // 切后台：待确认的审批立刻拒绝，未收完的连接关闭。
  assert.match(body, /if let pending \{ resolve\(pending\.id, allow:false\) \}/)
  assert.match(body, /for key in Array\(sockets\.keys\) where key != running && !answered\.contains\(key\) \{ close\(key\) \}/)
  // 回前台：过期审批直接作废，不再弹。
  assert.match(body, /if let pending, pending\.expires <= Date\(\) \{ resolve\(pending\.id, allow:false\) \}/)
  // 不自动开服务、不停止监听、不换令牌，也不自己切线程或读系统状态。
  assert.doesNotMatch(body, /\bstart\(|stop\(\)|randomHex|secret =|endpoint =|Task\s*\{|DispatchQueue|UIApplication|inactive/)
})

test('界面渲染不查磁盘模型，模型探测放到后台', () => {
  const tools = slice(srv, 'var tools: [MCPTool]', 'var tokenForCopy')
  assert.match(tools, /MCPTool\.catalog\(grants:grants, model: !modelID\.isEmpty && modelReady\)/)
  assert.doesNotMatch(tools, /fileURL|LocalModelStore|FileManager|nodeSource/)
  assert.match(srv, /func refreshModel\(\)/)
  assert.match(srv, /await Task\.detached\(priority:\.utility\) \{ \(\) -> Bool in\s*\n\s*guard let url = LocalModelKit\.safeChild\(named: file, in: directory\)/)
  assert.match(srv, /guard let self, !Task\.isCancelled, self\.modelID == id else \{ return \}/)
  assert.match(srv, /if self\.modelReady != ready \{ self\.modelReady = ready \}/)
  // 视图 body 不再碰磁盘或模型路径；授权/模型变化时才重新探测。
  const body = slice(view, 'var body: some View', 'private func copy')
  assert.doesNotMatch(body, /fileURL|FileManager|fileExists|contentsOf|LocalModelKit|Task\.detached/)
  assert.match(body, /\.onAppear \{ server\.refreshModel\(\) \}/)
  assert.match(body, /\.onChange\(of: store\.entries\) \{ _, _ in server\.refreshModel\(\) \}/)
})

test('忙碌与失败有明确提示，并提供取消当前调用的按钮', () => {
  assert.match(srv, /@Published private\(set\) var failure = ""/)
  assert.match(srv, /failure = "正在处理 \\\(activeTool \?\? "其他调用"\)，新的请求已拒绝；可在本页取消当前调用"/)
  assert.match(srv, /note\("tools\/call", "忙碌 · 已有调用"\)/)
  assert.match(srv, /if result\.hasPrefix\("error:"\) \{ self\.failure = /)
  assert.match(view, /if let name = server\.activeTool \{\s*\n\s*HStack\(spacing: 8\) \{\s*\n\s*ProgressView\(\)\.controlSize\(\.small\)/)
  assert.match(view, /Button\("取消", role:\.cancel\) \{ server\.cancelActive\(\) \}/)
  assert.match(view, /if !server\.failure\.isEmpty \{ Text\(server\.failure\)\.font\(\.footnote\)\.foregroundStyle\(Color\.orange\) \}/)
  assert.match(view, /else if server\.pending != nil \{\s*\n\s*Label\("等待你在 Lumo 确认本次调用"/)
  // 审批面板仍只由用户点击决定，没有自动放行或隐藏的延时确认。
  assert.match(view, /Button\("拒绝",role:\.cancel\) \{ MCPServer\.shared\.resolve\(request\.id,allow:false\) \}/)
  assert.match(view, /Button\("允许这一次"\) \{ MCPServer\.shared\.resolve\(request\.id,allow:true\) \}/)
  assert.doesNotMatch(view, /\.onAppear[^\n]*resolve|asyncAfter|Task\.sleep/)
})

test('传输层保留局域网主机校验与单绑定，令牌仍只在用户手动开始时生成', () => {
  assert.match(transport, /guard case \.hostPort\(let host, _\) = connection\.endpoint else \{ connection\.cancel\(\); return \}/)
  assert.match(transport, /guard DevServerNetwork\.isLoopback\(peer\) \|\| \(allowLAN && DevServerNetwork\.isPrivateIPv4\(peer\)\) else \{ connection\.cancel\(\); return \}/)
  assert.doesNotMatch(transport, /UserDefaults|Keychain|\.anyInterface|\.ipv4\(\.any\)/)
  assert.equal((srv.match(/randomHex\(byteCount:32\)/g) || []).length, 1)
  assert.match(srv, /transport\.start\(listener: l, epoch: generation, allowLAN: lanConfirmed\)/)
  assert.match(srv, /epoch = UUID\(\); listener\?\.cancel\(\); listener = nil/)
  assert.match(srv, /endpoint = nil; secret = ""; authority = ""; bindIP = ""/)
  assert.match(srv, /transport\.stop\(\)/)
})
