import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const root = join(process.cwd(), 'MinisKit');
const src = p => readFileSync(join(root, p), 'utf8');

test('思考强度目录是纯类型模块：不依赖 UI，含七档与三种来源', () => {
  const effort = src('Core/ReasoningEffort.swift');
  assert.match(effort, /^import Foundation$/m);
  assert.doesNotMatch(effort, /import SwiftUI|import UIKit/);

  const level = effort.slice(effort.indexOf('enum ReasoningEffortLevel'), effort.indexOf('struct ReasoningEffortOption'));
  for (const word of ['default', 'none', 'minimal', 'low', 'medium', 'high', 'xhigh']) {
    assert.match(level, new RegExp(`case \`?${word}\`?\\b`), `缺少档位 ${word}`);
  }

  const source = effort.slice(effort.indexOf('enum ReasoningEffortSource'), effort.indexOf('enum ReasoningEffortLevel'));
  assert.match(source, /case probed/);
  assert.match(source, /case inferred/);
  assert.match(source, /case fallback/);
});

test('目录清洗白名单：只允许安全短词，default 不发送', () => {
  const effort = src('Core/ReasoningEffort.swift');
  const catalog = effort.slice(effort.indexOf('enum ReasoningEffortCatalog'), effort.indexOf('enum ReasoningEffortInference'));
  assert.match(catalog, /static let defaultWord = "default"/);
  assert.match(catalog, /func sanitizeWord\(_ raw: String\?\) -> String\?/);
  assert.match(catalog, /trimmingCharacters\(in: \.whitespacesAndNewlines\)\.lowercased\(\)/);
  assert.match(catalog, /guard !trimmed\.isEmpty, trimmed\.count <= maxWordLength/);
  assert.match(catalog, /let lower = v >= 97 && v <= 122/);
  assert.match(catalog, /guard lower else \{ return nil \}/);
  assert.match(catalog, /static let maxWordLength = 24/);
  assert.match(catalog, /static let maxCustomWords = 8/);
  assert.match(catalog, /func normalize\(_ raw: String\?\) -> String/);
  assert.match(catalog, /func wireValue\(_ raw: String\?\) -> String\?/);
  assert.match(catalog, /guard let word = sanitizeWord\(raw\), word != defaultWord else \{ return nil \}/);
  // 支持 provider 自定义词并去重
  assert.match(catalog, /func customWords\(_ raw: \[String\]\) -> \[String\]/);
  assert.match(catalog, /static func options\(current: String\? = nil,/);
  assert.match(catalog, /customWords raw: \[String\] = \[\]/);
  assert.match(catalog, /isCustom: true/);
  // 当前保存的自定义词即使不在目录里也补一行，不能丢状态
  assert.match(catalog, /当前保存的自定义词，不在候选目录中/);
  // provider 维度键
  assert.match(catalog, /static func providerKey\(kind: String, baseURL: String, model: String\) -> String/);
  assert.match(catalog, /joined\(separator: "\|"\)/);
});

test('UserDefaults 缓存带来源标记与 TTL，坏数据按未命中处理', () => {
  const effort = src('Core/ReasoningEffort.swift');
  const cache = effort.slice(effort.indexOf('struct ReasoningEffortCacheEntry'), effort.indexOf('struct ReasoningEffortResolution'));
  assert.match(cache, /var words: \[String\]/);
  assert.match(cache, /var source: ReasoningEffortSource/);
  assert.match(cache, /var updatedAt: Date/);
  assert.match(cache, /let defaults: UserDefaults/);
  assert.match(cache, /static let namespace = "pref\.reasoningEffort"/);
  assert.match(cache, /static let timeToLive: TimeInterval = 30 \* 24 \* 60 \* 60/);
  assert.match(cache, /func entry\(for providerKey: String, now: Date = Date\(\)\) -> ReasoningEffortCacheEntry\?/);
  assert.match(cache, /decoded\.schema == ReasoningEffortCache\.schema/);
  assert.match(cache, /decoded\.key == providerKey/);
  assert.match(cache, /guard age <= ReasoningEffortCache\.timeToLive, age >= -ReasoningEffortCache\.futureSkew/);
  assert.match(cache, /func save\(words: \[String\] = \[\],/);
  assert.match(cache, /source: ReasoningEffortSource,/);
  assert.match(cache, /func markProbed\(_ words: \[String\], for providerKey: String/);
  // storage key 用稳定指纹，不让模型名里的符号直接进 defaults
  assert.match(cache, /func storageKey\(for providerKey: String\) -> String/);
  assert.match(cache, /static func fingerprint\(_ text: String\) -> String/);
  assert.match(cache, /namespace \+ "\." \+ ReasoningEffortCache\.fingerprint\(providerKey\)/);
});

test('解析优先级：探测 → 缓存 → 推断 → 回退，模型族推断保持保守', () => {
  const effort = src('Core/ReasoningEffort.swift');
  const resolver = effort.slice(effort.indexOf('enum ReasoningEffortResolver'), effort.indexOf('@MainActor'));
  assert.match(resolver, /probedWords: \[String\]\? = nil/);
  assert.match(resolver, /source: \.probed/);
  assert.match(resolver, /if let entry = cache\.entry\(for: providerKey, now: now\)/);
  assert.match(resolver, /ReasoningEffortInference\.inferredWords\(forModel: model\)/);
  assert.match(resolver, /source: \.inferred/);
  assert.match(resolver, /source: \.fallback/);
  // 顺序：探测分支必须在缓存分支之前
  assert.ok(resolver.indexOf('source: .probed') < resolver.indexOf('cache.entry(for: providerKey'));
  assert.ok(resolver.indexOf('cache.entry(for: providerKey') < resolver.indexOf('source: .inferred'));
  assert.ok(resolver.indexOf('source: .inferred') < resolver.indexOf('source: .fallback'));

  const inference = effort.slice(effort.indexOf('enum ReasoningEffortInference'), effort.indexOf('struct ReasoningEffortCacheEntry'));
  assert.match(inference, /static func inferredWords\(forModel model: String\) -> \[String\]/);
  assert.match(inference, /m\.contains\("claude"\) \|\| m\.contains\("gemini"\) \|\| m\.contains\("deepseek"\)/);
  assert.match(inference, /m\.contains\("gguf"\)/);
  assert.match(inference, /static func containsToken\(_ text: String, _ token: String\) -> Bool/);
  // 推断只给白名单内的内置档，不含 default
  assert.doesNotMatch(inference, /\.default/);
});

test('进程内记忆只做缓存，不改变解析结论', () => {
  const effort = src('Core/ReasoningEffort.swift');
  const memo = effort.slice(effort.indexOf('final class ReasoningEffortMemo'));
  assert.match(memo, /static let shared = ReasoningEffortMemo\(\)/);
  assert.match(memo, /func resolution\(providerKey: String,/);
  assert.match(memo, /func recordProbe\(_ words: \[String\],/);
  assert.match(memo, /func invalidate\(\)/);
});

test('ChatView 使用紧凑思考按钮和上浮离散滑杆弹窗', () => {
  const chat = src('Views/ChatView.swift');
  assert.match(chat, /private var effortButton: some View/);
  assert.match(chat, /\.popover\(isPresented: \$showEffortPopover/);
  assert.match(chat, /private var effortSliderPopover: some View/);
  assert.match(chat, /Slider\(value: Binding\(/);
  assert.match(chat, /in: 0\.\.\.Double\(last\), step: 1/);
  assert.match(chat, /\.snappy\(duration: 0\.22\)/);
  assert.match(chat, /\.sensoryFeedback\(\.selection/);
  assert.match(chat, /ReasoningMeteorField\(active: menu\.selected\.intensity == 5\)/);
  assert.match(chat, /frame\(width: 300, height: 116\)/);
  assert.match(chat, /DSHInputChipStore\.shared\.active/);
  assert.doesNotMatch(chat, /DSHInputChipBar\(\)/);
});

test('SettingsView 与 ModelParamsSheet 的固定列表改用统一目录', () => {
  const settings = src('Views/SettingsView.swift');
  const sheet = src('Views/ModelParamsSheet.swift');
  for (const file of [settings, sheet]) {
    assert.doesNotMatch(file, /Text\("不设置"\)\.tag\("default"\)/);
    assert.doesNotMatch(file, /Text\("关闭"\)\.tag\("none"\)/);
    assert.match(file, /Picker\("思考强度", selection: \$\w+\) \{\s*ForEach\(effortOptions\) \{ option in\s*Text\(option\.title\)\.tag\(option\.id\)/);
    assert.match(file, /ReasoningEffortCatalog\.options\(\)/);
    assert.match(file, /ReasoningEffortMemo\.shared\.resolution\(/);
    assert.match(file, /ReasoningEffortCatalog\.providerKey\(kind: p\.kind\.rawValue,/);
    assert.match(file, /effortOptions = \w+\.options\(current: p\.reasoningEffort\)/);
    assert.match(file, /ReasoningEffortCatalog\.wireValue\(/);
  }
  // SettingsView 展示候选来源，ModelParamsSheet 保持原有说明
  assert.match(settings, /候选来源：\\\(effortSource\.label\)/);
  assert.match(sheet, /reasoning_effort/);
});

test('发送口径与 LLM.applyCommon 一致：default 不写 reasoning_effort，自定义词原样发送', () => {
  const effort = src('Core/ReasoningEffort.swift');
  const llm = src('Core/LLM.swift');
  const models = src('Core/Models.swift');
  // 目录不改变 Provider 字段类型，仍是可空 String
  assert.match(models, /var reasoningEffort: String\? = nil/);
  // LLM 侧仍是“有值且不是 default 才发送”
  assert.match(llm, /if let re = p\.reasoningEffort, !re\.isEmpty, re != "default" \{/);
  assert.match(llm, /body\["reasoning_effort"\] = re/);
  // 目录的 defaultWord 与 LLM 的判断字面量必须一致
  assert.match(effort, /static let defaultWord = "default"/);
  assert.match(effort, /guard let word = sanitizeWord\(raw\), word != defaultWord else \{ return nil \}/);
  assert.match(effort, /var wireValue: String\? \{ isDefault \? nil : id \}/);
  // 目录模块本身不引用任何受保护的运行时模块
  for (const banned of ['GGUFEngine', 'LLMStream', 'DevHTTPServer', 'BrowserBus', 'FilePick', 'MinisExchangeView', 'LLMService']) {
    assert.doesNotMatch(effort, new RegExp(banned), `目录模块不应依赖 ${banned}`);
  }
  // 视图只用目录、不复制目录逻辑：不出现手写的档位 switch
  const chat = src('Views/ChatView.swift');
  const button = chat.slice(chat.indexOf('private var effortButton: some View {'),
                            chat.indexOf('private func setEffort(_ v: String) {'));
  assert.doesNotMatch(button, /case "low"|case "medium"|case "high"|case "none"/);
  assert.match(chat, /private var effortLabel: String \{ effortMenu\.selected\.shortTitle \}/);
});
