import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const read = file => readFileSync(new URL('../../MinisKit/' + file, import.meta.url), 'utf8')
const bus = read('Core/BrowserBus.swift')
const view = read('Views/BrowserView.swift')
const tools = read('Core/Tools.swift')
function section(start, end) {
  const i = bus.indexOf(start), j = bus.indexOf(end, i + start.length)
  assert.ok(i >= 0 && j > i, `${start} … ${end}`)
  return bus.slice(i, j)
}
const method = name => section(`func ${name}(`, '\n    }')

// 两条谓词在 Swift、JS 中均为布尔表达式；直接执行源码中的条件而不是另造一套规则。
test('接管、立刻交还、下一步与旧结果竞态；独立页不受接管影响', () => {
  const start = section('private var canAutomate: Bool {', '\n    }').split('\n')[1]
  const current = method('isCurrent').split('\n')[1]
  const state = { isolated:false, isUserInControl:false, isAIDriving:false, generation:9, ticket:9, Task:{ isCancelled:false } }
  function expect(canStart, canFinish) {
    assert.equal(runInNewContext(start, state), canStart)
    assert.equal(runInNewContext(current, state), canFinish)
  }
  expect(true, true)
  state.isAIDriving = true; expect(false, true)
  state.generation++; state.isUserInControl = true; state.isAIDriving = false; expect(false, false)
  state.isolated = true; expect(true, true)
  state.isolated = false; state.isUserInControl = false; expect(true, false)
  state.isAIDriving = true; expect(false, false)
  state.ticket = state.generation; expect(false, true)
  state.Task.isCancelled = true; expect(false, false)
  assert.match(method('takeControl'), /guard !isolated, !isUserInControl[\s\S]*generation &\+= 1[\s\S]*isUserInControl = true[\s\S]*retireNavigation\(\)[\s\S]*webView.stopLoading\(\)/)
  assert.match(method('endAutomation'), /if generation == ticket \{ isAIDriving = false/)
  assert.doesNotMatch(method('closeByUser') + method('reveal'), /handBack|isUserInControl/)
  assert.doesNotMatch(method('handBack'), /webView|ChatEngine|Task|readText/)
})

test('工具表逐项核对；接管不靠遮罩，手动入口不走模型执行器', () => {
  const routes = [...tools.matchAll(/case "(browser_\w+)":\s*return await BrowserBus.shared\.(\w+)\(/g)]
  assert.ok(routes.length >= 6)
  for (const name of [...routes.map(m => m[2]), 'open', 'openFile', 'handoffToAI']) {
    const body = method(name)
    assert.match(body, /\{\s*?(?:let ticket = generation\s*)?guard (?:let ticket = beginAutomation\(\)|canAutomate)/, name)
    if (body.includes('beginAutomation()')) {
      assert.match(body, /defer \{ endAutomation\(ticket\) \}/)
      for (const line of body.matchAll(/await (?:evaluate|Task\.sleep)\(.*\n([^\n]+)/g)) assert.match(line[1], /guard isCurrent\(ticket\)/, name)
    }
  }
  assert.match(method('evaluate'), /guard let self, self.isCurrent\(ticket\)[\s\S]*?else if let r = result/)
  assert.match(method('prepareDraftByUser'), /await self.handoffToAI\(\)\s*guard self.isCurrent\(ticket\)/)
  assert.equal((method('openLocalSite').match(/self.navigationID == request/g) || []).length, 2)
  assert.equal((bus.match(/guard accepts\(navigation\)/g) || []).length, 4)
  assert.match(bus, /NSHashTable<WKNavigation>\(options: \[.weakMemory, .objectPointerPersonality\]/)
  for (const ui of [view, section('struct WebSheet:', 'extension String')]) {
    assert.match(ui, /BrowserControlBar\(\)/)
    assert.match(ui, /BrowserHistoryControls\(\)/)
    assert.match(ui, /bus\.browseByUser\(address\)/)
    assert.doesNotMatch(ui, /bus\.(goBack|navigate|handBack)\(/)
  }
  for (const name of ['browseByUser','backByUser','forwardByUser','reload']) {
    assert.doesNotMatch(method(name), /canAutomate|beginAutomation|isUserInControl|ChatEngine|readText/)
  }
  assert.match(bus, /Button\(role: \.destructive\) \{ bus.takeControl\(\) \}/)
  assert.match(bus, /confirmationDialog[\s\S]*?bus.handBack\(\)/)
})

// 把 Swift 多行字面量中的真正共享页脚本装入离线 DOM 替身，拒绝访问输入值。
function script(name) {
  const blocks = [...method(name).matchAll(/"""\n([\s\S]*?)\n        """/g)]
  return blocks.at(-1)[1].replaceAll('\\\\n', '\\n')
}
const execute = (code, document) => runInNewContext(code, { document, URL, NodeFilter:{SHOW_TEXT:4}, getComputedStyle:() => ({ visibility:'visible' }), Event:class {} }, {timeout:1000})

test('离线执行共享页读取脚本：跳过编辑区、表单和消息日志；链接移除参数片段', () => {
  const rows = []
  function add(tag, value, hidden = false) {
    rows.push({
      parentElement: {
        closest(selector) {
          if (selector === 'a[href]') return tag === 'a' ? {href:'https://example.test/help?q=private#more'} : null
          return selector.split(',').includes(tag) ? this : null
        },
        getClientRects: () => hidden ? [] : [1]
      },
      get data() {
        if (!value) assert.fail('不可读区域被访问：' + tag)
        return value
      }
    })
  }
  add('p', '可见正文')
  for (const tag of ['textarea','input','select','form','[role=log]','[contenteditable]','[role=textbox]']) add(tag)
  add('div', '', true)
  add('a', '帮助')
  const code = script('visibleTextScript').replace('\\(min(max(limit, 1), 30000))', '120')
  const result = execute(code, {body:{}, createTreeWalker:() => ({ nextNode:() => rows.shift() })})
  assert.equal(result, '可见正文\n帮助\n\n\n[链接]\n- 帮助 → https://example.test/help')
})

test('点击只执行一次；输入只写不读，敏感字段不触发 focus 或事件', () => {
  let clicks = 0, focus = 0, writes = 0, events = 0, blocked = true
  const target = {
    get value() { assert.fail('不应读取表单值') },
    set value(v) { assert.equal(v, 'demo'); writes++ },
    get innerText() { assert.fail('不应回显目标正文') },
    focus() { focus++ }, click() { clicks++ }, scrollIntoView() {},
    dispatchEvent() { events++ }, matches() { return blocked }
  }
  const doc = { querySelector:() => target }
  const run = name => execute(script(name)
    .replace('\\(Self.jsString(selector))', '"#field"')
    .replace('\\(Self.jsString(value))', '"demo"')
    .replace('\\(isolated ? "true" : "false")', 'false'), doc)
  assert.equal(run('click'), 'clicked')
  assert.equal(clicks, 1)
  assert.match(run('typeText'), /^error:/)
  assert.deepEqual([focus, writes, events], [0, 0, 0])
  blocked = false
  assert.equal(run('typeText'), 'typed')
  assert.deepEqual([focus, writes, events], [1, 1, 2])
})
