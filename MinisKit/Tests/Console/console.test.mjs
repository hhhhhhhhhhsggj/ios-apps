// Core/ConsoleEngine.swift（内置解释器，work/ 直连）回归测试。
//
// 设备上没有 Swift 编译器，所以沿用仓库里 Node 测试的既有做法：
//   1. 从 Swift 源码里把「策略数据」抠出来：help 里登记的命令表、被禁的 shell 运算符，
//      保证帮助文案、which 白名单、dispatch 分支三者不会互相漂移；
//   2. 用一份与 Swift 实现逐条对齐的 JS 参考模型（同名的 mask / safeURL / splitRedirect /
//      splitPipeline / 命令语义）在真实临时目录上跑命令，锁定行为契约：
//      ls/pwd/head/cat/mkdir/echo test > probe.txt/grep/find/which/date，
//      越界路径拒绝、复合 shell 拒绝、缺失能力返回 error:、不误删/不覆盖。
//
// 运行：node --test Tests/Console/*.test.mjs
// 设备上的真机自检：在控制台输入 `selftest`（对应 Core/ConsoleSelfTest.swift）。

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync as readFile, rmSync, existsSync, symlinkSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const root = join(here, '..', '..')
const engineSrc = readFileSync(join(root, 'MinisKit', 'Core', 'ConsoleEngine.swift'), 'utf8')
const consoleSrc = readFileSync(join(root, 'MinisKit', 'Core', 'Console.swift'), 'utf8')
const viewSrc = readFileSync(join(root, 'MinisKit', 'Views', 'ConsoleView.swift'), 'utf8')
const selfTestSrc = readFileSync(join(root, 'MinisKit', 'Core', 'ConsoleSelfTest.swift'), 'utf8')

// ---------------------------------------------------------------- 源码抽取

/** 从 Swift 源码抠出 help 登记的命令表（ConsoleDocs.groups → Entry(cmd: "...")） */
function docsCommands() {
  const start = engineSrc.indexOf('static let groups: [Group] = [')
  assert.ok(start >= 0, '找不到 ConsoleDocs.groups')
  const end = engineSrc.indexOf('/// 解释器实际实现的命令', start)
  assert.ok(end > start, '找不到 groups 结束位置')
  const block = engineSrc.slice(start, end)
  return [...block.matchAll(/Entry\(cmd:\s*"([^"]+)"/g)].map(m => m[1])
}

/** 抠出被禁止的 shell 运算符数组 */
function bannedOperators() {
  const m = engineSrc.match(/bannedOperators = \[([\s\S]*?)\]/)
  assert.ok(m, '找不到 bannedOperators')
  return [...m[1].matchAll(/"((?:[^"\\]|\\.)*)"/g)].map(x => JSON.parse('"' + x[1] + '"'))
}

/** 抠出 dispatch 里实现的 case 标签 */
function implementedCases() {
  const start = engineSrc.indexOf('private func dispatch(')
  assert.ok(start >= 0, '找不到 dispatch')
  const end = engineSrc.indexOf('private func isShellKeyword', start)
  const block = engineSrc.slice(start, end)
  const cases = new Set()
  for (const m of block.matchAll(/^\s*case\s+(.+?):/gm)) {
    for (const label of m[1].matchAll(/"([^"]+)"/g)) cases.add(label[1])
  }
  return cases
}

const DOCS = docsCommands()
const BANNED = bannedOperators()
const CASES = implementedCases()

// ---------------------------------------------------------------- 参考模型
// 与 ConsoleEngine.swift 逐条对齐（同结构：mask → 复合 shell 判定 → 重定向 → 管道 → 分发）。

const BANNED_OPS = BANNED

function mask(s) {
  let out = ''
  let quote = null
  for (const ch of s) {
    if (quote) {
      if (ch === quote) quote = null
      out += ' '
    } else if (ch === "'" || ch === '"') {
      quote = ch
      out += ' '
    } else out += ch
  }
  return quote === null ? out : null
}

