import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
const read=f=>readFileSync(new URL('../../'+f,import.meta.url),'utf8')
const chat=read('MinisKit/Views/ChatView.swift'), parts=read('MinisKit/Views/ChatComposerParts.swift')
const cut=(from,to)=>{const a=chat.indexOf(from),b=chat.indexOf(to,a+from.length);assert.ok(a>0 && b>a,from);return chat.slice(a,b)}

test('build 18: primary ChatView has a bounded root, no eager inputBar or full destination chain',()=>{
 const body=cut('    var body: some View {\n        Region','    private func appear')
 assert.ok(body.split('\n').length < 12)
 assert.doesNotMatch(body,/VStack|TextField|Menu\s*\{|ScrollView|ForEach|CameraPicker|LiveWallpaper|\.photosPicker/)
 assert.doesNotMatch(chat,/\binputBar\b/)
 for (const name of ['mainSurface','confirmationSurface','splitContent','timeline','composerDock','composer','effortControl','effortPanel','slashMenu']) {
  assert.match(chat,new RegExp('Region \\{\\s*AnyView\\('+name+'\\)'))
 }
 assert.match(chat,/let build: @MainActor \(\) -> AnyView/)
})

test('all 20 dialogs route by item and shortcut dispatch remains owned by the root',()=>{
 const route=cut('private enum ChatSheet','    // Delay materialization')
 const cases=[...route.matchAll(/case \.(\w+):/g)].map(x=>x[1]);assert.equal(cases.length,20);assert.equal(new Set(cases).size,20)
 assert.equal(chat.match(/\.sheet\(item:/g).length,1)
 for (const key of cases) assert.ok(chat.includes('chatSheet = .'+key),'no button for '+key)
 assert.doesNotMatch(chat,/LumoWorkHandoff\.changed|\bshowWorkPlan\b/)
 assert.ok(read('MinisKit/MinisKitApp.swift').includes('LumoWorkHandoffCenter.shared'))
})

test('composer uses concrete children, preserves voice feedback and does not forward control words',()=>{
 for (const w of ['ChatComposerField','ChatComposerPhrases','ChatComposerQuote','ChatComposerMedia','ChatComposerAdd','ChatComposerSend','ChatComposerVoice']) {
  assert.ok(parts.includes('struct '+w+': View'));assert.ok(chat.includes(w+'('),w)
 }
 const send=cut('private func sendOrStop','/// 工作区文件：IPA')
 assert.ok(send.indexOf('handleThinking()')>=0 && send.indexOf('handleSlash()') < send.indexOf('engine.send(st'))
 assert.match(parts,/\.focused\(focus\)/);assert.match(parts,/AppState.shared.currentID == expected/)
 assert.ok(chat.includes('if st.busy {engine.stop(st);return}'))
})

test('camera access is opt-in, has a reason string and no missing-permission startup work',()=>{
 const camera=cut('private func requestCamera()', '    // Each closure')
 assert.equal(chat.match(/AVCaptureDevice\.requestAccess/g).length,1)
 assert.ok(camera.indexOf('isSourceTypeAvailable') < camera.indexOf('requestAccess(for:.video)'))
 assert.ok(camera.indexOf('guard allowed')<camera.indexOf('showCamera=true'))
 assert.match(read('MinisKit/Info.plist'),/<key>NSCameraUsageDescription<\/key>\s*<string>[^<]+<\/string>/)
})

test('lazy row groups use a single immutable message snapshot during conversations switching',()=>{
 const block=cut('private var transcriptRows:', '    @ViewBuilder private var moreChatControls')
 assert.ok(block.includes('LumoTranscriptGroup.rows(snapshot,limit:recentLimit)'))
 assert.ok(block.includes('let m = snapshot[group.index]'))
 assert.ok(!block.includes('st.messages['))
})
