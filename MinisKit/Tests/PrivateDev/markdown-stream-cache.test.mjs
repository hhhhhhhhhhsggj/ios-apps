import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
const root = join(process.cwd(), 'MinisKit');
const read = p => readFileSync(join(root, p), 'utf8');

test('流式回复不在主线程每个 token 重新解析整段 Markdown', () => {
  const md = read('Views/MarkdownView.swift');
  assert.match(md, /@State private var cachedText/);
  assert.match(md, /@State private var cachedBlocks/);
  assert.match(md, /\.task\(id: text\)/);
  assert.match(md, /Task\.sleep\(nanoseconds: 240_000_000\)/);
  assert.match(md, /Task\.detached\(priority: \.utility\) \{ Self\.parse\(source\) \}/);
  assert.match(md, /guard !Task\.isCancelled, source == text else \{ return \}/);
  assert.match(md, /private static func parse\(_ text: String\) -> \[Block\]/);
  assert.doesNotMatch(md, /private var blocks: \[Block\]/);
});