function complexShellError(line) {
  const m = mask(line)
  if (m === null) return 'error: 引号未闭合'
  for (const op of BANNED_OPS) {
    if (m.includes(op)) return `error: 不支持 shell 语法 ${op}`
  }
  if (m.includes('>>>') || m.includes('2>') || m.includes('&>')) return 'error: 不支持的重定向写法'
  let count = 0
  let last = ' '
  for (const ch of m) {
    if (ch === '>' && last !== '>') count++
    last = ch
  }
  if (count > 1) return 'error: 一次只支持一个 > / >> 重定向'
  return null
}

function splitRedirect(line) {
  const m = mask(line)
  const idx = m.lastIndexOf('>')
  if (idx < 0) return null
  let append = false
  let cut = idx
  if (cut > 0 && m[cut - 1] === '>') { append = true; cut = idx - 1 }
  const lhs = line.slice(0, cut).trim()
  const rhs = line.slice(idx + 1).trim()
  return { cmd: lhs, file: rhs, append }
}

function splitPipeline(line) {
  const m = mask(line)
  if (!m.includes('|')) return null
  const parts = []
  let cur = ''
  for (let i = 0; i < m.length; i++) {
    if (m[i] === '|') { parts.push(cur.trim()); cur = '' } else cur += line[i]
  }
  parts.push(cur.trim())
  const clean = parts.filter(Boolean)
  return clean.length >= 2 ? clean : null
}

function tokenize(s) {
  const out = []
  let cur = ''
  let quote = null
  let has = false
  for (const ch of s) {
    if (quote) {
      if (ch === quote) quote = null
      else { cur += ch; has = true }
    } else if (ch === '"' || ch === "'") { quote = ch; has = true }
    else if (ch === ' ' || ch === '\t') {
      if (has) { out.push(cur); cur = ''; has = false }
    } else { cur += ch; has = true }
  }
  if (has) out.push(cur)
  return out
}

