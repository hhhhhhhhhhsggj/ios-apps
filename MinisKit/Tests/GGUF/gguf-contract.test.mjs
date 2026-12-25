// GGUF 真推理桥的源码契约测试（纯静态核对，不需要 Swift/Xcode 编译器）。
// 运行（在 MinisKit/ 工程目录）：node --test Tests/GGUF/*.test.mjs
//
// 真正的编译/推理验收见同目录 README.md 与 host_check.mm（macOS 上编译运行，需要真实 GGUF 模型）。

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync, existsSync, statSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const root = join(here, '..', '..')            // MinisKit/ 工程目录
const read = (rel) => readFileSync(join(root, rel), 'utf8')

const header = read('MinisKit/Alpine/LumoGGUF.h')
const bridge = read('MinisKit/Alpine/LumoGGUF.mm')
const engine = read('MinisKit/Core/GGUFEngine.swift')
const script = read('LLMBuild/prepare-llama.sh')
const projectYML = read('project.yml')

// MARK: 固定版本（真实、可下载、已核对 GitHub release asset digest）

test('脚本固定 llama.cpp 官方 release b13544 且 checksum/大小与资产一致', () => {
  assert.match(script, /^LLAMA_TAG="b13544"$/m)
  assert.match(script, /^LLAMA_FILE="llama-\$\{LLAMA_TAG\}-xcframework\.zip"$/m)
  assert.match(script, /releases\/download\/\$\{LLAMA_TAG\}\/\$\{LLAMA_FILE\}/)
  assert.match(script, /^LLAMA_SHA256="60c495bbd1cd8598d8adff2d5de9f1ca6000bd0fd4e1adcef6f14af081d1f25d"$/m)
  assert.match(script, /^LLAMA_BYTES="81837725"$/m)
  assert.match(script, /github\.com\/ggml-org\/llama\.cpp/)
  // 校验失败必须中止，不能带病继续
  assert.match(script, /\[ "\$\{GOT_SHA\}" = "\$\{LLAMA_SHA256\}" \] \|\| fail/)
  assert.match(script, /\[ "\$\{GOT_BYTES\}" = "\$\{LLAMA_BYTES\}" \] \|\| fail/)
})

test('脚本从 MinisKit/ 运行、产物落在 MinisKit/Resources/LLama/llama.xcframework', () => {
  assert.match(script, /ROOT="\$\(cd "\$\{SCRIPT_DIR\}\/\.\." && pwd\)"/)
  assert.match(script, /DEST_DIR="\$\{ROOT\}\/MinisKit\/Resources\/LLama"/)
  assert.match(script, /DEST="\$\{DEST_DIR\}\/llama\.xcframework"/)
  assert.match(script, /ios-arm64\/llama\.framework/)
  assert.match(script, /set -euo pipefail/)
  // 不许做上传/发布/账号/越权动作
  for (const banned of [/\bgit push\b/, /\bgh release\b/, /\bxcrun altool\b/, /notarytool/, /security find-/, /codesign --deep/]) {
    assert.doesNotMatch(script, banned)
  }
})

