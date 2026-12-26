// 音频保活（KeepAlive）音频会话失败处理契约
// 背景：用户截图反复出现「[保活] 音频会话失败：未能完成操作。(OSStatus错误 561017449.)」
// 运行（在 MinisKit/ 工程目录）：node --test Tests/PrivateDev/*.test.mjs
import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
const src = file => readFileSync(new URL('../../MinisKit/' + file, import.meta.url), 'utf8')
const k = src('Core/KeepAlive.swift')
const bg = src('Core/BackgroundProtection.swift')
const voice = src('Core/VoiceInput.swift')
const at = (needle, from = 0) => { const i = k.indexOf(needle, from); assert.ok(i >= 0, `KeepAlive.swift 应包含 ${needle}`); return i }

test('561017449 是 AVAudioSessionErrorInsufficientPriority（!pri），不是被吞掉的未知错误', () => {
 // '!pri' = 0x21707269 = 561017449；文档：另一个音频会话优先级更高（如通话）且双方都不允许混音时激活失败。
 assert.equal(parseInt('21707269', 16), 561017449)
 assert.equal(Buffer.from('21707269', 'hex').toString('latin1'), '!pri')
 assert.match(k, /insufficientPriority = 561017449\s*\/\/ '!pri'/)
 assert.match(k, /cannotInterruptOthers = 560557684/)
 assert.match(k, /AVAudioSessionErrorInsufficientPriority|insufficientPriority/)
 assert.match(k, /higher priority than yours/)
 // 归类必须把 '!pri' / '!int' 判成“被占用”，不能报成“成功”或“未知”
 assert.match(k, /case SessionCode\.insufficientPriority, SessionCode\.cannotInterruptOthers:\s*\n\s*return \.occupied/)
 assert.match(k, /enum Failure: Equatable/)
 assert.match(k, /private\(set\) var failure: Failure\?/)
})

