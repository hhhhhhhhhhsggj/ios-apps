import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
const src = file=>readFileSync(new URL('../../MinisKit/'+file,import.meta.url),'utf8')
const tools=src('Core/Tools.swift')
const linux=tools.slice(tools.indexOf('case "linux_exec":'),tools.indexOf('case "console_exec":'))
test('全权限 Linux 不再二次申请，仍排除子任务和取消状态',()=>{
 assert.match(linux,/RunScope.child == nil/); assert.match(linux,/!Task.isCancelled, ToolAccess.level == 2/)
 assert.match(linux,/AlpineSession.shared.run/); assert.doesNotMatch(linux,/AskBus|\.ask\(/)
 assert.match(src('Views/ToolInspector.swift'),/needed > 0 && spec.name != "linux_exec"/)
})
test('非完全权限不提供 Linux 工具；子任务不得越权',()=>{
 assert.match(src('Core/ToolAccess.swift'),/name == "linux_exec".*return 2/)
 assert.match(src('Core/AgentAudit.swift'),/escalationBlocked[^\n]*"linux_exec"/)
 assert.match(tools,/ToolAccess.level >= needed/)
 assert.match(src('Views/AlpineTerminalView.swift'),/guard permission == 2/)
})
test('导入备份不能写入运行权限和后台开关',()=>{
 const data=src('Core/BackupManager.swift');const line=data.split('\n').find(l=>l.includes('let presentation:'))
 assert.ok(line); assert.doesNotMatch(line,/permLevel|keepAlive|location|devserver/)
 assert.match(data,/for \(k, v\) in prefs where presentation.contains\(k\)/)
})
test('音频与低精度定位必须显式启用，低负载自动停止',()=>{
 const p=src('Core/BackgroundProtection.swift');const plist=src('Info.plist')
 assert.match(plist,/<string>audio<\/string>/);assert.match(plist,/<string>location<\/string>/)
 assert.match(p,/requested = false/);assert.match(p,/work && thermal != .critical/)
 assert.match(p,/stopUpdatingLocation/);assert.match(p,/kCLLocationAccuracyThreeKilometers/)
 assert.doesNotMatch(p,/requestAlwaysAuthorization/)
})
test('交换限制于用户授权目录、不覆盖原文件；本地聊天不降级云端',()=>{
 const ui=src('Views/MinisExchangeView.swift');assert.match(ui,/startAccessingSecurityScopedResource/);assert.match(ui,/stopAccessingSecurityScopedResource/)
 assert.match(ui,/!fm.fileExists\(atPath:target.path\)/);assert.match(ui,/isSymbolicLink != true/)
 const llm=src('Views/LocalModelHub.swift');assert.doesNotMatch(llm,/URLSession|LLMService\.shared/);assert.match(llm,/engine.generate/)
})