test('桥接头是纯 C 且暴露了引擎需要的全部入口', () => {
  for (const fn of [
    'lumo_gguf_default_config',
    'lumo_gguf_version',
    'lumo_gguf_metal_available',
    'lumo_gguf_set_logging',
    'lumo_gguf_open',
    'lumo_gguf_close',
    'lumo_gguf_request_stop',
    'lumo_gguf_clear_stop',
    'lumo_gguf_describe',
    'lumo_gguf_format_prompt',
    'lumo_gguf_generate'
  ]) {
    assert.match(header, new RegExp(`\\b${fn}\\(`), `${fn} 必须在 LumoGGUF.h 声明`)
  }
  assert.match(header, /typedef struct lumo_gguf_session lumo_gguf_session;/)
  assert.match(header, /LUMO_GGUF_OK\s*=\s*0/)
  assert.match(header, /LUMO_GGUF_ERR_PROMPT_TOO_LONG/)
  assert.match(header, /LUMO_GGUF_FLAG_MMAP/)
  assert.match(header, /LUMO_GGUF_FLAG_METAL/)
  assert.match(header, /LUMO_GGUF_FLAG_KV_Q8/)
  assert.doesNotMatch(header, /#include\s+[<"](llama|ggml)/, '头文件不能把 llama.h 暴露给 Swift/桥接头')
  assert.doesNotMatch(header, /\bstd::/, '头文件必须是纯 C')
})

test('桥实现对准 b13544 的批量/采样 API（不用已废弃接口）', () => {
  assert.match(bridge, /#include <llama\/llama\.h>/)
  for (const sym of [
    'llama_backend_init',
    'ggml_backend_load_all',
    'llama_model_default_params',
    'llama_model_load_from_file',
    'llama_model_get_vocab',
    'llama_model_chat_template',
    'llama_context_default_params',
    'llama_init_from_model',
    'llama_batch_ext_init',
    'llama_batch_ext_clear',
    'llama_batch_ext_add_token',
    'llama_batch_ext_set_pos',
    'llama_batch_ext_set_output_logits',
    'LLAMA_PROCESS_TYPE_DECODE',
    'llama_process',
    'llama_sampler_sample',
    'llama_sampler_chain_init',
    'llama_sampler_init_greedy',
    'llama_vocab_is_eog',
    'llama_token_to_piece',
    'llama_memory_clear',
    'llama_model_free',
    'llama_free'
  ]) {
    assert.ok(bridge.includes(sym), `桥实现必须使用 ${sym}`)
  }
  // 废弃接口（b13544 里标 DEPRECATED）不走，避免未来版本被删
  for (const deprecated of ['llama_batch_get_one', 'llama_batch_init(', 'llama_decode(', 'llama_encode(']) {
    assert.ok(!bridge.includes(deprecated), `不应使用已废弃的 ${deprecated}`)
  }
  // 低内存/线程限制写死在桥里
  assert.match(bridge, /cp\.n_seq_max = 1/)
  assert.match(bridge, /cp\.n_ubatch = std::min<uint32_t>\(n_batch, 128u\)/)
  assert.match(bridge, /std::max\(1, std::min\(t, 4\)\)/)
  assert.match(bridge, /LLAMA_LOAD_MODE_MMAP/)
  assert.match(bridge, /cp\.type_k = GGML_TYPE_Q8_0/)
  assert.match(bridge, /cp\.abort_callback = &lumo_abort_callback/)
  assert.match(bridge, /GGUF/, '打开模型前后要校验 GGUF 魔数')
  // 安全回退：内置模板 → chatml → 纯文本
  assert.match(bridge, /apply\("chatml"\)/)
  assert.match(bridge, /has_chat_template/)
  // 多字节 UTF-8 拼完整性再回调
  assert.match(bridge, /lumo_utf8_complete_prefix/)
})

test('Swift 引擎暴露约定的公开 API 且跑在后台串行队列', () => {
  assert.match(engine, /import Combine/)
  assert.match(engine, /import Foundation/)
  assert.match(engine, /@MainActor\s+public final class GGUFEngine: ObservableObject/)
  assert.match(engine, /public static let shared = GGUFEngine\(\)/)
  assert.match(engine, /@Published public private\(set\) var busy: Bool/)
  assert.match(engine, /public func generate\(model: URL,\s*prompt: String,\s*onToken: @escaping @MainActor \(String\) -> Void\) async throws -> String/)
  assert.match(engine, /public func stop\(\)/)
  assert.match(engine, /public func unload\(\)/)
  assert.match(engine, /public enum GGUFError: Error, LocalizedError, Sendable/)
  assert.match(engine, /public struct GGUFBudget: Sendable, Equatable/)
  // 线程模型
  assert.match(engine, /DispatchQueue\(label: "com\.yourname\.miniskit\.gguf\.worker", qos: \.userInitiated\)/)
  assert.match(engine, /nonisolated private static func runWorker/)
  assert.match(engine, /worker\.async/)
  assert.match(engine, /AsyncStream<String>\.makeStream/)
  assert.match(engine, /for await delta in stream/)
  assert.ok(engine.includes('Unmanaged<GGUFStreamBox>.fromOpaque'), 'C 回调经 Unmanaged 拿流盒子')
  // 单会话串行：忙时直接拒绝
  assert.match(engine, /guard !busy else \{ throw GGUFError\.busy \}/)
  // 全部 llama 调用只出现在 worker 侧：open 封装在只由 runWorker 调用的 GGUFSessionSlot，
  // generate 直接出现在 runWorker 里；主线程的 generate()/stop()/unload() 都不碰它们。
  const cmain = engine.indexOf('public func generate(')
  const cworker = engine.indexOf('nonisolated private static func runWorker')
  const slotClass = engine.indexOf('private final class GGUFSessionSlot')
  assert.ok(cmain > 0 && cworker > cmain && slotClass > 0)
  for (const call of ['lumo_gguf_open(', 'lumo_gguf_generate(', 'lumo_gguf_close(']) {
    const first = engine.indexOf(call)
    assert.ok(first > 0, `Swift 引擎必须调用 ${call}`)
    if (call === 'lumo_gguf_open(') {
      assert.ok(first > slotClass, 'lumo_gguf_open 只能在 GGUFSessionSlot 里调用')
    } else if (call === 'lumo_gguf_generate(') {
      assert.ok(first > cworker, 'lumo_gguf_generate 必须只在 worker 侧调用')
    }
  }
  // stop/unload 不阻塞主线程：不直接调用 close
  const unloadBody = engine.slice(engine.indexOf('public func unload()'), engine.indexOf('// MARK: 后台 worker'))
  assert.doesNotMatch(unloadBody, /lumo_gguf_close\(/, 'unload 不能在主线程直接释放')
  assert.match(unloadBody, /worker\.async/)
})

test('普通和可选虚拟机工程都嵌入真实推理库、桥接头与准备脚本', () => {
  for (const project of [projectYML, read('project-guest.yml')]) {
    assert.match(project, /SWIFT_VERSION: "5\.9"/)
    assert.match(project, /iOS: "17\.0"/)
    assert.match(project, /framework: MinisKit\/Resources\/LLama\/llama\.xcframework\s+embed: true/)
    assert.match(project, /SWIFT_OBJC_BRIDGING_HEADER: "MinisKit\/Alpine\/LumoLinux.h"/)
  }
  assert.match(read('MinisKit/Alpine/LumoLinux.h'), /#include "LumoGGUF\.h"/)
  assert.match(read('../codemagic.yaml'), /bash LLMBuild\/prepare-llama\.sh --check/)
  assert.match(read('MinisKit/Views/LocalModelHub.swift'), /engine\.generate\(model:url/)

  for (const rel of ['MinisKit/Alpine/LumoLinux.h', 'MinisKit/Alpine/LumoLinux.c', 'codemagic.yaml']) {
    const abs = rel === 'codemagic.yaml' ? join(root, '..', rel) : join(root, rel)
    assert.ok(existsSync(abs), `${rel} 不应被删除`)
    assert.ok(statSync(abs).size > 0)
  }
})

test('真推理而非假接入：没有模拟输出/网络兜底', () => {
  for (const banned of [/模拟回答/, /mock\s*response/i, /fake[_-]?output/i, /Task\.sleep.*token/i, /https?:\/\//]) {
    assert.doesNotMatch(engine, banned)
    assert.doesNotMatch(bridge, banned)
  }
  assert.doesNotMatch(engine, /URLSession/, '本地推理不得联网')
  assert.doesNotMatch(bridge, /URLSession|curl|http/i)
})
