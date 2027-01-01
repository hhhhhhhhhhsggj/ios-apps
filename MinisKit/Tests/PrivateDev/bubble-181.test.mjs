import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const view = name => readFileSync(new URL(`../../MinisKit/Views/${name}.swift`, import.meta.url), 'utf8');
const bubble = view('LumoBubbleContent');
const chat = view('ChatView');
const text = bubble.slice(bubble.indexOf('private func textView('));

test('消息行的四种角色分别渲染，独立工具与分组工具使用同一回执类型', () => {
  const kinds = bubble.match(/enum Kind\s*\{\s*case ([^}]+)\}/)[1].split(',').map(s => s.trim());
  for (const role of ['user', 'assistant', 'system', 'tool']) {
    assert.ok(kinds.includes(role), role);
    assert.match(chat, new RegExp(`case \\.${role}:\\s*kind\\s*=\\s*\\.${role}\\b`));
    if (role !== 'tool') assert.match(bubble, new RegExp(`case \\.${role}:\\s*${role}Body\\b`));
  }
  assert.match(view('ToolReceipt'), /struct ToolReceipt:\s*View\s*\{\s*let message:\s*ChatMessage/);
  assert.match(bubble, /case \.tool:\s*ToolReceipt\(message:\s*message\)/);
  assert.match(view('LumoChatControls'), /ToolReceipt\(message:\s*value\)/);
});

test('简洁气泡使用适应明暗模式的前景色，文本和展开按钮共用气泡内边距', () => {
  assert.match(bubble, /if !message\.text\.isEmpty\s*\{\s*textView\(plain && minimal \? \.primary : \.white\)\s*\.padding\(\.horizontal, 14\)\s*\.padding\(\.vertical, 9\)\s*\.background/);
  assert.match(bubble, /if plain && minimal \{[^}]*\.secondarySystemBackground/);
  assert.match(bubble, /LumoPalette\.gradient\(palette,[\s\S]*\.fill\(theme\.userBG\)/);
  assert.match(text, /MarkdownView\(text: visible, fontSize: font, textColor: color\)/);
  assert.match(text, /Button\(expansionTitle\)[\s\S]*?\.foregroundStyle\(color\)/);
});

test('图片和文件独立于正文，助手保留折叠思考及流式工具提示', () => {
  assert.match(bubble, /LumoChatThumbnail\([\s\S]*?\battachment\s*if !message\.text\.isEmpty/);
  assert.match(bubble, /message\.fileText/);
  assert.match(bubble, /ReasoningBubble\([\s\S]*?textView\(textColor\)[\s\S]*?message\.toolCalls\.isEmpty && streaming/);
});

test('用户与助手共享有界字符预览和双向切换，生成中不求全文字数', () => {
  assert.match(text, /let prefix = message\.text\.prefix\(1500\)\s*let isLong = prefix\.endIndex != message\.text\.endIndex/);
  assert.match(text, /let collapsed = isLong && !expanded\s*let visible = collapsed \? String\(prefix\) \+ "\\n\\n…" : message\.text/);
  assert.match(text, /if collapsed \|\| streaming \|\| [^{]+\{\s*plainText\(visible\)/);
  assert.match(text, /if isLong \{\s*Button\(expansionTitle\) \{ setExpanded\(!expanded\) \}/);
  assert.match(chat, /expanded:\s*expanded,\s*setExpanded:\s*\{\s*expanded\s*=\s*\$0/);
  assert.match(text, /if expanded \{ return kind == \.user \? "收起长消息" : "收起长回复"/);
  assert.match(text, /if streaming \{ return "展开全文 · 生成中" \}\s*return "[^"\n]*message\.text\.count/);
  assert.equal(bubble.match(/message\.text\.count/g)?.length, 1);
});

test('预览边界镜像：1500 个字素不折叠，多一个字符可展开并再次收起', () => {
  const limit = Number(text.match(/message\.text\.prefix\((\d+)\)/)[1]);
  const graphemes = new Intl.Segmenter('zh', { granularity: 'grapheme' });
  function preview(value, expanded) {
    let n = 0;
    for (const { index } of graphemes.segment(value)) {
      if (n++ === limit) return expanded ? value : value.slice(0, index) + '\n\n…';
    }
    return value;
  }
  const edge = '汉'.repeat(1498) + 'e\u0301👩‍💻';
  assert.equal(preview('', false), '');
  assert.equal(preview(edge, false), edge);
  const long = edge + '尾';
  assert.equal(preview(long, false), edge + '\n\n…');
  assert.equal(preview(long, true), long);
  assert.equal(preview(long, false), edge + '\n\n…');
});
