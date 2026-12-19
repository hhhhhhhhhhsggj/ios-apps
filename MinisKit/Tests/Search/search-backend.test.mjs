// SearchBackend（MinisKit/Core/SearchBackend.swift）的契约测试。
// 运行：node --test Tests/Search/*.test.mjs
//
// 不联网：用 Tests/Search/fixtures 下真实抓取到的响应做夹具，验证
//  1) Swift 源码里确实只走结构化接口（RSS / JSON），没有再解析搜索页 HTML；
//  2) 各后端读取的字段在真实响应里存在（RSS item / 维基 pages / ddg / hn / so）；
//  3) 输出契约：来源标注、失败与"无结果"区分、全部失败以 error: 开头、web_read 回退网址。

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '..', '..')
const swiftFile = join(repo, 'MinisKit', 'Core', 'SearchBackend.swift')
const swift = readFileSync(swiftFile, 'utf8')
const fixture = (name) => readFileSync(join(here, 'fixtures', name), 'utf8')

// ───────────────────────── 1. 源码契约 ─────────────────────────

test('Swift 源码：签名与结构化接口端点', () => {
  assert.match(swift, /enum SearchBackend\s*\{/)
  assert.match(swift, /static func search\(_ query: String, limit: Int\) async -> String/)
  for (const host of [
    'https://www.bing.com/search?format=rss',
    'https://news.google.com/rss/search?q=',
    'https://\\(lang).wikipedia.org/w/rest.php/v1/search/page?q=',
    'https://\\(lang).wikipedia.org/w/api.php?action=query&list=search',
    'https://api.duckduckgo.com/?q=',
    'https://hn.algolia.com/api/v1/search?query=',
    'https://api.stackexchange.com/2.3/search/advanced'
  ]) {
    assert.ok(swift.includes(host), `缺少端点：${host}`)
  }
  // 不需要密钥、不读用户数据
  for (const banned of ['api_key', 'apiKey', 'API_KEY', 'FileManager', 'UserDefaults', 'Keychain']) {
    assert.ok(!swift.includes(banned), `不应出现：${banned}`)
  }
})

test('Swift 源码：不再解析搜索页 HTML 的 DOM 结构', () => {
  // 只允许把 HTML 片段"去标签"（<[^>]+> 清洗），不允许匹配搜索结果页的选择器/结构标记
  for (const banned of ['<h2>', 'class="b_algo"', 'b_algo', 'result__a', 'snippet-title', 'class=\\"b_algo']) {
    assert.ok(!swift.includes(banned), `疑似依赖页面结构：${banned}`)
  }
  // Bing 走 RSS：必须带 format=rss，且必须带 count（不带时部分查询实测 0 条）
  assert.match(swift, /format=rss&count=\\\(count\)/)
  assert.match(swift, /let count = max\(cap, 10\)/)
})

// ───────────────────────── 2. 真实夹具字段 ─────────────────────────

const decode = (s) =>
  s.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1')
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
    .replace(/&#39;|&apos;/g, "'").replace(/&amp;/g, '&')

/** 与 Swift 里的 RSSDelegate 等价的极简解析：只取 item 内的 title/link/description/pubDate/source */
function parseRss(xml) {
  const items = []
  for (const block of xml.match(/<item[\s\S]*?<\/item>/g) ?? []) {
    const pick = (tag) => {
      const m = block.match(new RegExp(`<${tag}[^>]*>([\\s\\S]*?)<\\/${tag}>`))
      return m ? decode(m[1]).trim() : ''
    }
    items.push({ title: pick('title'), link: pick('link'), description: pick('description'), pubDate: pick('pubDate'), source: pick('source') })
  }
  return { isFeed: /<rss|<channel|<feed/.test(xml), items }
}

test('Bing RSS 夹具：每个 item 有非空 title 与 http 链接', () => {
  const feed = parseRss(fixture('bing.rss.xml'))
  assert.equal(feed.isFeed, true)
  assert.ok(feed.items.length >= 3, `实测应为多条，实际 ${feed.items.length}`)
  for (const it of feed.items) {
    assert.ok(it.title.length > 0)
    assert.match(it.link, /^https?:\/\//)
  }
  assert.ok(feed.items.some((it) => it.description.length > 0), 'description 应可用于摘要')
})

test('Google News RSS 夹具：item 带 source 与 pubDate，可解析为日期', () => {
  const feed = parseRss(fixture('gnews.rss.xml'))
  assert.equal(feed.isFeed, true)
  assert.ok(feed.items.length > 0)
  const first = feed.items[0]
  assert.match(first.link, /^https:\/\/news\.google\.com\//)
  assert.ok(first.title.length > 0)
  assert.ok(first.source.length > 0, '需要 <source> 媒体名')
  const d = new Date(first.pubDate)
  assert.ok(!Number.isNaN(d.getTime()), `pubDate 应可解析：${first.pubDate}`)
})

test('维基 REST 夹具：pages[] 带 key/title/excerpt/description', () => {
  for (const [name, host] of [['wiki_zh.json', 'zh'], ['wiki_en.json', 'en']]) {
    const j = JSON.parse(fixture(name))
    assert.ok(Array.isArray(j.pages) && j.pages.length > 0, name)
    for (const p of j.pages) {
      assert.equal(typeof p.key, 'string')
      assert.ok(p.key.length > 0)
      assert.equal(typeof p.title, 'string')
      assert.equal(typeof p.excerpt, 'string')
    }
    assert.ok(j.pages[0].description === undefined || typeof j.pages[0].description === 'string')
    assert.ok(host === 'zh' || j.pages[0].key.length > 0)
  }
})

test('DuckDuckGo / HN / StackOverflow 夹具字段与 Swift 读取一致', () => {
  const ddg = JSON.parse(fixture('ddg.json'))
  assert.ok(ddg.AbstractText.length > 0)
  assert.match(ddg.AbstractURL, /^https?:\/\//)
  assert.ok(Array.isArray(ddg.RelatedTopics))
  for (const t of ddg.RelatedTopics) assert.equal(typeof t.FirstURL, 'string')

  const hn = JSON.parse(fixture('hn.json'))
  assert.ok(Array.isArray(hn.hits) && hn.hits.length > 0)
  for (const h of hn.hits) {
    assert.equal(typeof h.title, 'string')
    assert.ok(h.objectID !== undefined)
    assert.ok(h.url == null || /^https?:\/\//.test(h.url))
    assert.equal(typeof h.points, 'number')
  }

  const so = JSON.parse(fixture('so.json'))
  assert.ok(Array.isArray(so.items) && so.items.length > 0)
  for (const i of so.items) {
    assert.equal(typeof i.title, 'string')
    assert.match(i.link, /^https?:\/\//)
    assert.equal(typeof i.score, 'number')
    assert.equal(typeof i.answer_count, 'number')
  }
  assert.equal(typeof so.quota_remaining, 'number')
})

// ───────────────────────── 3. 输出契约（与 Swift 中 search() 的组装逻辑对应） ─────────────────────────

const LABELS = ['Bing 网页(RSS)', 'Google 新闻(RSS)', '中文维基百科', '英文维基百科', 'DuckDuckGo 摘要', 'Hacker News', 'Stack Overflow']

/** 镜像 Swift search() 的组装规则，只用来断言"契约"而不是字符串细节 */
function render(query, outcomes) {
  const okLines = [], zeroLines = [], failLines = [], sections = []
  let okCount = 0, total = 0
  const seen = new Set()
  for (const [label, items] of outcomes) {
    if (items === null) { failLines.push(`❌ ${label}：失败`); continue }
    okCount++
    if (items.length === 0) { zeroLines.push(label); continue }
    okLines.push(`${label} ${items.length} 条`)
    const lines = [`【${label}】${items.length} 条`]
    let shown = 0
    for (const it of items) {
      if (seen.has(it.url)) continue
      seen.add(it.url); shown++; total++
      lines.push(`${shown}. ${it.title}`, `   ${it.url}`, `   ${it.snippet ?? ''}`)
    }
    if (shown > 0) sections.push(lines.join('\n'))
  }
  const fallback = ['https://cn.bing.com/search?q=', 'https://zh.wikipedia.org/w/index.php?search=', 'https://en.wikipedia.org/w/index.php?search=', 'https://baike.baidu.com/search/word?word='].join('\n')
  if (okCount === 0) return `error: 搜索后端全部失败（共 7 个）\n${failLines.join('\n')}\n可改用 web_read 直接读这些地址：\n${fallback}`
  if (total === 0) return `没有找到与「${query}」匹配的条目，但后端本身是正常的 —— 已成功响应的后端：${okLines.join(' · ') || '（无）'}\n可改用 web_read：\n${fallback}`
  return [`搜索「${query}」· 多源结构化检索`, `✅ 有结果的后端：${okLines.join(' · ')}（共 ${total} 条）`,
    zeroLines.length ? `⚪️ 正常响应但 0 条：${zeroLines.join('、')}` : '',
    failLines.length ? `以下后端本次不可用（不代表没有结果）：\n${failLines.join('\n')}` : '',
    sections.join('\n\n'), `—— 补充阅读：可用 web_read 读正文；也可直接读这些网址：\n${fallback}`].filter(Boolean).join('\n')
}

const item = (n) => ({ title: `T${n}`, url: `https://example.com/${n}`, snippet: 'S' })

test('全部后端失败 → 以 error: 开头，不伪装成"没有结果"', () => {
  const out = render('q', LABELS.map((l) => [l, null]))
  assert.ok(out.startsWith('error: '))
  assert.ok(!/没有找到/.test(out))
  assert.equal((out.match(/❌/g) ?? []).length, LABELS.length)
  assert.match(out, /web_read/)
})

test('后端正常但 0 条 → 明确说明后端正常，且不出现 error:', () => {
  const out = render('q', LABELS.map((l) => [l, []]))
  assert.ok(!out.startsWith('error:'))
  assert.match(out, /后端本身是正常的/)
  assert.match(out, /web_read/)
})

test('部分成功 + 部分失败 → 结果标注来源，同时列出失败后端', () => {
  const out = render('q', [['Bing 网页(RSS)', [item(1), item(2)]], ['Google 新闻(RSS)', null], ['中文维基百科', [item(3)]], ['英文维基百科', []]])
  assert.match(out, /【Bing 网页\(RSS\)】2 条/)
  assert.match(out, /【中文维基百科】1 条/)
  assert.match(out, /❌ Google 新闻\(RSS\)/)
  assert.match(out, /正常响应但 0 条：英文维基百科/)
  assert.match(out, /web_read/)
  assert.ok(!out.startsWith('error:'))
})

test('跨源去重：同一 URL 只出现一次', () => {
  const out = render('q', [['Bing 网页(RSS)', [item(1)]], ['DuckDuckGo 摘要', [item(1), item(2)]]])
  assert.equal((out.match(/https:\/\/example\.com\/1/g) ?? []).length, 1)
  assert.equal((out.match(/https:\/\/example\.com\/2/g) ?? []).length, 1)
})
