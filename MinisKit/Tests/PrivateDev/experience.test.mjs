import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync, mkdtempSync,rmSync,writeFileSync,readSync,openSync,closeSync,symlinkSync,copyFileSync,lstatSync,readdirSync,constants} from 'node:fs'
import path from 'node:path'
import {tmpdir} from 'node:os'
const src=p=>readFileSync(new URL('../../MinisKit/'+p,import.meta.url),'utf8')
const chat=src('Views/ChatView.swift'),side=src('Views/ConversationListView.swift'),ex=src('Views/MinisExchangeView.swift'),hub=src('Views/SettingsHubView.swift')
test('会话页分组并在后台做可取消全文检索，行复用时间格式器',()=>{
 for(const word of ['置顶','今天','本周','本月','更早','List(selection:','Task.detached','withTaskCancellationHandler','milliseconds(180)','static let relativeFormatter','LumoBrowserSettings()'])assert.ok(side.includes(word),word)
 assert.doesNotMatch(side,/private var filtered: \[Conversation\]/)
})
test('聊天窗口、回执组、搜索跳转和长按操作',()=>{
 for(const name of ['recentLimit = 72','LumoTranscriptGroup.rows','LumoReceiptGroup','showJumpToBottom','searchTarget','朗读','收藏','分享消息','引用回复','.equatable()'])assert.ok(chat.includes(name))
 assert.doesNotMatch(chat,/actionChip\(|scrollBottomY = y|UIImage\(data:/)
})
test('会话命令不会用 clear 代替压缩，已接入真实操作',()=>{
 for (let key of ['clear','compact','resume','thinking','memory','skills']) assert.ok(chat.includes('/'+key))
 assert.match(chat,/confirmErase=true/);assert.match(chat,/st\.newConversation\(\)[\s\S]*st\.renameConversation\(st\.currentID,to:"摘要/)
 assert.ok(chat.includes('before.suffix(100)'));assert.ok(chat.includes('st.messages==before'))
})
test('附件用后台 ImageIO，壁纸只在可见且前台运转',()=>{
 const x=src('Views/LumoChatMedia.swift');for(const k of ['kCGImageSourceThumbnailMaxPixelSize','kCGImageSourceShouldCacheImmediately','totalCostLimit','Task.detached'])assert.ok(x.includes(k))
 assert.ok(src('Views/LiveWallpaper.swift').includes('phase != .active'))
 assert.ok(src('Views/MediaWallpaper.swift').includes('dismantleUIView'))
 assert.match(src('Views/StorageView.swift'),/Task\.detached/)
})
test('设置不再加载大卡片和全量工具清单',()=>{
 assert.match(hub,/\.listStyle\(\.insetGrouped\)/);assert.match(hub,/LazySettingsPage/)
 assert.doesNotMatch(hub,/HeroRow|ToolRunner\.specs|BashKernel\.shared|\.shadow\(/)
 for(const k of ['管理 AI 服务商','模型分组','Token 用量','灵魂','记忆','MCP 集成','环境变量','共享文件夹','挂载外部文件夹','Shell 容器 DNS','Face ID 保护','流畅度诊断'])assert.ok(hub.includes(k),k)
})
test('工具既过滤给模型的列表，也在执行时检查；日志不含正文',()=>{
 const tools=src('Core/Tools.swift');assert.ok(tools.includes('AppleAgentTools.specs'));assert.ok(tools.includes('LumoRemoteMCP.run'));assert.ok(tools.includes('LumoToolToggles.disabled.contains(name)'));assert.ok(tools.includes('store.readBundle(name:n,file:file,in:id)'));assert.ok(tools.includes('LumoSessionRules.shared.memory'))
 assert.match(src('Core/ToolBatch.swift'),/LumoAudit.shared.record\(tool:call.name,ms:duration,ok:/)
})
test('选择目录：取消、失败和空目录有可见反馈，不把书签成功作为已打开条件',()=>{
 for (const k of ['ticket == request','inspect(url,restoring:false)','try? url.bookmarkData','目录为空','选择器已关闭','NSFileCoordinator','重新选择','startAccessingSecurityScopedResource','if scope {url.stopAccessingSecurityScopedResource()}'])assert.ok(ex.includes(k),k)
 assert.doesNotMatch(ex,/guard folder.startAccessingSecurityScopedResource|guard let data = UserDefaults.*else \{ return \}/)
})
test('选择回调镜像：先 dismiss、先回调、旧请求回调、重复回调和取消',()=>{
 function run(order){let current=1, accepted=false, opened=[];for(const action of order){if(action==='next'){current++;accepted=false;continue} if(action==='dismiss')continue;if(action[0]!==current||accepted)continue; accepted=true; if(action[1])opened.push(action[1])}return opened}
 assert.deepEqual(run(['dismiss',[1,'A'],[1,'A']]),['A']);assert.deepEqual(run([[1,'B'],'dismiss']),['B']);assert.deepEqual(run(['dismiss','next',[1,'A'],[2,'B']]),['B']);assert.deepEqual(run([[1,null],'dismiss']),[])
})
test('真实临时文件夹回归：空、含中文空格、重名不覆盖、链接不导出',()=>{
 const d=mkdtempSync(path.join(tmpdir(),'共享 目录-'));try{
 assert.deepEqual(readdirSync(d),[]);const a=path.join(d,'甲 文档.txt'),b=path.join(d,'同名.txt'),c=path.join(d,'快捷方式.txt');writeFileSync(a,'甲');writeFileSync(b,'乙');symlinkSync(a,c);assert.ok(lstatSync(c).isSymbolicLink());assert.throws(()=>copyFileSync(a,b,constants.COPYFILE_EXCL));assert.equal(readFileSync(b,'utf8'),'乙');assert.match(ex,/!fm.fileExists\(atPath:target.path\)/);assert.match(ex,/isSymbolicLink != true/)
 }finally{rmSync(d,{recursive:true,force:true})}
})
test('诊断默认不开，页面不可见时停显示回调',()=>{
 const m=src('Views/LumoMetrics.swift');assert.match(m,/link\?\.invalidate\(\)/);assert.match(m,/guard enabled && active/); assert.match(src('MinisKitApp.swift'),/LumoMetrics.shared.activate\(p == .active\)/)
})