test('禁止伪造保活成功：running 只在播放器真的播起来之后才为 true', () => {
 const play = at('guard p.play() else')
 const running = at('running = true')
 assert.ok(play < running, 'running = true 必须晚于 p.play() 成功')
 // 失败路径必须保持 running = false 并记录原因
 const failFn = k.slice(k.indexOf('private func fail('), k.indexOf('private func logFailureOnce'))
 assert.match(failFn, /running = false/)
 assert.match(failFn, /failure = kind/)
 // 会话激活失败立刻 return，绝不继续去置 running
 const catchSession = k.slice(k.indexOf('} catch {', k.indexOf('try session.setActive(true)')), k.indexOf('guard let data = Self.silentWav()'))
 assert.match(catchSession, /fail\(Self\.classify\(error\), error: error\)/)
 assert.match(catchSession, /return/)
 assert.doesNotMatch(catchSession, /running = true/)
 // 状态文案如实反映失败
 assert.match(k, /var statusText: String \{\s*\n\s*if running \{ return "音频保活运行中" \}/)
 assert.match(k, /return "保活未生效：" \+ failure\.text/)
})

test('启动失败不随 refresh 重复重试：指数退避 + 自动重试上限', () => {
 assert.match(k, /private var nextAttemptAt = Date\.distantPast/)
 assert.match(k, /private var failures = 0/)
 assert.match(k, /private static let maxAutomaticRetries = 4/)
 assert.match(k, /private static let maxBackoff: TimeInterval = 60/)
 // start() 里先过退避门，再动音频会话
 const guardBackoff = at('guard Date() >= nextAttemptAt else { return }')
 const setCategory = at('try session.setCategory(.playback')
 assert.ok(guardBackoff < setCategory, '退避检查必须早于 setCategory/setActive')
 // 失败后计算退避时间并只安排有限重试
 const failFn = k.slice(k.indexOf('private func fail('), k.indexOf('private func logFailureOnce'))
 assert.match(failFn, /let delay = min\(Self\.maxBackoff, pow\(2, Double\(min\(failures, 6\)\)\)\)/)
 assert.match(failFn, /nextAttemptAt = Date\(\)\.addingTimeInterval\(delay\)/)
 assert.match(failFn, /scheduleRetry\(after: delay\)/)
 const sched = k.slice(k.indexOf('private func scheduleRetry(after'), k.indexOf('private func scheduleRetryWhileVoiceActive'))
 assert.match(sched, /guard wantsRunning, failures <= Self\.maxAutomaticRetries else \{ return \}/)
 assert.match(sched, /Task\.sleep/)
 // BackgroundProtection.refresh() 会频繁调用 start()：它自己不退避，退避必须由 KeepAlive 负责
 assert.match(bg, /if allowed && audioEnabled \{ KeepAlive\.shared\.start\(\) \}/)
 assert.match(k, /refresh\(\) 会被任务\/热\/内存\/前后台状态频繁触发/)
})

test('同一个失败原因只提示一次，不再每次刷屏', () => {
 assert.match(k, /private var loggedFailure: Failure\?/)
 assert.match(k, /private var loggedAt = Date\.distantPast/)
 assert.match(k, /private static let logQuietInterval: TimeInterval = 300/)
 const logFn = k.slice(k.indexOf('private func logFailureOnce'), k.indexOf('private func scheduleRetry(after'))
 assert.match(logFn, /guard loggedFailure != kind \|\| now\.timeIntervalSince\(loggedAt\) > Self\.logQuietInterval else \{ return \}/)
 // 失败文案必须如实说明“保活未生效”，并带出 OSStatus 码
 assert.match(logFn, /\[保活\] 音频会话未就绪：\\\(kind\.text\)（\\\(detail\)）。保活未生效/)
 assert.match(logFn, /"OSStatus \\\(\$0\)"/)
 // 成功启动才写“已启用”
 assert.match(k, /Console\.shared\.append\(\.output, "\[保活\] 已启用（静音音频）"\)/)
})

test('恢复时合理重试：回前台、中断结束、媒体服务重置、用户重开开关', () => {
 // 中断结束且系统允许恢复
 assert.match(k, /case \.ended:\s*\n\s*guard wantsRunning else \{ return \}/)
 assert.match(k, /options\.contains\(\.shouldResume\) \{ recover\(\) \}/)
 // 媒体服务重置
 assert.match(k, /AVAudioSession\.mediaServicesWereResetNotification/)
 // 回到前台
 assert.match(k, /UIApplication\.willEnterForegroundNotification/)
 // 用户重新打开开关（Prefs.keepAlive 写 UserDefaults）
 assert.match(k, /UserDefaults\.didChangeNotification/)
 assert.match(k, /lastPreference = UserDefaults\.standard\.bool\(forKey: "pref\.keepAlive"\)/)
 const recover = k.slice(k.indexOf('private func recover()'), k.indexOf('private func resetBackoff()'))
 assert.match(recover, /guard wantsRunning, !running else \{ return \}/)
 assert.match(recover, /resetBackoff\(\)/)
 assert.match(recover, /failure = nil/)
 assert.match(recover, /start\(\)/)
 const reset = k.slice(k.indexOf('private func resetBackoff()'), k.indexOf('private func preferenceChanged()'))
 assert.match(reset, /failures = 0/)
 assert.match(reset, /nextAttemptAt = \.distantPast/)
 assert.match(reset, /loggedFailure = nil/)
 // 关闭开关后不留假状态
 const pref = k.slice(k.indexOf('private func preferenceChanged()'), k.indexOf('private func deactivateSession()'))
 assert.match(pref, /wantsRunning = false/)
 assert.match(pref, /failure = nil/)
 // 关闭和打断都要能停干净
 assert.match(k, /func stop\(\) \{\s*\n\s*wantsRunning = false/)
 assert.match(k, /case \.began:\s*\n\s*\/\/[^\n]*\n\s*player\?\.stop\(\)/)
})

test('不影响前台语音输入与播放器：不抢录音会话、不误关别人的会话', () => {
 // 语音输入用 .record/measurement 并自己激活/去激活共享会话
 assert.match(voice, /try session\.setCategory\(\.record, mode: \.measurement, options: \.duckOthers\)/)
 assert.match(voice, /try session\.setActive\(true, options: \.notifyOthersOnDeactivation\)/)
 assert.match(voice, /setActive\(false, options: \.notifyOthersOnDeactivation\)/)
 // 保活：语音录制中不碰会话、不算失败（稍后再试）
 const voiceGuard = at('guard !VoiceInput.shared.recording else {')
 assert.ok(voiceGuard < at('try session.setCategory(.playback'), '语音占用检查必须在 setCategory 之前')
 assert.match(k, /scheduleRetryWhileVoiceActive\(after: 2\)/)
 assert.match(k, /private func scheduleRetryWhileVoiceActive/)
 // 只有自己激活过会话才 deactivate，且语音占用时绝不 deactivate
 assert.match(k, /private var sessionActive = false/)
 const deact = k.slice(k.indexOf('private func deactivateSession()'), k.indexOf('/// 进入后台时申请额外时间'))
 assert.match(deact, /guard sessionActive else \{ return \}/)
 assert.match(deact, /sessionActive = false/)
 assert.match(deact, /guard !VoiceInput\.shared\.recording else \{ return \}/)
 assert.match(k, /sessionActive = true/)
 // 静音保活与用户音乐共存：playback + mixWithOthers（不打断别人的播放）
 assert.match(k, /try session\.setCategory\(\.playback, mode: \.default,\s*\n\s*options: \[\.mixWithOthers\]\)/)
 assert.doesNotMatch(k, /\.duckOthers|interruptSpokenAudioAndMixWithOthers/)
 // 不新增后台权限声明
 assert.match(src('Info.plist'), /<string>audio<\/string>/)
})
