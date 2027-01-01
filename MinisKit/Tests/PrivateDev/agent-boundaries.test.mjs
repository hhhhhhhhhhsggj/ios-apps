import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
const src=f=>readFileSync(new URL('../../MinisKit/'+f+'.swift',import.meta.url),'utf8')
const core=f=>src('Core/'+f)
const policy=core('LumoAgentPolicy'), tools=core('Tools'), chat=src('Views/ChatView')

test('local mode restricts tool disclosure and execution; denied names include untrusted plugins',()=>{
 const selected=new Set([...policy.split('localTools: Set<String> = [')[1].split(']')[0].matchAll(/"(\w+)"/g)].map(m=>m[1]));
 for (const n of ['fs_list','fs_read','pdf_text','ocr','linux_status','skill_read']) assert.ok(selected.has(n))
 for (const n of ['fs_write','python_exec','remote_mcp_call','web_search','browser_text','linux_exec','guestkit_exec','open_url','install_app','spawn_subagent','plugin_example']) assert.ok(!selected.has(n))
 assert.match(tools,/specs.filter \{ LumoAgentPolicy.permit\(\$0.name\)/)
 const run=tools.slice(tools.indexOf('func run(name: String,'),tools.indexOf('private func dispatch'))
 assert.ok(run.indexOf('guard LumoAgentPolicy.permit(name)')>=0 && run.indexOf('guard LumoAgentPolicy.permit(name)')<run.indexOf('journal.reserve(paths)'))
 assert.match(run,/guard !Task.isCancelled, LumoAgentPolicy.permit\(name\)/)
})
test('all model HTTP paths and remote MCP transport recheck offline policy',()=>{
 let count=0
 for(const f of ['LLM','LLMStream','EffortProbe']){
  const t=core(f);for(const m of t.matchAll(/try await session\.(data|bytes)\(for:/g)){
   assert.match(t.slice(m.index-120,m.index),/try LumoAgentPolicy\.requireNetwork\(\)/,f); count++
  }
 }
 assert.equal(count,9);assert.match(core('LumoRemoteMCP'),/guard !LumoAgentPolicy.localOnly else/)
 assert.match(chat,/if LumoAgentPolicy.localOnly && reviewer.kind != .localGGUF/)
 assert.match(chat,/guard engine.permitsChat\(st\) else[\s\S]*?pendingImage=nil/)
 assert.ok((core('GroupEngine').match(/if LumoAgentPolicy.localOnly/g)||[]).length>=3)
})
test('destructive effects require approval and checks after suspension',()=>{
 for(const t of ['fs_delete','fs_move','share_file','http_request','browser_click','clipboard','plugin_write']) assert.ok(policy.includes('"'+t+'"'))
 assert.match(tools,/let mandatory = risk != nil && LumoAgentPolicy.protectEffects/)
 assert.match(tools,/guard answer == "确认执行"[\s\S]*?currentID == owner[\s\S]*?isCancelled[\s\S]*?await dispatch/)
 assert.match(core('AskBus'),/withTaskCancellationHandler[\s\S]*pending\?\.id == q.id/)
})
test('manual endpoints authenticate before read-only dispatch and filter grants',()=>{
 const w=core('MCPWire'), server=core('MCPServer');assert.ok(w.indexOf('constantTimeEquals')>0 && w.indexOf('constantTimeEquals')<w.indexOf('return .manual(manual)'))
 assert.match(w,/Manual: String \{ case schema = "\/schema", skill = "\/skill"/)
 assert.match(w,/words\[0\] == "GET"[\s\S]*?split.upperBound == bytes.endIndex/)
 const manual=server.split('case .manual(let kind):')[1].split('case .cancel(let id):')[0]
 assert.match(manual,/guard foreground, !LumoShield.shared.locked/);assert.match(manual,/let entries = tools/)
 assert.doesNotMatch(manual,/invoke\(|secret|tokenForCopy|\.dispatch\(|Keychain|\.perform\(/)
 assert.match(core('MCPTool'),/!LumoToolToggles.disabled.contains\(item.name\)/)
})
test('workbench navigation remains local and opt-in',()=>{
 const t=src('Views/LumoAgentWorkbench');for(const n of ['LumoTaskBoardView','LumoHandoffRoomView','LumoCapabilityView','LumoAgentPreferences']) assert.ok(t.includes(n+'()'))
 assert.match(t,/AppShortcutsProvider/);assert.match(t,/LumoWorkPlanIntent\(\)/)
 assert.doesNotMatch(t,/\.start\(port|\.send\(|\.generate\(/)
})
