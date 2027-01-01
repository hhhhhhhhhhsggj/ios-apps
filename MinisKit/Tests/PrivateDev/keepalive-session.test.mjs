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
 const device=k.slice(at('final class LumoAudioDevice'))
 assert.match(device,/guard p\.prepareToPlay\(\) else[\s\S]*guard p\.play\(\) else[\s\S]*return \.playing/)
 assert.match(k,/case \.playing:\s*self\.running = true/)
 assert.equal((k.match(/running = true/g)||[]).length,1)
 assert.match(k,/self\.audioEpoch==id[\s\S]*guard self\.eligible else[\s\S]*self\.starting=false/)
 // 失败路径必须保持 running = false 并记录原因
 const failFn = k.slice(k.indexOf('private func fail('), k.indexOf('private func logFailureOnce'))
 assert.match(failFn, /running = false/)
 assert.match(failFn, /failure = kind/)
 // 会话激活失败立刻 return，绝不继续去置 running
 const catchSession=k.slice(k.indexOf('} catch {', k.indexOf('try session.setActive(true)')),k.indexOf('guard let data = Self.silentWav()'))
 assert.match(catchSession,/return \.failed\(\(error as NSError\)\.code,false\)/)
 assert.match(k,/Self\.classify\(error\)/);assert.doesNotMatch(catchSession,/running = true/)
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
 const sched = k.slice(k.indexOf('private func scheduleRetry(after'), k.indexOf('private func recover()'))
 assert.match(sched, /guard wantsRunning, failures <= Self\.maxAutomaticRetries else \{ attemptsSuppressed=true;return \}/)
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

test('恢复仅在系统允许、仍有任务且没有录音时发生',()=>{
 assert.match(k,/case \.began:[\s\S]*?interrupted=true[\s\S]*?invalidatePlayer\(release:false\)/)
 assert.match(k,/case \.ended:[\s\S]*?guard wantsRunning else[\s\S]*?options\.contains\(\.shouldResume\).*recover\(\)[\s\S]*?needsManualResume=true/)
 assert.match(k,/AVAudioSession\.mediaServicesWereResetNotification/)
 assert.match(k,/UserDefaults\.didChangeNotification/)
 assert.match(k,/wantsRunning && foreground && !interrupted && !needsManualResume && !recordingIntent && BackgroundProtection\.shared\.mayPlayAudio/)
 assert.match(k,/private func recover\(\)[\s\S]*?guard wantsRunning, !running else[\s\S]*?guard eligible,!starting else[\s\S]*?resetBackoff\(\); failure = nil; start\(\)/)
 assert.match(k,/if !on \{needsManualResume=false;stop\(\)\}/)
 assert.match(k,/func stop\(\) \{\s*wantsRunning = false/)
 assert.match(k,/failures = 0;attemptsSuppressed=false/);assert.match(k,/nextAttemptAt = \.distantPast/)
 assert.match(k,/self\.audioEpoch==revision, self\.eligible/)
 assert.match(bg,/KeepAlive\.shared\.wantsRunning \|\| KeepAlive\.shared\.running/)
 assert.match(bg,/work && thermal != \.critical && !memoryPressure && !lowPower/)
})
test('保活与麦克风独占权串行管理，不能误关录音，不能在主线程等待音频服务',()=>{
 const device=k.slice(at('final class LumoAudioDevice'))
 assert.doesNotMatch(voice,/setActive\(|setCategory\(/);assert.doesNotMatch(k.slice(0,k.indexOf('final class LumoAudioDevice')),/try\?? .*setActive\(/)
 assert.match(voice,/KeepAlive\.shared\.beginVoice\(\)[\s\S]*acquireVoice\(ticket\)/)
 assert.match(voice,/releaseVoice\(id\);KeepAlive\.shared\.endVoice\(\)/)
 assert.match(device,/guard microphone==nil else/);assert.match(device,/guard microphone==ticket else/)
 assert.match(device,/guard owner==ticket else/);assert.match(device,/guard sessionActive else/)
 assert.match(device,/try session\.setCategory\(\.record,mode:\.measurement,options:\[\.duckOthers\]\)/)
 assert.match(device,/try session\.setCategory\(\.playback, mode: \.default,\s*options: \[\.mixWithOthers\]\)/)
 assert.match(device,/if release && microphone==nil && session\.category == \.playback/)
 assert.match(device,/lane\.async/);assert.doesNotMatch(device,/\.sync\s*\{|\.wait\(/)
 assert.match(src('Info.plist'),/<string>audio<\/string>/)
})
test('前后台只注册一次，并且旧后台任务的过期不能结束新任务',()=>{
 const app=src('MinisKitApp.swift')
 assert.doesNotMatch(app,/BackgroundProtection\.shared\.activate\(|KeepAlive\.shared\.extendOnBackground\(/)
 assert.equal(bg.match(/\.extendOnBackground\(\)/g).length,1)
 assert.match(bg,/guard active != foreground else/);assert.match(k,/self\.taskEpoch==ticket/)
 assert.match(k,/guard bgTask == \.invalid, !foreground, BackgroundProtection\.shared\.work/)
 assert.doesNotMatch(k,/willEnterForegroundNotification/)
})
