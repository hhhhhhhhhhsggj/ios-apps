// 配对文件 → 调试权限 模块的源码契约测试（纯静态核对，不需要 Swift 编译器）。
// 运行（在 MinisKit/ 工程目录）：node --test Tests/Pairing/*.test.mjs
// 行为测试见同目录 PairingCheck.swift（与 Pairing/PairingModels.swift + PairingHash.swift 一起用 swiftc 编译，
// 已加入 codemagic.yaml 的 Swift 自检步骤）。

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync, existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const root = join(here, '..', '..')
const src = (rel) => readFileSync(join(root, rel), 'utf8')

const models = src('MinisKit/Pairing/PairingModels.swift')
const hash = src('MinisKit/Pairing/PairingHash.swift')
const runtime = src('MinisKit/Pairing/PairingRuntime.swift')
const store = src('MinisKit/Pairing/PairingStore.swift')
const tools = src('MinisKit/Core/PairingTools.swift')
const view = src('MinisKit/Views/PairingView.swift')
const runner = src('MinisKit/Core/Tools.swift')
const access = src('MinisKit/Core/ToolAccess.swift')
const links = src('MinisKit/Views/PrivateRuntimeView.swift')
const app = src('MinisKit/MinisKitApp.swift')
const check = src('Tests/Pairing/PairingCheck.swift')
const codemagic = src('../codemagic.yaml')

test('文件就位，核心不依赖 UIKit / SwiftUI', () => {
  for (const rel of [
    'MinisKit/Pairing/PairingModels.swift',
    'MinisKit/Pairing/PairingHash.swift',
    'MinisKit/Pairing/PairingRuntime.swift',
    'MinisKit/Pairing/PairingStore.swift',
    'MinisKit/Pairing/JITLab.swift',
    'MinisKit/Core/PairingTools.swift',
    'MinisKit/Views/PairingView.swift',
    'Tests/Pairing/PairingCheck.swift',
  ]) {
    assert.ok(existsSync(join(root, rel)), `缺少 ${rel}`)
  }
  assert.match(models, /^import Foundation$/m)
  assert.doesNotMatch(models, /import\s+(SwiftUI|UIKit|Network)/)
  assert.match(hash, /^import CryptoKit$/m)
  assert.doesNotMatch(models, /\bPairingStore\b|\bToolRunner\b/)
  assert.match(view, /struct PairingView: View/)
  assert.match(runtime, /^import Network$/m)
  assert.match(runtime, /^import Darwin$/m)
})

test('配对文件解析支持 jitterbugpair 与 idevicepair 两种字段', () => {
  assert.match(models, /raw\["public_key"\] as\? Data/)
  assert.match(models, /raw\["private_key"\] as\? Data/)
  assert.match(models, /raw\["identifier"\] as\? String/)
  assert.match(models, /raw\["alt_irk"\] as\? Data/)
  assert.match(models, /raw\["UniqueDeviceID"\] as\? String/)
  assert.match(models, /raw\["HostCertificate"\] as\? Data/)
  assert.match(models, /raw\["DeviceCertificate"\] as\? Data/)
  assert.match(models, /raw\["EscrowBag"\] as\? Data/)
  assert.match(models, /raw\["SystemBUID"\] as\? String/)
  assert.match(models, /return "jitterbugpair"/)
  assert.match(models, /return "idevicepair"/)
  // 32 字节 ed25519 钥匙 + 16 字节 alt_irk 校验，不允许带病导入
  assert.match(models, /alt\.count != 16/)
  assert.match(models, /publicKey\.count != 32 && publicKey\.count < 64/)
})