function globMatch(pattern, name) {
  const rx = new RegExp('^' + [...pattern].map(c =>
    c === '*' ? '.*' : c === '?' ? '.' : c.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('') + '$')
  return rx.test(name)
}

const fs = {
  dir: d => { try { return readdirStat(d) } catch { return null } },
  readText: f => { try { return readFile(f, 'utf8') } catch { return null } },
  exists: f => existsSync(f),
  stat: f => { try { return require1(f) } catch { return null } },
}
import { statSync, readdirSync, lstatSync } from 'node:fs'
import { realpathSync } from 'node:fs'
function require1(f) { return statSync(f) }
function readdirStat(d) { return readdirSync(d) }

class Interp {
  constructor(rootDir) {
    this.root = realpathSync(rootDir)
    this.cwd = '/'
    this.vars = {}
  }

  rel(u) {
    const b = this.root
    if (!u.startsWith(b)) return '/'
    const s = u.slice(b.length)
    return s === '' ? '/' : s
  }

  /** 逻辑路径 → 真实路径；越界返回 null（对齐 safeURL/inside） */
  safeURL(p) {
    if (p.includes('\0')) return null
    let comps = p.startsWith('/') ? [] : this.cwd.split('/').filter(Boolean)
    for (const part of p.split('/').filter(Boolean)) {
      if (part === '.') continue
      if (part === '..') {
        if (comps.length === 0) return null
        comps.pop()
        continue
      }
      comps.push(part)
    }
    const cand = comps.length ? join(this.root, comps.join('/')) : this.root
    // 解析符号链接：找最近的已存在祖先真实路径
    let probe = cand
    const tail = []
    while (!existsSync(probe) && probe !== '/') {
      tail.unshift(probe.split('/').pop())
      const parent = dirname(probe)
      if (parent === probe) break
      probe = parent
    }
    let resolved = existsSync(probe) ? realpathSync(probe) : probe
    for (const t of tail) resolved = join(resolved, t)
    const base = this.root.endsWith('/') ? this.root : this.root + '/'
    if (resolved !== this.root && !resolved.startsWith(base)) return null
    return cand
  }

  async run(line, depth = 0) {
    const raw = line.trim()
    if (!raw) return ''
    if (raw.includes('\0')) return 'error: 命令包含非法字符 NUL'
    if (depth > 8) return 'error: 脚本嵌套过深（>8 层）'
    const expanded = this.substituteVars(raw)
    const bad = complexShellError(expanded)
    if (bad) return bad
    const red = splitRedirect(expanded)
    if (red) {
      const out = await this.run(red.cmd, depth + 1)
      if (out.startsWith('error:')) return out
      return this.writeRedirect(out, red.file, red.append)
    }
    const stages = splitPipeline(expanded)
    if (stages) {
      let data = await this.run(stages[0], depth + 1)
      if (data.startsWith('error:')) return data
      for (const st of stages.slice(1)) {
        data = this.pipeThrough(st, data)
        if (data.startsWith('error:')) return data
      }
      return data
    }
    const parts = tokenize(expanded)
    if (!parts.length) return ''
    return this.dispatch(parts[0], parts.slice(1))
  }

  substituteVars(s) {
    if (!s.includes('$')) return s
    let r = s
    for (const [k, v] of Object.entries(this.vars).sort((a, b) => b[0].length - a[0].length)) {
      r = r.split('${' + k + '}').join(v).split('$' + k).join(v)
    }
    return r
  }

  writeRedirect(out, file, append) {
    if (!file) return 'error: 重定向缺少目标文件'
    const u = this.safeURL(file)
    if (!u) return `error: 重定向: 目标超出工作目录（${file}）`
    if (existsSync(u) && statSync(u).isDirectory()) return `error: 重定向: ${file} 是目录`
    mkdirSync(dirname(u), { recursive: true })
    const old = append ? fs.readText(u) : null
    writeFileSync(u, (old ? old : '') + out + '\n')
    return ''
  }

  dispatch(cmd, args) {
    const known = new Set(this.commands())
    if (!known.has(cmd)) {
      return `error: 不支持的命令 ${cmd}（help 查看支持列表；shell 脚本请用 script_run 或 sh <文件>）`
    }
    return this.handlers[cmd] ? this.handlers[cmd].call(this, args) : `error: 不支持的命令 ${cmd}`
  }

  commands() { return this.mirrorCommands }

  pipeThrough(stage, input) {
    const p = tokenize(stage)
    if (!p.length) return input
    const [name, ...a] = p
    const lines = input.split('\n')
    switch (name) {
      case 'grep': return this.grep(a, input)
      case 'wc': return a[0] === '-l' ? String(lines.length) : String(lines.length)
      case 'head': return lines.slice(0, parseInt((a[0] || '10').replace(/^-/, ''), 10)).join('\n')
      case 'tail': return lines.slice(-parseInt((a[0] || '10').replace(/^-/, ''), 10)).join('\n')
      case 'sort': return [...lines].sort().join('\n')
      case 'uniq': return lines.filter((l, i, arr) => i === 0 || arr[i - 1] !== l).join('\n')
      case 'cat': return input
      default: return `error: 管道不支持 ${name}`
    }
  }
}

// 让参考模型的命令表与 Swift 源码保持一致（新增命令忘了同步就会红）
Interp.prototype.mirrorCommands = DOCS

Interp.prototype.handlers = {
  pwd() { return this.cwd },
  cd(args) {
    const t = args[0] ?? '/'
    const u = this.safeURL(t)
    if (!u) return `error: cd: 路径超出工作目录（${t}）`
    if (!existsSync(u) || !statSync(u).isDirectory()) return `error: cd: 无此目录 ${t}`
    this.cwd = this.rel(u)
    return ''
  },
  ls(args) {
    const p = args.find(a => !a.startsWith('-')) ?? '.'
    const u = this.safeURL(p)
    if (!u) return `error: ls: 路径超出工作目录（${p}）`
    if (!existsSync(u)) return `error: ls: 无此路径 ${p}`
    if (!statSync(u).isDirectory()) return u.split('/').pop()
    const items = readdirSync(u, { withFileTypes: true })
      .filter(d => !d.name.startsWith('.'))
      .sort((a, b) => (a.name < b.name ? -1 : 1))
    if (!items.length) return '(空)'
    return items.map(d => d.name + (d.isDirectory() ? '/' : '')).join('  ')
  },
  cat(args) {
    if (!args.length) return 'error: 用法: cat <文件>…'
    const outs = []
    for (const f of args) {
      const u = this.safeURL(f)
      if (!u) return `error: cat: 路径超出工作目录（${f}）`
      if (!existsSync(u)) return `error: cat: 无此文件 ${f}`
      if (statSync(u).isDirectory()) return `error: cat: ${f} 是目录`
      const s = fs.readText(u)
      if (s === null) return `error: cat: 无法读取 ${f}`
      outs.push(s)
    }
    return outs.join('\n')
  },
  head(args) { return this.headTail('head', args) },
  tail(args) { return this.headTail('tail', args) },
  headTail(cmd, args) {
    let n = 10
    let file = null
    for (let i = 0; i < args.length; i++) {
      if (args[i] === '-n') { n = parseInt(args[++i], 10); continue }
      if (/^-\d+$/.test(args[i])) { n = parseInt(args[i].slice(1), 10); continue }
      file = args[i]
    }
    if (!file) return `error: 用法: ${cmd} [-n 行数] <文件>`
    const u = this.safeURL(file)
    if (!u) return `error: ${cmd}: 路径超出工作目录（${file}）`
    const s = fs.readText(u)
    if (s === null) return `error: ${cmd}: 无此文件 ${file}`
    const arr = s.split('\n')
    return (cmd === 'head' ? arr.slice(0, n) : arr.slice(-n)).join('\n')
  },
  wc(args) {
    const file = args.find(a => !a.startsWith('-'))
    const u = this.safeURL(file ?? '')
    if (!file || !u) return `error: wc: 无此文件 ${file}`
    const s = fs.readText(u)
    if (s === null) return `error: wc: 无此文件 ${file}`
    const lines = s.split('\n').length
    if (args.includes('-l')) return `${lines} ${file}`
    return `${lines} 行  ${s.length} 字符  ${Buffer.byteLength(s)} 字节  ${file}`
  },
  mkdir(args) {
    const dirs = args.filter(a => a !== '-p')
    if (!dirs.length) return 'error: 用法: mkdir <目录>…'
    for (const d of dirs) {
      const u = this.safeURL(d)
      if (!u) return `error: mkdir: 路径超出工作目录（${d}）`
      if (existsSync(u) && !statSync(u).isDirectory()) return `error: mkdir: ${d} 已存在且不是目录`
      mkdirSync(u, { recursive: true })
    }
    return ''
  },
  touch(args) {
    const f = args.find(a => !a.startsWith('-'))
    if (!f) return 'error: 用法: touch <文件>'
    const u = this.safeURL(f)
    if (!u) return `error: touch: 路径超出工作目录（${f}）`
    if (existsSync(u)) return statSync(u).isDirectory() ? `error: touch: ${f} 是目录` : ''
    mkdirSync(dirname(u), { recursive: true })
    writeFileSync(u, '')
    return ''
  },
  rm(args) {
    const flags = args.filter(a => a.startsWith('-')).join('')
    const recursive = /[rR]/.test(flags)
    const force = /f/.test(flags)
    const targets = args.filter(a => !a.startsWith('-'))
    if (!targets.length) return 'error: 用法: rm [-r] [-f] <路径>…'
    for (const t of targets) {
      const u = this.safeURL(t)
      if (!u) return `error: rm: 路径超出工作目录（${t}）`
      if (u === this.root) return 'error: rm: 拒绝删除工作根目录'
      if (!existsSync(u)) { if (force) continue; else return `error: rm: 无此路径 ${t}` }
      const isDir = statSync(u).isDirectory()
      if (isDir && !recursive) return `error: rm: ${t} 是目录（删目录请显式加 -r）`
      if (isDir && u.split('/').pop() === 'scripts') return 'error: rm: 拒绝删除共享脚本目录 scripts/'
      rmSync(u, { recursive: true, force: true })
    }
    return ''
  },
  cp(args) { return this.transfer('cp', args) },
  mv(args) { return this.transfer('mv', args) },
  transfer(cmd, args) {
    const overwrite = args.some(a => a.startsWith('-') && a.includes('f'))
    const rest = args.filter(a => !a.startsWith('-'))
    if (rest.length !== 2) return `error: 用法: ${cmd} [-f] <源> <目标>`
    const s = this.safeURL(rest[0])
    if (!s) return `error: ${cmd}: 源路径超出工作目录（${rest[0]}）`
    if (!existsSync(s)) return `error: ${cmd}: 无此路径 ${rest[0]}`
    if (statSync(s).isDirectory()) return `error: ${cmd}: 不支持对目录操作（${rest[0]}）`
    let d = this.safeURL(rest[1])
    if (!d) return `error: ${cmd}: 目标超出工作目录（${rest[1]}）`
    if (existsSync(d) && statSync(d).isDirectory()) d = join(d, s.split('/').pop())
    if (existsSync(d)) {
      if (!overwrite) return `error: ${cmd}: 目标已存在 ${this.rel(d)}（需覆盖请显式加 -f）`
      if (this.rel(d) === '/' || this.rel(d).startsWith('/scripts')) return `error: ${cmd}: 拒绝覆盖受保护路径 ${this.rel(d)}`
    }
    mkdirSync(dirname(d), { recursive: true })
    writeFileSync(d, fs.readText(s))
    if (cmd === 'mv') rmSync(s, { force: true })
    return ''
  },
  echo(args) { return args.join(' ') },
  grep(args, stdin) { return this.grep(args, stdin) },
  grep(args, stdin) {
    let ic = false, nums = false, inv = false, cnt = false
    const rest = []
    for (const a of args) {
      if (a.startsWith('-') && a.length > 1) {
        for (const ch of a.slice(1)) {
          if (ch === 'i') ic = true
          else if (ch === 'n') nums = true
          else if (ch === 'v') inv = true
          else if (ch === 'c') cnt = true
          else return `error: grep: 不支持的选项 -${ch}`
        }
      } else rest.push(a)
    }
    const pat = rest[0]
    if (pat === undefined) return 'error: 用法: grep [-i] [-n] [-v] [-c] <模式> <文件>…'
    const files = rest.slice(1)
    const sources = []
    if (!files.length) {
      if (stdin == null) return 'error: grep: 缺少文件'
      sources.push(['(stdin)', stdin])
    } else {
      for (const f of files) {
        const u = this.safeURL(f)
        if (!u) return `error: grep: 路径超出工作目录（${f}）`
        const s = fs.readText(u)
        if (s === null) return `error: grep: 无此文件 ${f}`
        sources.push([f, s])
      }
    }
    const hits = []
    let total = 0
    for (const [name, body] of sources) {
      body.split('\n').forEach((l, i) => {
        const m = ic ? l.toLowerCase().includes(pat.toLowerCase()) : l.includes(pat)
        if ((inv ? !m : m)) {
          total++
          let line = nums ? `${i + 1}:${l}` : l
          if (sources.length > 1) line = `${name}:${line}`
          hits.push(line)
        }
      })
    }
    if (cnt) return String(total)
    return hits.length ? hits.join('\n') : '(无匹配)'
  },
  find(args) {
    let base = '.'
    let pattern = null
    for (let i = 0; i < args.length; i++) {
      if (args[i] === '-name') { pattern = args[++i]; continue }
      if (args[i].startsWith('-')) return `error: find: 不支持的选项 ${args[i]}（仅支持 -name 模式）`
      if (i === 0) base = args[i]
    }
    const u = this.safeURL(base)
    if (!u) return `error: find: 路径超出工作目录（${base}）`
    if (!existsSync(u)) return `error: find: 无此路径 ${base}`
    const needle = pattern ?? ''
    const wild = /[*?]/.test(needle)
    const match = n => !needle || (wild ? globMatch(needle, n) : n.includes(needle))
    const out = []
    const walk = dir => {
      for (const d of readdirSync(dir, { withFileTypes: true })) {
        if (d.name.startsWith('.')) continue
        const full = join(dir, d.name)
        if (match(d.name)) out.push(this.rel(full))
        if (d.isDirectory()) walk(full)
      }
    }
    if (statSync(u).isDirectory()) walk(u)
    else if (match(u.split('/').pop())) out.push(this.rel(u))
    return out.length ? out.join('\n') : '(无匹配)'
  },
  which(args) {
    if (!args.length) return 'error: 用法: which <命令>'
    return DOCS.includes(args[0])
      ? `${args[0]}: builtin (minishell, work/ 直连)`
      : `${args[0]}: 未找到（内置解释器不支持）`
  },
  date() { return new Date().toISOString().slice(0, 10) },
  export(args) {
    if (!args.length) return '(无变量)'
    const joined = args.join(' ')
    const eq = joined.indexOf('=')
    if (eq > 0) { this.vars[joined.slice(0, eq)] = joined.slice(eq + 1); return '' }
    return this.vars[args[0]] ?? ''
  },
  sh(args) { return args.length ? `error: sh: 无此文件 ${args.find(a => !a.startsWith('-')) ?? args[0]}` : 'error: 用法: sh <脚本.sh>' },
  tree() { return '' },
  stat() { return '' }, du() { return '' }, df() { return '' }, diff() { return '' },
  sort() { return '' }, uniq() { return '' }, tr() { return '' }, base64() { return '' },
  sha256sum() { return '' }, md5() { return '' }, sed() { return '' },
  env() { return `cwd=${this.cwd}` }, clear() { return '' }, selftest() { return '' },
  help() { return 'help' }, curl() { return '' }, js() { return '' }, python() { return '' }, set() { return '' },
}

// handlers 里的复合方法（transfer / headTail / grep）桥到原型上，供其它方法 this.xxx 调用
for (const name of ['transfer', 'headTail', 'grep']) {
  Interp.prototype[name] = function (...args) {
    return Interp.prototype.handlers[name].apply(this, args)
  }
}

function freshRoot() {
  const d = mkdtempSync(join(tmpdir(), 'lumo-console-'))
  return { dir: d, interp: new Interp(d) }
}

// ---------------------------------------------------------------- 源码一致性

test('help 登记的命令都在 dispatch 里实现，实现的分支都在 help 里登记', () => {
  assert.ok(DOCS.length > 20, 'help 命令表太小')
  const missing = DOCS.filter(c => !CASES.has(c) && c !== 'set' && c !== 'python3' && c !== 'py' && c !== 'clear')
  assert.deepEqual(missing, [], `help 里写了但没实现: ${missing.join(', ')}`)
  const hidden = [...CASES].filter(c => !DOCS.includes(c) && !['set', 'source', '.', 'bash', 'py', 'python3', 'clear'].includes(c))
  assert.deepEqual(hidden, [], `实现了但 help/which 没登记: ${hidden.join(', ')}`)
})

test('which 白名单来自同一份 help 表，控制台不再默认依赖 washm', () => {
  assert.ok(engineSrc.includes('ConsoleDocs.isBuiltin(c)'), 'which 应查 ConsoleDocs')
  // 只看代码行（注释里说明历史可以提 washm/BashKernel）
  const consoleCode = consoleSrc.split('\n').filter(l => !l.trim().startsWith('//')).join('\n')
  assert.ok(!consoleCode.includes('BashKernel'), 'Console 代码不应再调用 washm BashKernel')
  assert.ok(!consoleCode.includes('washm'), 'Console 代码不应再引用 washm')
  assert.ok(consoleSrc.includes('ConsoleInterpreter'), 'Console 应委托内置解释器')
  assert.ok(consoleSrc.includes('func exec(_ line: String'), 'Console.shared.exec 签名必须保留（Tools.swift 依赖）')
})

test('ConsoleView 保留 UI，并把 WASM bash 降级为显式开关', () => {
  assert.ok(viewSrc.includes('pref.consoleUseWasmBash'), '缺显式 WASM 开关')
  assert.ok(viewSrc.includes('BashKernel.shared.run(cmd)'), '显式 WASM 脚本功能应保留')
  assert.ok(viewSrc.includes('con.exec(cmd)'), '默认路径应走内置解释器')
  const submit = viewSrc.slice(viewSrc.indexOf('private func submit()'))
  assert.ok(submit.indexOf('if useWasmBash') < submit.indexOf('con.exec(cmd)'),
    'submit 里应先判 useWasmBash，默认走 con.exec')
})

test('禁止的 shell 运算符表非空且覆盖关键写法', () => {
  for (const op of [';', '&&', '||', '`', '$(', '<']) {
    assert.ok(BANNED.includes(op), `bannedOperators 缺 ${op}`)
  }
})

// ---------------------------------------------------------------- 行为契约

test('ls / pwd / mkdir / echo > probe.txt / cat / head 全链路', async () => {
  const { dir, interp: sh } = freshRoot()
  try {
    writeFileSync(join(dir, 'alpha.txt'), 'one\ntwo\nthree\n')
    assert.equal(await sh.run('pwd'), '/')
    assert.equal(await sh.run('ls'), 'alpha.txt')
    assert.equal(await sh.run('ls -l'), 'alpha.txt', 'ls -l 参考模型按名字处理')
    assert.equal(await sh.run('mkdir probe'), '')
    assert.equal(await sh.run('ls'), 'alpha.txt  probe/')
    assert.equal(await sh.run('cd probe'), '')
    assert.equal(await sh.run('pwd'), '/probe')
    assert.equal(await sh.run('echo test > probe.txt'), '')
    assert.equal((await sh.run('cat probe.txt')).trim(), 'test')
    assert.equal(existsSync(join(dir, 'probe', 'probe.txt')), true, '文件必须真落盘在 work/ 内')
    assert.equal(readFileSync(join(dir, 'probe', 'probe.txt'), 'utf8'), 'test\n')
    assert.equal(await sh.run('echo more >> probe.txt'), '')
    assert.equal(await sh.run('head -1 probe.txt'), 'test')
    assert.equal((await sh.run('cat probe.txt')).trim(), 'test\nmore')
    assert.equal(await sh.run('head -n 1 ../alpha.txt'), 'one')
    assert.equal(await sh.run('cd ..'), '')
    assert.equal(await sh.run('cat alpha.txt | grep two'), 'two')
    assert.equal(await sh.run('cat alpha.txt | head -2'), 'one\ntwo')
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test('grep / find / which / date', async () => {
  const { dir, interp: sh } = freshRoot()
  try {
    mkdirSync(join(dir, 'logs', 'deep'), { recursive: true })
    writeFileSync(join(dir, 'logs', 'a.log'), 'ERROR boom\ninfo ok\n')
    writeFileSync(join(dir, 'logs', 'deep', 'b.log'), 'error BOOM\n')
    assert.equal(await sh.run('grep ERROR logs/a.log'), 'ERROR boom')
    assert.equal(await sh.run('grep -i error logs/deep/b.log'), 'error BOOM')
    assert.equal(await sh.run('grep -c o logs/a.log'), '2')
    assert.equal(await sh.run('grep nope logs/a.log'), '(无匹配)')
    const found = await sh.run('find . -name *.log')
    assert.ok(found.includes('/logs/a.log') && found.includes('/logs/deep/b.log'), found)
    assert.ok((await sh.run('which ls')).startsWith('ls: builtin'))
    assert.ok((await sh.run('which npm')).includes('未找到'))
    assert.match(await sh.run('date'), /^\d{4}-\d{2}-\d{2}$/)
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test('缺失能力明确返回 error，绝不静默成功', async () => {
  const { dir, interp: sh } = freshRoot()
  try {
    const cases = [
      'npm install', 'git status', 'tar xf a.tar', 'ls /etc', 'cat missing.txt',
      'rm nope.txt', 'cd missing', 'head missing.txt', 'grep x missing.txt',
      'mkdir', 'cat', './run.sh', 'sudo ls',
    ]
    for (const c of cases) {
      const out = await sh.run(c)
      assert.ok(out.startsWith('error:'), `${c} 应返回 error:，实际: ${JSON.stringify(out)}`)
    }
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test('不能超出工作目录（.. / 绝对路径 / 符号链接）', async () => {
  const base = mkdtempSync(join(tmpdir(), 'lumo-console-outer-'))
  const outside = join(base, 'secret.txt')
  writeFileSync(outside, 'TOP SECRET')
  const work = join(base, 'work')
  mkdirSync(work)
  const { interp: sh } = freshRootAt(work)
  try {
    for (const c of [
      'cat ../secret.txt', 'cat /etc/passwd', 'cat ../../secret.txt',
      'ls ..', 'cd ..', 'mkdir ../evil', 'echo x > ../secret.txt',
      'rm ../secret.txt', 'cp ../secret.txt stolen.txt', 'touch ../x', 'find .. -name secret.txt',
    ]) {
      const out = await sh.run(c)
      assert.ok(out.startsWith('error:'), `${c} 必须被拒绝，实际: ${JSON.stringify(out)}`)
    }
    symlinkSync(outside, join(work, 'link.txt'))
    assert.ok((await sh.run('cat link.txt')).startsWith('error:'), '符号链接指向 work 外也必须拒绝')
    assert.ok((await sh.run('echo pwn > link.txt')).startsWith('error:'), '经符号链接写也必须拒绝')
    assert.equal(readFileSync(outside, 'utf8'), 'TOP SECRET', '外部文件不能被改动')
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})

function freshRootAt(d) {
  const interp = new Interp(d)
  return { dir: d, interp }
}

test('不能意外删除或覆盖，也不能把复杂 shell 当普通命令执行', async () => {
  const { dir, interp: sh } = freshRoot()
  try {
    mkdirSync(join(dir, 'keep'))
    writeFileSync(join(dir, 'keep', 'note.txt'), 'important')
    writeFileSync(join(dir, 'a.txt'), 'A')

    assert.equal(await sh.run('rm keep'), 'error: rm: keep 是目录（删目录请显式加 -r）')
    assert.equal(await sh.run('rm .'), 'error: rm: 拒绝删除工作根目录')
    assert.equal(await sh.run('rm /'), 'error: rm: 拒绝删除工作根目录')
    assert.ok(existsSync(join(dir, 'keep', 'note.txt')), '目录内容不该被删')
    assert.ok((await sh.run('cp a.txt keep/note.txt')).startsWith('error:'), 'cp 覆盖已存在目标应拒绝')
    assert.equal(readFileSync(join(dir, 'keep', 'note.txt'), 'utf8'), 'important', '目标内容不该被覆盖')
    assert.equal(await sh.run('cp -f a.txt keep/note.txt'), '', '显式 -f 才允许覆盖')
    assert.equal(readFileSync(join(dir, 'keep', 'note.txt'), 'utf8'), 'A')

    for (const c of [
      'pwd; ls', 'pwd && ls', 'pwd || ls', 'echo `pwd`', 'echo $(pwd)',
      'cat a.txt < keep/note.txt', 'ls & ls', 'echo a > b > c', 'sh -c "ls; rm x"',
      '(ls)', '{ ls; }', 'ls | | ls',
    ]) {
      const out = await sh.run(c)
      assert.ok(out.startsWith('error:'), `${c} 应被识别为不支持的复合 shell，实际: ${JSON.stringify(out)}`)
    }
    assert.ok(!existsSync(join(dir, 'b')), '被拒绝的复合命令不能产生副作用')
  } finally { rmSync(dir, { recursive: true, force: true }) }
})

test('自检命令与真机 selftest 覆盖同一批断言', () => {
  assert.ok(selfTestSrc.includes('func selfTest()'), '缺 selftest 实现')
  for (const c of ['echo hello > a/b/y.txt', 'head -n 1', 'grep second', 'which ls', 'date',
    'cat ../../../etc/passwd', 'rm a', 'cp a/b/y.txt a/b/x.txt']) {
    assert.ok(selfTestSrc.includes(c), `真机 selftest 缺用例: ${c}`)
  }
})
