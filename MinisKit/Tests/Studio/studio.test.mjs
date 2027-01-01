import assert from 'node:assert/strict'
import {test} from 'node:test'
import {readFileSync} from 'node:fs'
import {createHash} from 'node:crypto'
const read = name => readFileSync(new URL('../../'+name,import.meta.url),'utf8')
const file = name => read('DeviceBuild/Sources/'+name+'.swift')
const sha = value => createHash('sha256').update(value).digest('hex')
const wire = file('StudioCompiler'), sdk=file('StudioSDK'), src=file('StudioProject')
const indexText=read('DeviceBuild/iphoneos-27.2.json'), index=JSON.parse(indexText)

test('Studio is opt-in, does not replace regular builds',()=>{
  assert.match(read('project-studio.yml'),/project-guest.yml/)
  for(const name of ['project.yml','project-guest.yml']) assert.doesNotMatch(read(name),/ToolchainKit|LUMO_DEVICE_BUILD|DeviceBuild\/Sources/)
  const workflow=read('../.github/workflows/studio.yml')
  assert.match(workflow,/workflow_dispatch:/);assert.doesNotMatch(workflow,/\n  (push|pull_request):/)
  assert.match(workflow,/contents: read/);assert.match(workflow,/Xcode_27\.2\.app/)
  assert.match(workflow,/--spec project-studio\.yml/)
  const plist=read('MinisKit/Info.plist')
  assert.match(plist,/<key>CFBundleDisplayName<\/key>\s*<string>lumo-demo<\/string>/)
  for(const file of ['project.yml','project-guest.yml']) assert.match(read(file), /PRODUCT_BUNDLE_IDENTIFIER: com\.yourname\.miniskit\s*\n/)
  assert.match(plist,/<key>CFBundleIdentifier<\/key>\s*<string>\$\(PRODUCT_BUNDLE_IDENTIFIER\)<\/string>/)
})
test('vendor port and the device toolchain manifest are pinned',()=>{
  const vendor=JSON.parse(read('DeviceBuild/upstream.json'))
  assert.equal(vendor.commit,'1bc4ef31494c67aecc2c69fdc706c04ce4c3247a')
  for(const [name,[,original,adapted]] of Object.entries(vendor.files)){
    const text=read('DeviceBuild/Sources/Appwright/'+name)
    assert.match(original,/^[a-f0-9]{64}$/); assert.equal(sha(text),adapted)
    assert.match(text,/SPDX-License-Identifier: AGPL-3.0-or-later/)
  }
  const pins=JSON.parse(read('DeviceBuild/toolchain.json'))
  assert.equal(pins.xcodeBuild,index.xcodeBuild)
  for(const asset of pins.assets.filter(a=>a.kind!=='iossim'))assert.ok(read('DeviceBuild/prepare.py').includes(asset.sha256))
})
test('all 6614 index paths and hashes are in one pinned SDK, no SDK bytes bundled',()=>{
  assert.ok(file('Appwright/AWSDKCatalog').includes(sha(indexText)))
  assert.equal(index.sdkVersion,'27.2');assert.equal(index.xcodeBuild,'27B52')
  const files=index.entries.filter(e=>e.kind==='file')
  assert.equal(files.length,6614);assert.equal(files.length,index.totals.files)
  const keys=new Set();const chunks=new Map(index.chunks.map(c=>[c.i,c]))
  for(const e of index.entries){
    assert.ok(!e.path.startsWith('/')&&!e.path.split('/').includes('..'))
    assert.ok(!keys.has(e.path.toLowerCase()));keys.add(e.path.toLowerCase())
    if(e.kind==='file'){
      assert.match(e.sha256,/^[a-f0-9]{64}$/)
      const c=chunks.get(e.chunk);assert.ok(c&&e.hdr>=c.uoff&&e.hdr<c.uoff+c.ulen)
    }
  }
  for(const path of ['sdksettings.json','usr/lib/libsystem.tbd','system/library/frameworks/swiftui.framework/swiftui.tbd']) assert.ok(keys.has(path))
  assert.equal(index.chunks.reduce((n,c)=>n+c.clen,0),index.totals.downloadBytes)
  for(const c of index.chunks)assert.ok(c.off>0&&c.off+c.clen<=index.xip.size)
})
test('SDK import is local, stream-verified and committed only after completion',()=>{
  assert.doesNotMatch(sdk,/URLSession|httpCookie|WKWebView/)
  assert.match(sdk,/remote:nil/);assert.match(sdk,/AWPBZXRunDecoder/);assert.match(sdk,/AWSliceZipImporter/)
  assert.match(file('Appwright/AWStagingEntryWriter'),/guard digest == entry.sha256/)
  assert.match(sdk,/try stage.commit/);assert.match(sdk,/defer \{ try\? stage.discard/)
})
test('compile, link, validate, archive and only then move exported files',()=>{
  const steps=['try invoke(frontend','try invoke(link','try checkMachO(binary)','try export(binary:','try AWZipWriter.write','try zip.read','try fm.moveItem']
  let last=-1; for(const step of steps){const at=wire.indexOf(step);assert.ok(at>last,step);last=at}
  for(const sym of ['otc_frontend','otc_link','otc_link_can_run_again'])assert.ok(wire.includes(sym+'('))
  assert.match(wire,/0xfeedfacf/);assert.match(wire,/0x0100000c/);assert.match(wire,/minimum/)
  assert.doesNotMatch(wire,/dlopen|posix_spawn|Process\(|URLSession|system\(/)
})
test('source snapshots enforce bounds; no arbitrary flags or project script imports',()=>{
  for(const word of ['xcodeproj','xcframework','swift','storyboard','package.swift','sh']) assert.ok(src.toLowerCase().includes(word))
  assert.match(src,/!entry.isSymlink/);assert.match(src,/sources.count < 128/);assert.match(src,/maxBytes = 32 \* 1024 \* 1024/)
  assert.match(src,/isSymbolicLink != true/);assert.match(src,/!\$0.hasPrefix\("\."\)/)
})
test('Agent only inspects or sends an approved snapshot; no unattended build via MCP',()=>{
  const agent=file('StudioSession').split('func agent(action:')[1]
  assert.match(agent,/RunScope.child == nil/);assert.match(agent,/ToolAccess.level == 2/)
  assert.match(agent,/AskBus.shared.ask/);assert.match(agent,/generation == before/)
  assert.doesNotMatch(agent,/StudioCompiler.run|\.compile\(|\.install\(/)
  assert.doesNotMatch(read('MinisKit/Core/MCPTool.swift'),/ios_project/)
  assert.match(read('MinisKit/Core/AgentAudit.swift'),/escalationBlocked.*ios_project/)
})