test('lockdown 帧是 4 字节大端长度 + XML plist，带大小限制', () => {
  assert.match(models, /static let maxFrameBytes = 4 \* 1024 \* 1024/)
  assert.match(models, /PropertyListSerialization\.data\(fromPropertyList: message, format: \.xml, options: 0\)/)
  assert.match(models, /UInt32\(plist\.count\)\.bigEndian/)
  assert.match(models, /static func unframe\(_ buffer: Data\)/)
  assert.match(models, /static func unframeAll\(_ buffer: Data\)/)
  assert.match(models, /static func queryType\(label: String = "Lumo"\)/)
  assert.match(models, /static func getValue\(_ key: String/)
  assert.match(models, /static func startService\(_ service: String/)
  assert.match(models, /static func startService\(_ service: String, label: String = "Lumo"\)/)
  assert.ok(check.includes('DVTSecureSocketProxy'), 'PairingCheck 应覆盖 debugserver 服务名')
})

test('能力矩阵如实标注：可用 / 受限 / 做不到，且有限制项都带替代方案', () => {
  const keys = [
    'pairing.import', 'pairing.deviceInfo', 'pairing.ownProcess', 'pairing.processList',
    'pairing.lockdownProbe', 'pairing.lockdownQuery', 'pairing.debugserver',
    'pairing.sandboxEscape', 'pairing.appInstall', 'jit.execMemory', 'jit.external',
  ]
  for (const k of keys) assert.ok(models.includes(`key: "${k}"`), `缺少能力项 ${k}`)
  assert.match(models, /status: \.impossible,[\s\S]{0,160}container/)
  assert.match(models, /status: \.blocked,[\s\S]{0,220}SecIdentity/)
  assert.match(models, /case \.impossible: return "做不到"/)
  assert.match(models, /case \.limited:   return "受限"/)
  assert.match(models, /case \.blocked:   return "受限"/)
})

test('运行时是真实调用：sysctl / getifaddrs / NWConnection TCP 探测，不编造数据', () => {
  assert.match(runtime, /KERN_PROC_ALL/)
  assert.match(runtime, /MemoryLayout<kinfo_proc>\.stride/)
  assert.match(runtime, /getifaddrs\(&ifaddr\)/)
  assert.match(runtime, /NWConnection\(host: NWEndpoint\.Host\(host\), port: nwPort, using: \.tcp\)/)
  assert.match(runtime, /queue\.asyncAfter\(deadline: \.now\(\) \+ timeout\)/)
  assert.match(runtime, /final class OnceFlag/)
  assert.doesNotMatch(runtime, /\/\/.*假数据|mock|fake/i)
  assert.match(runtime, /UIDevice\.current\.systemVersion/)
  assert.match(runtime, /ProcessInfo\.processInfo\.physicalMemory/)
})

test('配对文件明文留在 Documents/Pairing 并设文件保护，元数据不写密钥', () => {
  assert.match(store, /appendingPathComponent\("Pairing", isDirectory: true\)/)
  assert.match(store, /FileProtectionType\.complete/)
  assert.match(store, /maxPairingBytes = 1_048_576/)
  assert.match(store, /pairing\.json/)
  assert.doesNotMatch(store, /UserDefaults/)
  // 日志只记录指纹与状态，不打印密钥字节
  assert.doesNotMatch(store, /log\([^\n]*(privateKey|hostPrivateKey|rootPrivateKey)/)
})

test('AI 工具已注册：ToolRunner 清单 + 分发 + 权限映射', () => {
  assert.match(tools, /ToolSpec\(\s*name: "pairing_debug"/)
  for (const action of ['status', 'capabilities', 'device_info', 'processes', 'probe', 'jit', 'forget']) {
    assert.ok(tools.includes(`case "${action}"`), `工具缺少 action ${action}`)
  }
  assert.match(tools, /guard name == "pairing_debug" else \{ return nil \}/)
  // 工具表：specs 包含，dispatch 也调用
  assert.match(runner, /all \+= PairingTools\.specs/)
  assert.match(runner, /if let result = await PairingTools\.run\(name, args\) \{ return result \}/)
  // 权限：查看类只读可用，forget 需标准权限
  assert.match(access, /if name == "pairing_debug" \{ return args\["action"\] as\? String == "forget" \? 1 : 0 \}/)
  // 不直接暴露密钥文件路径给模型
  assert.doesNotMatch(tools, /privateKey|hostPrivateKey|fileURL/)
})

test('界面与入口：设置 → 配对文件 · 调试权限，可从文件 App 打开 plist 导入', () => {
  assert.match(links, /NavigationLink \{ PairingView\(\) \} label: \{ runtimeRow\("配对文件 · 调试权限"/)
  assert.match(view, /FilePick\.pick\(\[\.item\]\)/)
  assert.match(view, /store\.importPairing\(from: url\)/)
  assert.match(view, /await store\.probe\(extraHost:/)
  assert.match(view, /pairing_debug 工具/)
  assert.match(app, /case "plist":/)
  assert.match(app, /PairingStore\.shared\.importPairing\(data:/)
  // 视图不自动发起联网探测（只做本地 JIT 检测）
  assert.doesNotMatch(view, /\.onAppear\s*\{[^}]*store\.probe/s)
  assert.doesNotMatch(view, /\.onAppear\s*\{[^}]*probeLockdown/s)
})

test('JIT 检测是真实调用：mmap PROT_EXEC / entitlement / P_TRACED / 不绕过', () => {
  const jit = src('MinisKit/Pairing/JITLab.swift')
  assert.match(jit, /import Security/m)
  assert.match(jit, /SecTaskCreateFromSelf\(nil\)/)
  assert.match(jit, /SecTaskCopyValueForEntitlement/)
  assert.match(jit, /PROT_READ \| PROT_WRITE \| PROT_EXEC/)
  assert.match(jit, /info\.kp_proc\.p_flag & P_TRACED/)
  assert.match(jit, /dynamic-codesigning/)
  assert.match(jit, /get-task-allow/)
  assert.match(jit, /SideJITServer/)
  assert.match(jit, /StikDebug/)
  assert.match(jit, /TrollStore/)
  // 不尝试任何提权 / 注入 / 越狱动作
  assert.doesNotMatch(jit, /dlopen|dlsym|inject|ptrace\(|task_for_pid\(|csops|posix_spawn/)
  assert.match(view, /JITLab\.probe\(\)/)
  assert.match(codemagic, /Pairing\/JITLab\.swift/)
})

test('云端 Swift 自检编译并运行 PairingCheck', () => {
  assert.match(codemagic, /MinisKit\/Pairing\/PairingModels\.swift/)
  assert.match(codemagic, /MinisKit\/Pairing\/PairingHash\.swift/)
  assert.match(codemagic, /Tests\/Pairing\/PairingCheck\.swift/)
  assert.match(codemagic, /\/tmp\/lumo-pairing/)
  assert.match(codemagic, /\/tmp\/lumo-pairing\s*$|\/tmp\/lumo-pairing\n/)
  // 自检本身包含真实断言
  for (const needle of ['jitterbugpair', 'idevicepair', 'unframeAll', 'pairing.sandboxEscape', 'DVTSecureSocketProxy']) {
    assert.ok(check.includes(needle), `PairingCheck 缺少 ${needle}`)
  }
})

test('仓库里不包含用户真实配对密钥文件', () => {
  assert.doesNotMatch(check, /fe915c2b-373b-37e5-a36e-4f9df155bef8/)
  assert.doesNotMatch(models, /fe915c2b-373b-37e5-a36e-4f9df155bef8/)
  assert.doesNotMatch(tools, /fe915c2b-373b-37e5-a36e-4f9df155bef8/)
})
