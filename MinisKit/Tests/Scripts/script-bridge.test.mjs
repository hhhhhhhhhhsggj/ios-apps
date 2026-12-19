// Core/Scripts.swift 的 JS 运行桥（JavaScriptCore）回归测试。
//
// JavaScriptCore 本身跑不了 Node，但注入到用户代码之前的引导脚本
// （Core/ScriptRunOptions.swift 里的 `ScriptJSBridge.bootstrap`）是纯 JS，
// 这里直接从 Swift 源码里抠出这段文本，在 vm 里按同样的注入方式跑一遍，
// 确认 argv / args / stdin / readline / read / print / console / process 的行为。
//
// 运行：node --test Tests/Scripts/*.test.mjs

import assert from 'node:assert/strict'
import { test } from 'node:test'
import vm from 'node:vm'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const swiftPath = join(here, '..', '..', 'MinisKit', 'Core', 'ScriptRunOptions.swift')
const swiftSource = readFileSync(swiftPath, 'utf8')

function swiftBootstrap() {
  const marker = 'static let bootstrap = """'
  const start = swiftSource.indexOf(marker)
  assert.ok(start >= 0, '找不到 ScriptJSBridge.bootstrap')
  const after = swiftSource.indexOf('\n', start) + 1
  const end = swiftSource.indexOf('\n    """', after)
  assert.ok(end > after, '找不到 bootstrap 的结束标记')
  const raw = swiftSource.slice(after, end)
  // Swift 多行字符串：去掉每行 4 个空格的缩进，再把源码里的 \\ 还原成 \
  const dedented = raw.split('\n')
    .map(l => (l.startsWith('    ') ? l.slice(4) : l))
    .join('\n')
  return dedented.split('\\\\').join('\\')
}

const BOOTSTRAP = swiftBootstrap()

/** 复刻 ScriptJSBridge.evaluate 的注入顺序：先引导脚本，再用户代码 */
function runBridge({ code, name = 'main.js', args = [], stdin = '' }) {
  const out = []
  const sandbox = {
    __lumoName: name,
    __lumoArgs: args,
    __lumoStdin: stdin,
    __lumoEmit: s => out.push(String(s)),
  }
  vm.createContext(sandbox)
  vm.runInContext(BOOTSTRAP, sandbox, { filename: 'lumo://bootstrap.js' })
  const result = vm.runInContext(code, sandbox, { filename: 'lumo://' + name })
  return { output: out.join(''), result, ctx: sandbox }
}

test('引导脚本本身不产生输出，也不改写注入的 argv/stdin', () => {
  const { output, ctx } = runBridge({ code: '1;', args: ['a'], stdin: 'x\n' })
  assert.equal(output, '')
  assert.deepEqual([...ctx.__lumoArgs], ['a'])
  assert.equal(ctx.__lumoStdin, 'x\n')
})

test('argv = [脚本名] + 参数，args 只有参数，带空格和引号原样保留', () => {
  const args = ['hello world', 'it\'s "quoted"', '--flag=1', '']
  const { output, ctx } = runBridge({
    code: `console.log(JSON.stringify(argv)); console.log(args.length);`,
    name: 'demo.js',
    args,
  })
  assert.deepEqual([...ctx.argv], ['demo.js', ...args])
  assert.deepEqual([...ctx.args], args)
  assert.equal(output, JSON.stringify(['demo.js', ...args]) + '\n4\n')
})

test('readline 按行给 stdin，末尾换行不产生多余空行，读尽返回 null', () => {
  const { output } = runBridge({
    code: `
      var a = readline(), b = readline(), c = readline();
      console.log(a); console.log(b); console.log(c === null ? 'NULL' : c);
    `,
    stdin: '第一行\n第二行\n',
  })
  assert.equal(output, '第一行\n第二行\nNULL\n')
})

test('readline 保留中间空行，read() 拿走剩余全部并规范化 CRLF', () => {
  const { output } = runBridge({
    code: `
      console.log(readline());
      var rest = read();
      console.log(JSON.stringify(rest));
      console.log(readline() === null ? 'EOF' : 'MORE');
    `,
    stdin: 'a\r\n\r\nb\r\nc\n',
  })
  // 规范化后是 a / 空行 / b / c：read() 拿走剩下的「空行 + b + c」
  assert.equal(output, 'a\n"\\nb\\nc"\nEOF\n')
})

test('stdin 为空字符串时 readline() 立刻返回 null', () => {
  const { output } = runBridge({ code: `console.log(readline() === null ? 'NULL' : 'NOPE');` })
  assert.equal(output, 'NULL\n')
})

test('print / console.log 把对象按 JSON 输出，undefined 输出字符串 undefined', () => {
  const { output } = runBridge({
    code: `print(1, 'a', {x: 1}); console.log([1, 2]); console.info(undefined);`,
  })
  assert.equal(output, '1 a {"x":1}\n[1,2]\nundefined\n')
})

test('process.argv 与 argv 同源，exit 只是 no-op，脚本继续执行', () => {
  const { output, ctx } = runBridge({
    code: `process.exit(3); process.stdout.write('after\\n'); console.log(process.argv.length);`,
    args: ['x'],
  })
  assert.equal(output, 'after\n2\n')
  assert.deepEqual([...ctx.process.argv], ['main.js', 'x'])
})

test('每次运行都是新上下文：上一次声明的全局变量不会留给下一次', () => {
  const first = runBridge({ code: `var leak = 42; console.log(leak);` })
  assert.equal(first.output, '42\n')
  const second = runBridge({ code: `console.log(typeof leak);` })
  assert.equal(second.output, 'undefined\n')
})

test('用户代码的结果值会被 evaluateScript 取到（模拟 evaluate 的返回值收集）', () => {
  const { result, ctx } = runBridge({ code: `argv.length + args.length;`, args: ['a', 'b'] })
  // argv = [main.js, a, b] → 3，args = 2
  assert.equal(result, 5)
  assert.equal(typeof ctx.print, 'function')
  assert.equal(typeof ctx.__lumoFormat, 'function')
})
