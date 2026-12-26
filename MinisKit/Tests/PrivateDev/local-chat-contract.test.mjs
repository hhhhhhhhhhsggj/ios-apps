import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
const root = join(process.cwd(), 'MinisKit');
const src = p => readFileSync(join(root, p), 'utf8');

test('本地 GGUF 进入统一 Provider 路由并可保存稳定模型 ID', () => {
  const models = src('Core/Models.swift');
  const llm = src('Core/LLM.swift');
  const chat = src('Views/ChatView.swift');
  assert.match(models, /case localGGUF/);
  assert.match(models, /localModelID/);
  assert.match(llm, /provider\.kind == \.localGGUF/);
  assert.match(llm, /GGUFEngine\.shared\.generate/);
  assert.match(chat, /requiresAPIKey\(_ provider: Provider\)/);
  assert.match(chat, /provider\.kind != \.localGGUF/);
});

test('本地提示词按设备上下文裁剪、限制工具定义并保留最近消息', () => {
  const llm = src('Core/LLM.swift');
  const gguf = src('Alpine/LumoGGUF.mm');
  assert.match(llm, /func localPrompt\(system: String, messages: \[ChatMessage\], tools: \[ToolSpec\], contextLimit: Int = 2048\)/);
  assert.match(llm, /let inputBudget = max\(160, Int\(Double\(cap\) \* 0\.30\)\)/);
  assert.match(llm, /Self\.sanitize\(messages\.filter \{ \$0\.modelVisible \}\)\.suffix\(6\)/);
  assert.match(llm, /maxTools = cap < 1800 \? 2 : 3/);
  assert.match(llm, /contextLimit = await MainActor\.run \{ GGUFEngine\.shared\.budget\.maxContextTokens \}/);
  assert.match(gguf, /const uint32_t prompt_limit = n_ctx > reserve \+ 32u/);
  assert.match(gguf, /for \(int attempt = 0; attempt < 5/);
  assert.match(gguf, /lumo_utf8_complete_prefix\(prompt\.substr\(start\)\)/);
  assert.match(gguf, /裁剪后提示约 %d token/);
});

test('本地模型流式输出走统一回调，工具 JSON 可形成 ToolCall', () => {
  const stream = src('Core/LLMStream.swift');
  const llm = src('Core/LLM.swift');
  assert.match(stream, /p\.kind == \.localGGUF/);
  assert.match(stream, /onDelta\(chunk, ""\)/);
  assert.match(llm, /func localReply\(_ output: String, tools: \[ToolSpec\]\)/);
  assert.match(llm, /ToolCall\(id:/);
});

test('流式 UI 使用合并器，网页正文不会自动写入草稿', () => {
  const coalescer = src('Core/StreamCoalescer.swift');
  const chat = src('Views/ChatView.swift');
  const browser = src('Core/BrowserBus.swift');
  assert.match(coalescer, /intervalMilliseconds/);
  assert.match(chat, /StreamCoalescer\(intervalMilliseconds: 80\)/);
  assert.doesNotMatch(chat, /onChange\(of: browser\.handoff\)/);
  assert.match(browser, /func handoffToAI\(limit: Int = 3000\) async -> String/);
});

test('文件夹按钮使用 UIKit 选择器和安全作用域书签', () => {
  const picker = src('Core/FilePick.swift');
  const exchange = src('Views/MinisExchangeView.swift');
  assert.match(picker, /static func pickFolder/);
  assert.match(picker, /asCopy: false/);
  assert.match(exchange, /FolderDocumentPicker \{ url in/);
  assert.match(exchange, /\.sheet\(isPresented: \$showFolderPicker\)/);
  assert.match(exchange, /chooseFolder\(\)/);
  assert.match(exchange, /bookmarkData/);
  assert.match(exchange, /startAccessingSecurityScopedResource/);
});
