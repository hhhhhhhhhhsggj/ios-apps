import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'

const read = p => readFileSync(new URL('../../MinisKit/' + p, import.meta.url), 'utf8')
const app = read('MinisKitApp.swift')
const guard = read('Core/LumoLaunchGuard.swift')
const recovery = read('Views/LumoRecoveryView.swift')
const gate = app.slice(0, app.indexOf('private func handleIncoming'))
const normal = app.slice(app.indexOf('private struct LumoNormalRoot:'))

test('门控先于主树与服务，恢复 UI 无业务依赖', () => {
  assert.match(gate, /launch = LumoLaunchGuard\(\)[\s\S]*WindowGroup \{ LumoLaunchGate\(launch: launch\)/)
  assert.match(gate, /if launch.route == \.normal \{\s*return AnyView\(LumoNormalRoot/)
  assert.match(gate, /if launch.route == \.recovery \{[^}]+setTaskCompleted\(success: false\)/)
  assert.doesNotMatch(gate + guard + recovery, /RootTabView|ChatView|AppState|SideloadStore|GuestKit|MCPServer|KeepAlive|BackgroundProtection|PhoneWatchBridge|ChatEngine|ThemeStore/)
  assert.doesNotMatch(recovery, /\.shared|UserDefaults|@AppStorage|FileManager|\.task\b|\.onAppear/)
  assert.match(recovery, /Button\("暂时仅打开恢复页"\) \{ stay = true \}/)
  assert.match(recovery, /Button\("尝试正常启动", action: retry\)/)
})

test('只写阶段和构建号；仅在解锁且前台时同步写入再挂载，存储失败留在恢复页', () => {
  assert.match(guard, /struct Marker: Codable \{\s*let stage: Stage\s*let build: String\s*\}/)
  assert.match(guard, /\.applicationSupportDirectory/)
  assert.match(guard, /try data.write\(to: url, options: \.atomic\)/)
  assert.doesNotMatch(guard, /UserDefaults|\.documentDirectory|Date\(|print\(/)
  const start = guard.slice(guard.indexOf('func startIfReady'), guard.indexOf('func normalRootAppeared'))
  assert.match(start, /phase == \.active, !LumoShield.shared.locked, !LumoShield.shared.masking/)
  assert.match(start, /route == \.waiting \|\| \(route == \.recovery && manual\)/)
  assert.match(start, /try mark\(\.mounting\)\s*armed = true\s*route = \.normal\s*\} catch \{[^}]*route = \.recovery/)
  assert.equal((gate.match(/manual: true/g) || []).length, 1)
  assert.match(gate, /LumoRecoveryView[^}]*manual: true/)
})

test('根出现后才计稳定期，失活取消，后台只清本次标记，不消费上次中断', () => {
  assert.match(normal, /\.onAppear \{ launch.normalRootAppeared\(phase\)/)
  assert.match(gate, /shield.phase\(p\)\s*launch.phaseChanged\(p\)/)
  assert.match(guard, /func phaseChanged[^}]*guard armed else \{ return \}\s*settle\?\.cancel\(\)/)
  assert.match(guard, /phase == \.background \{\s*finish\(\)\s*\} else if phase == \.active && appeared/)
  assert.match(guard, /Task.sleep\(for: \.seconds\(3\)\) \} catch \{ return \}\s*guard !Task.isCancelled/)
  assert.equal((guard.match(/removeItem/g) || []).length, 1)
  assert.match(guard, /removeItem\(at: Self.markerURL\(\)\)/)
})

test('URL 与恢复页受应用锁保护，单例、环境、审批、工作台及原有标签保留', () => {
  assert.match(gate, /\.onOpenURL[^}]*launch.route != \.recovery, !shield.locked, !shield.masking/)
  assert.match(gate, /launch.route == \.normal, phase == \.active,\s*!shield.locked, !shield.masking else \{ return \}\s*pendingURL = nil\s*handleIncoming\(url\)/)
  assert.match(gate, /launch.route == \.recovery && phase == \.active && !shield.locked && !shield.masking/)
  assert.match(normal, /ai = AppState.shared[\s\S]*RootTabView\(\)[\s\S]*\.environmentObject\(ai\)/)
  assert.equal((normal.match(/\.sheet\(item: activeSheet\)/g) || []).length, 1)
  for (const key of ['BackgroundProtection.shared.configure()', 'PhoneWatchBridge.shared.activate()', 'MCPServer.shared.foregroundChanged(false)', 'LumoWorkHandoffCenter.shared', 'LumoWorkPlanView()', 'AnyView(NavigationStack { ChatView() })']) assert.ok(normal.includes(key), key)
})
