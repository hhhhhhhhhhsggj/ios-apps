// DSH 插件宿主（跑在 NodeMobile 里）
// 加载 plugins/*/index.js，把 ctx.tools.register 收到的工具暴露给 Lumo

import { readFileSync, writeFileSync, existsSync, readdirSync, unlinkSync, mkdirSync } from 'node:fs'
import { join } from 'node:path'

const root = process.argv[2] || '.'
const pluginsDir = join(root, 'plugins')
mkdirSync(pluginsDir, { recursive: true })

const tools = []

// 极简 ctx：插件用到的只有 tools.register 与可选的 get()
const ctx = {
  tools: {
    register(def) {
      if (!def || !def.name) return
      tools.push(def)
    },
    unregister(name) {
      const i = tools.findIndex(t => t.name === name)
      if (i >= 0) tools.splice(i, 1)
    }
  },
  get(service) {
    // 没有 subprocess / sandbox 这类宿主服务，返回 undefined，
    // 插件会走降级分支（dsh 插件一般都有判断）
    return undefined
  },
  on() {},
  emit() {},
  logger: { info() {}, warn() {}, error() {}, debug() {} }
}

// 加载所有插件
const loaded = []
for (const name of readdirSync(pluginsDir)) {
  const dir = join(pluginsDir, name)
  let entry = join(dir, 'index.js')
  if (!existsSync(entry)) entry = join(dir, 'lib/index.js')
  if (!existsSync(entry)) continue

  try {
    // 用 file:// URL 动态 import（ESM）
    const mod = await import('file://' + entry)
    const apply = mod.apply || mod.default?.apply
    if (typeof apply === 'function') {
      apply(ctx)
      loaded.push(name)
    }
  } catch (e) {
    console.error('插件加载失败', name, e.message)
  }
}

// 把工具清单写给 Swift
function publicShape(t) {
  return {
    name: t.name,
    description: t.description || '',
    schema: t.schema || t.parameters || { properties: {}, required: [] }
  }
}

function writeTools() {
  try {
    writeFileSync(join(root, 'tools.json'),
      JSON.stringify(tools.map(publicShape), null, 1))
  } catch {}
}
writeTools()

// 轮询请求
setInterval(async () => {
  let files = []
  try { files = readdirSync(root).filter(f => f.startsWith('req-') && f.endsWith('.json')) }
  catch { return }

  for (const f of files) {
    const p = join(root, f)
    let req
    try { req = JSON.parse(readFileSync(p, 'utf8')) } catch { continue }
    try { unlinkSync(p) } catch {}

    const id = req.id
    const t = tools.find(x => x.name === req.name)
    let out
    if (!t) {
      out = 'error: 插件里没有这个工具 ' + req.name
    } else {
      try {
        const r = await t.execute(req.args || {}, ctx)
        out = typeof r === 'string' ? r : JSON.stringify(r)
      } catch (e) {
        out = 'error: ' + (e && e.message ? e.message : String(e))
      }
    }
    try {
      writeFileSync(join(root, `res-${id}.json`), JSON.stringify({ id, out }))
    } catch {}
  }
}, 250)

console.log('dsh host ready, tools:', tools.length, 'plugins:', loaded.join(','))
