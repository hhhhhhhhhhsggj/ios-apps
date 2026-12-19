// Lumo 的 DSH 插件宿主（跑在 NodeMobile 里，由 bootstrap.mjs 按需载入）。
//
// 协议依据（已静态核对 ccch1mneyyy/dsh-Go 与真实市场包）：
//   - 插件是 ESM npm 包：package.json 有 exports/main，导出 name / inject / apply(ctx)。
//   - 工具通过 ctx.tools.register(defineTool({...})) 注册；defineTool 来自 @deepseek-ai/dsh-tools。
//   - 工具定义：{ name, description, parameters(已编译的 JSON Schema), output: { schema, render(args,value) }, execute(args, exec) }。
//   - 宿主服务的声明方式是 Cordis 的 inject：例如 dsh-timekeeper 写 inject = ["webServer","commands"]，
//     dsh-plan-note 的宿主半侧是空的（功能全在 lib/client.js），dsh-model 还要 spawn 子进程。
//     Lumo 只提供 tools 服务，所以这类插件在加载前就按 inject 判定为「缺宿主服务」并且不执行它们的代码。
//
// 本文件只做：发现插件 → 按 inject 判定能否加载 → 调用 apply(ctx) → 收集注册的工具 →
// 用真实的 execute/output.render 契约调用工具 → 把状态与失败原因如实上报给 Swift。

import { existsSync, readdirSync, readFileSync, statSync, writeFileSync, renameSync, mkdirSync } from 'node:fs'
import { join, relative } from 'node:path'
import { pathToFileURL } from 'node:url'

/** Lumo 提供的宿主服务。只有 tools；其余（webServer / commands / sessions / dshGo …）都不提供。 */
const AVAILABLE_SERVICES = ['tools']
const MAX_OUTPUT_CHARS = 16000
const DEFAULT_CALL_TIMEOUT_MS = 35000

let shim = null
try {
  shim = await import('./node_modules/@deepseek-ai/dsh-tools/index.js')
} catch {
  // shim 没被拷进去时不致命：defineTool 类插件会因模块找不到而报原因，
  // 手写 JSON Schema 的工具仍能注册。
  shim = null
}

function isRecord(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
}

function errorText(e) {
  if (!e) return String(e)
  if (typeof e === 'string') return e
  const msg = typeof e.message === 'string' ? e.message : String(e)
  const code = typeof e.code === 'string' && !msg.includes(e.code) ? ` [${e.code}]` : ''
  return msg + code
}

function sanitizeToolName(raw) {
  const cleaned = String(raw).replace(/[^A-Za-z0-9_-]+/g, '_').replace(/^_+|_+$/g, '')
  return (cleaned || 'tool').slice(0, 56)
}

function truncate(text) {
  if (typeof text !== 'string') text = String(text)
  if (text.length <= MAX_OUTPUT_CHARS) return text
  return text.slice(0, MAX_OUTPUT_CHARS) + `\n…（输出过长，已截断 ${text.length - MAX_OUTPUT_CHARS} 个字符）`
}

/** 把 ESM 导入失败翻译成用户能看懂、能行动的原因。 */
function classifyLoadError(e, ctx) {
  const msg = errorText(e)
  const code = e && typeof e.code === 'string' ? e.code : ''
  if (code === 'ERR_MODULE_NOT_FOUND' || /Cannot find (module|package)/i.test(msg)) {
    const m = msg.match(/Cannot find (?:module|package) '([^']+)'/)
    const missing = m ? m[1] : ''
    if (missing.startsWith('@deepseek-ai/')) {
      return `缺少宿主提供的模块 ${missing}：Lumo 只适配了 @deepseek-ai/dsh-tools（工具注册与参数校验），不提供 DSH 的其它内部包。`
    }
    return missing
      ? `缺少 npm 依赖 ${missing}：Lumo 的 Node 运行时没有为插件安装 node_modules，只有插件包自带的文件可用。`
      : '缺少依赖模块：Lumo 的 Node 运行时没有为插件安装 node_modules。'
  }
  if (e && (e.name === 'SyntaxError' || e instanceof SyntaxError)) {
    return `插件代码用了当前 Node ${ctx.nodeVersion} 不支持的语法（DSH 0.3 要求 Node ^24.22.3 || >=26.13.1）：${msg}`
  }
  if (code === 'ERR_UNKNOWN_BUILTIN_MODULE' || code === 'ERR_UNSUPPORTED_ESM_URL_SCHEME') {
    return `当前 Node ${ctx.nodeVersion} 不支持这个模块/协议：${msg}`
  }
  if (/Cannot read propert.* of undefined|is not a function/.test(msg) && ctx.phase === 'apply') {
    return `${msg}（apply(ctx) 里访问了 Lumo 未提供的宿主服务；Lumo 只提供 tools）`
  }
  return msg
}

/** 读取 package.json 里的入口（exports['.'] / exports / main），拿不到就找常见位置。 */
function resolveEntry(pkgRoot, pkg) {
  const candidates = []
  const pick = (v) => {
    if (typeof v === 'string') return v
    if (isRecord(v)) {
      if (typeof v.default === 'string') return v.default
      if (typeof v.import === 'string') return v.import
      if (typeof v.node === 'string') return v.node
      return pick(v.default) || pick(v.import)
    }
    return undefined
  }
  const exp = pkg && pkg.exports
  if (typeof exp === 'string') candidates.push(exp)
  else if (isRecord(exp)) {
    if (Object.prototype.hasOwnProperty.call(exp, '.')) candidates.push(pick(exp['.']))
    else candidates.push(pick(exp))
  }
  if (pkg && typeof pkg.main === 'string') candidates.push(pkg.main)
  candidates.push('lib/index.js', 'index.js', 'lib/index.mjs', 'index.mjs', 'lib/index.cjs', 'index.cjs')
  for (const candidate of candidates) {
    if (!candidate) continue
    const p = join(pkgRoot, candidate)
    try {
      if (existsSync(p) && statSync(p).isFile()) return p
    } catch {}
  }
  return null
}

/** 浏览器半侧入口（dsh.client / exports['./client']）：Lumo 只如实告知存在，不渲染它。 */
function resolveClient(pkgRoot, pkg) {
  if (!isRecord(pkg)) return null
  const dsh = isRecord(pkg.dsh) ? pkg.dsh : {}
  const client = isRecord(dsh.client) ? dsh.client : null
  const exp = pkg.exports
  let entry
  if (isRecord(exp) && Object.prototype.hasOwnProperty.call(exp, './client')) {
    const raw = exp['./client']
    entry = typeof raw === 'string' ? raw : (isRecord(raw) ? (raw.default || raw.import) : undefined)
  }
  if (!entry) entry = 'lib/client.js'
  const abs = join(pkgRoot, String(entry))
  const exists = (() => {
    try { return existsSync(abs) } catch { return false }
  })()
  if (!client && !exists) return null
  return {
    platform: client && typeof client.platform === 'string' ? client.platform : 'web',
    entry: String(entry),
    exists,
  }
}

/** 从入口源码里静态读 inject（不执行代码），拿不准就返回 null 交给 import 后判定。 */
function staticScanInject(source) {
  const m = source.match(/\binject\s*=\s*\[([^\]]*)\]/)
  if (m) {
    const items = m[1].match(/['"]([^'"]+)['"]/g) || []
    return items.map((s) => s.slice(1, -1))
  }
  return null
}

function normalizeInject(value) {
  if (value === undefined || value === null) return { required: [], optional: [] }
  if (Array.isArray(value)) {
    return { required: value.filter((s) => typeof s === 'string'), optional: [] }
  }
  if (isRecord(value)) {
    if (Array.isArray(value.required) || Array.isArray(value.optional)) {
      return {
        required: Array.isArray(value.required) ? value.required.filter((s) => typeof s === 'string') : [],
        optional: Array.isArray(value.optional) ? value.optional.filter((s) => typeof s === 'string') : [],
      }
    }
    // Cordis 也接受 { 服务名: true/false | { required: bool } } 的映射写法。
    const required = []
    const optional = []
    for (const key of Object.keys(value)) {
      const spec = value[key]
      const isRequired = isRecord(spec) ? spec.required !== false : Boolean(spec)
      if (isRequired) required.push(key)
      else optional.push(key)
    }
    return { required, optional }
  }
  return { required: [], optional: [] }
}

export async function createDshHost(options) {
  const root = options.root
  const log = typeof options.log === 'function' ? options.log : () => {}
  const pluginsDir = join(root, 'plugins')
  const toolsFile = join(root, 'tools.json')
  const statusFile = join(root, 'status.json')
  mkdirSync(pluginsDir, { recursive: true })

  let state = 'idle'
  let generation = 0
  let startedAt = 0
  let refreshedAt = 0
  let lastError = ''
  /** @type {Map<string, any>} 归一化工具表（key = 暴露给 Lumo 的名字，不含 dsh_ 前缀） */
  let tools = new Map()
  /** @type {any[]} */
  let plugins = []
  let seq = 0
  const nodeVersion = process.version

  const hostInfo = {
    node: nodeVersion,
    root,
    dshEngine: false,
    services: AVAILABLE_SERVICES.slice(),
    warnings: [],
  }
  if (parseInt(process.versions.node, 10) < 22) {
    hostInfo.warnings.push(
      `NodeMobile 内置 Node ${nodeVersion}，DSH 0.3 官方要求 Node ^24.22.3 || >=26.13.1；` +
      '依赖较新语法或 API 的插件会在载入时报错（原因会写在插件状态里）。'
    )
  }

  function readDisabled() {
    try {
      const raw = JSON.parse(readFileSync(join(root, 'disabled.json'), 'utf8'))
      return Array.isArray(raw) ? raw.filter((s) => typeof s === 'string') : []
    } catch {
      return []
    }
  }

  function pluginDirs() {
    let entries = []
    try {
      entries = readdirSync(pluginsDir, { withFileTypes: true })
    } catch {
      return []
    }
    return entries
      .filter((e) => e.isDirectory() && !e.name.startsWith('.') && e.name !== 'node_modules')
      .map((e) => e.name)
      .sort()
  }

  function writeAtomic(path, text) {
    try {
      const tmp = path + '.tmp'
      writeFileSync(tmp, text)
      renameSync(tmp, path)
    } catch (e) {
      log('[dsh] 写文件失败 ' + path + ': ' + errorText(e))
    }
  }

  function writeToolsFile() {
    // Tools.swift 直接读这个文件：数组，元素 { name, description, schema: { type, properties, required } }
    try {
      const list = [...tools.values()].map((t) => ({
        name: t.name,
        description: t.description,
        schema: {
          type: 'object',
          properties: t.schema.properties || {},
          required: Array.isArray(t.schema.required) ? t.schema.required : [],
        },
        plugin: t.plugin,
        originalName: t.rawName,
      }))
      writeAtomic(toolsFile, JSON.stringify(list, null, 1))
    } catch (e) {
      log('[dsh] 写 tools.json 失败：' + errorText(e))
    }
  }

  function snapshot() {
    return {
      ...hostInfo,
      state,
      startedAt,
      refreshedAt,
      toolCount: tools.size,
      plugins: plugins.map((p) => ({
        name: p.name,
        packageName: p.packageName,
        version: p.version,
        title: p.title,
        description: p.description,
        homepage: p.homepage,
        state: p.state,
        reason: p.reason,
        tools: p.tools,
        notes: p.notes,
        needs: p.needs,
        skippedInjects: p.skippedInjects,
        hasClient: p.hasClient,
        clientPlatform: p.clientPlatform,
        clientEntry: p.clientEntry,
        webOnly: p.webOnly === true,
        hasDshGo: p.hasDshGo,
        dir: p.dir,
      })),
      tools: [...tools.values()].map((t) => ({
        name: t.name,
        originalName: t.rawName,
        plugin: t.plugin,
        description: t.description,
      })),
      lastError,
    }
  }

  function writeStatusFile() {
    writeAtomic(statusFile, JSON.stringify(snapshot(), null, 1))
  }

  function publish() {
    writeToolsFile()
    writeStatusFile()
  }

  function loggerFor(pluginName) {
    const prefix = `[dsh:${pluginName}]`
    const emit = (level, args) => {
      const text = args.map((a) => (typeof a === 'string' ? a : (() => {
        try { return JSON.stringify(a) } catch { return String(a) }
      })())).join(' ')
      log(`${prefix} ${level} ${text}`)
    }
    return {
      info: (...a) => emit('info', a),
      warn: (...a) => emit('warn', a),
      error: (...a) => emit('error', a),
      debug: (...a) => emit('debug', a),
    }
  }

  function toJsonSchema(parameters) {
    if (parameters === undefined || parameters === null) {
      return { type: 'object', properties: {}, required: [] }
    }
    if (isRecord(parameters) && parameters.type === 'object' && isRecord(parameters.properties)) {
      return {
        type: 'object',
        properties: parameters.properties,
        required: Array.isArray(parameters.required) ? parameters.required.filter((s) => typeof s === 'string') : [],
      }
    }
    if (shim && typeof shim.parameterSchemaSpecToJsonSchema === 'function') {
      const compiled = shim.parameterSchemaSpecToJsonSchema(parameters)
      return {
        type: 'object',
        properties: compiled.properties || {},
        required: Array.isArray(compiled.required) ? compiled.required : [],
      }
    }
    // 没有 shim 时的降级：把手写的字段表当成 properties 原样透出。
    return { type: 'object', properties: isRecord(parameters) ? parameters : {}, required: [] }
  }

  function normalizeTool(def, plugin) {
    if (!isRecord(def)) return { error: '注册的工具不是对象' }
    const rawName = typeof def.name === 'string' ? def.name.trim() : ''
    if (!rawName) return { error: '注册的工具缺少 name' }
    const executeFn = [def.execute, def.handler, def.run, def.call].find((f) => typeof f === 'function')
    if (!executeFn) return { error: `工具 ${rawName} 没有 execute 函数，无法调用` }
    let schema
    try {
      const raw = def.parameters !== undefined ? def.parameters : (def.schema !== undefined ? def.schema : def.inputSchema)
      schema = toJsonSchema(raw)
    } catch (e) {
      return { error: `工具 ${rawName} 的参数 schema 无法解析：${errorText(e)}` }
    }
    return {
      tool: {
        rawName,
        name: sanitizeToolName(rawName),
        description: typeof def.description === 'string' ? def.description : '',
        schema,
        definition: def,
        execute: executeFn.bind(def),
        plugin: plugin.name,
      },
    }
  }

  function createToolsService(plugin, status) {
    const register = (a, b) => {
      let def = a
      if (typeof a === 'string' && isRecord(b)) def = { ...b, name: a }
      const normalized = normalizeTool(def, plugin)
      if (normalized.error) {
        status.notes.push(normalized.error)
        log(`[dsh:${plugin.name}] 注册失败：${normalized.error}`)
        return () => {}
      }
      const tool = normalized.tool
      const existing = tools.get(tool.name)
      if (existing) {
        status.notes.push(`工具名 ${tool.name} 与插件 ${existing.plugin} 冲突，已忽略 ${plugin.name} 的这个注册`)
        log(`[dsh:${plugin.name}] 工具名冲突：${tool.name}（保留 ${existing.plugin}）`)
        return () => {}
      }
      tools.set(tool.name, tool)
      status.tools.push(tool.name)
      log(`[dsh:${plugin.name}] 注册工具 ${tool.name}（原名 ${tool.rawName}）`)
      publish()
      return () => {
        const cur = tools.get(tool.name)
        if (cur && cur.plugin === plugin.name && cur.rawName === tool.rawName) {
          tools.delete(tool.name)
          status.tools = status.tools.filter((n) => n !== tool.name)
          publish()
        }
      }
    }
    return {
      register,
      add: register,
      unregister(name) {
        for (const [key, tool] of tools) {
          if (key === name || tool.rawName === name) {
            tools.delete(key)
            status.tools = status.tools.filter((n) => n !== key)
          }
        }
        publish()
      },
      get(name) {
        const t = tools.get(sanitizeToolName(name))
        return t ? t.definition : undefined
      },
      getAll() {
        return [...tools.values()].map((t) => t.definition)
      },
      list() {
        return [...tools.values()].map((t) => t.name)
      },
      has(name) {
        return tools.has(sanitizeToolName(name))
      },
      include() {
        status.notes.push('插件调用了 ctx.tools.include()：Lumo 不支持跨注册表组合，已忽略')
        return () => {}
      },
      restrict() {
        status.notes.push('插件调用了 ctx.tools.restrict()：Lumo 不做按 Agent 的工具限制，已忽略')
        return () => {}
      },
      guard() {
        return () => {}
      },
      execute() {
        throw new Error('Lumo 不支持嵌套工具调用（ctx.tools.execute）')
      },
      setHosts() {},
      setRoot() {},
    }
  }

  function createContext(plugin, status, disposers) {
    const service = createToolsService(plugin, status)
    const ctx = {
      pluginName: plugin.name,
      tools: service,
      logger: loggerFor(plugin.name),
      get(name) {
        if (name === 'tools') return service
        if (name === 'logger') return ctx.logger
        return undefined
      },
      has(name) {
        return name === 'tools'
      },
      on(event) {
        status.events.push(String(event))
        return () => {}
      },
      once(event) {
        return ctx.on(event)
      },
      emit() {},
      effect(fn) {
        if (typeof fn !== 'function') return () => {}
        const result = fn()
        if (typeof result === 'function') {
          disposers.push(result)
          return result
        }
        return () => {}
      },
      inject(deps, cb) {
        const req = normalizeInject(deps)
        const missing = req.required.filter((s) => !AVAILABLE_SERVICES.includes(s))
        if (missing.length === 0) {
          if (typeof cb === 'function') {
            try {
              return cb(ctx)
            } catch (e) {
              status.notes.push('inject 回调出错：' + errorText(e))
              log(`[dsh:${plugin.name}] inject 回调出错：${errorText(e)}`)
            }
          }
          return () => {}
        }
        // Cordis 语义：依赖不满足时不执行回调。Lumo 没有这些服务，如实记录。
        for (const item of missing) {
          if (!status.skippedInjects.includes(item)) status.skippedInjects.push(item)
        }
        return () => {}
      },
      plugin() {
        status.notes.push('插件调用了 ctx.plugin()：Lumo 不加载插件的子插件，已忽略')
        return () => {}
      },
      dispose() {
        for (const d of disposers.splice(0)) {
          try { d() } catch {}
        }
      },
    }
    return ctx
  }

  async function loadOne(dirName, disabled, gen) {
    const dir = join(pluginsDir, dirName)
    const status = {
      name: dirName,
      dir,
      packageName: dirName,
      version: '',
      title: '',
      description: '',
      homepage: '',
      state: '',
      reason: '',
      tools: [],
      notes: [],
      needs: [],
      skippedInjects: [],
      events: [],
      hasClient: false,
      clientPlatform: '',
      clientEntry: '',
      webOnly: false,
      hasDshGo: false,
      dshGoTitle: '',
      entry: '',
    }

    // npm tarball 里所有文件都在 package/ 下；PluginInstaller 直接解压到 plugins/<name>/，
    // 所以两种布局都要认。
    let pkgRoot = dir
    if (!existsSync(join(dir, 'package.json')) && existsSync(join(dir, 'package', 'package.json'))) {
      pkgRoot = join(dir, 'package')
    }
    status.dir = pkgRoot

    let pkg = null
    try {
      pkg = JSON.parse(readFileSync(join(pkgRoot, 'package.json'), 'utf8'))
    } catch (e) {
      status.state = 'failed'
      status.reason = '读不到 package.json：' + errorText(e)
      return status
    }

    status.packageName = typeof pkg.name === 'string' ? pkg.name : dirName
    status.version = typeof pkg.version === 'string' ? pkg.version : ''
    status.description = typeof pkg.description === 'string' ? pkg.description : ''
    status.homepage = typeof pkg.homepage === 'string' ? pkg.homepage : ''
    const client = resolveClient(pkgRoot, pkg)
    if (client) {
      status.hasClient = true
      status.clientPlatform = client.platform
      status.clientEntry = client.entry
    }
    if (isRecord(pkg.dshGo)) {
      status.hasDshGo = true
      const t = pkg.dshGo.title
      status.dshGoTitle = typeof t === 'string' ? t : (isRecord(t) ? (t.zh || t.en || '') : '')
    }
    status.title = status.dshGoTitle || status.packageName

    if (disabled.includes(dirName) || disabled.includes(status.packageName)) {
      status.state = 'disabled'
      status.reason = '在插件页被手动关闭（disabled.json）'
      return status
    }

    const entry = resolveEntry(pkgRoot, pkg)
    if (!entry) {
      status.state = 'empty'
      status.reason = status.hasClient
        ? `只有浏览器半侧（${status.clientEntry}），宿主半侧没有入口文件，没有可注册的工具`
        : '找不到入口文件（package.json 的 exports/main 都不存在）'
      return status
    }
    status.entry = relative(root, entry)

    let source = ''
    try {
      source = readFileSync(entry, 'utf8')
    } catch (e) {
      status.state = 'failed'
      status.reason = '读不到入口文件：' + errorText(e)
      return status
    }

    // 1) 静态判定 inject：缺宿主服务的插件在这里就停下，不执行它的代码。
    const staticInject = staticScanInject(source)
    if (staticInject) {
      const req = normalizeInject(staticInject)
      const missing = req.required.filter((s) => !AVAILABLE_SERVICES.includes(s))
      if (missing.length > 0) {
        status.needs = missing
        status.state = 'needs'
        status.reason = `插件声明需要宿主服务 ${missing.join('、')}；Lumo 只提供 tools（没有 ${missing.join('/')}），未载入该插件`
        return status
      }
    }

    // 2) 真正 import 并 apply
    let mod
    try {
      mod = await import(pathToFileURL(entry).href + '?lumo=' + gen)
    } catch (e) {
      status.state = 'failed'
      status.reason = '载入失败：' + classifyLoadError(e, { nodeVersion, phase: 'import' })
      log(`[dsh:${dirName}] 载入失败：${errorText(e)}`)
      return status
    }

    const defaultExport = mod && mod.default
    const applyFn = typeof mod.apply === 'function'
      ? mod.apply
      : (typeof defaultExport === 'function'
        ? defaultExport
        : (isRecord(defaultExport) && typeof defaultExport.apply === 'function' ? defaultExport.apply : null))

    const declaredInject = normalizeInject(
      mod.inject !== undefined
        ? mod.inject
        : (isRecord(defaultExport) ? defaultExport.inject : undefined)
    )
    const missing = declaredInject.required.filter((s) => !AVAILABLE_SERVICES.includes(s))
    if (missing.length > 0) {
      status.needs = missing
      status.state = 'needs'
      status.reason = `插件声明需要宿主服务 ${missing.join('、')}；Lumo 只提供 tools（没有 ${missing.join('/')}），未调用 apply(ctx)`
      return status
    }

    if (!applyFn) {
      status.state = 'empty'
      status.reason = '入口没有导出 apply(ctx) 或默认函数，没有可注册的工具'
      return status
    }

    const plugin = { name: status.packageName === dirName ? dirName : status.packageName }
    const disposers = []
    const ctx = createContext(plugin, status, disposers)
    try {
      await Promise.resolve(applyFn(ctx, {}))
    } catch (e) {
      status.state = 'failed'
      status.reason = 'apply(ctx) 抛错：' + classifyLoadError(e, { nodeVersion, phase: 'apply' })
      log(`[dsh:${dirName}] apply 抛错：${errorText(e)}`)
      try { ctx.dispose() } catch {}
      return status
    }
    status.dispose = () => {
      try { ctx.dispose() } catch {}
    }

    status.state = 'loaded'
    if (status.tools.length === 0) {
      // 没有工具不等于坏了：很多真实插件（例如 dsh-cyberegg 0.1.8）的功能整个在浏览器半侧，
      // 宿主半侧只挂 webServer 路由、不注册工具。这里如实说明，并指向能打开它网页界面的入口。
      status.webOnly = status.hasClient
      status.reason = status.hasClient
        ? `没有注册宿主工具（正常：这是网页端插件，界面在浏览器半侧 ${status.clientEntry}）。` +
          '用 App 的「插件 → 插件页」直接打开，或让 AI 调 dsh_web_open。' +
          '注意：Lumo 没有 DSH 的 webServer，插件自己的 /plugins/… /api/… 宿主路由不提供。'
        : '宿主半侧已载入，但没有注册任何工具'
    }
    if (status.hasDshGo) {
      status.notes.push('插件带 dshGo 清单（dsh-go App 的原生插槽），Lumo 没有 dshGo 桥接，原生插槽不生效')
    }
    if (status.skippedInjects.length > 0) {
      const lacksWebServer = status.skippedInjects.includes('webServer')
      status.notes.push(
        `未满足的 ctx.inject 依赖：${status.skippedInjects.join('、')}（对应回调没有执行）` +
        (lacksWebServer ? '；Lumo 没有 DSH 的 webServer，插件的宿主 HTTP 路由不提供，浏览器半侧里读这些路由的功能会显示读不到' : '')
      )
    }
    if (status.events.length > 0) {
      status.notes.push(`插件监听了事件 ${status.events.join('、')}；Lumo 不产生 DSH 的会话/引擎事件，这些回调不会触发`)
    }
    return status
  }

  async function loadAll() {
    state = 'loading'
    generation += 1
    const gen = generation
    const disabled = readDisabled()
    for (const p of plugins) {
      if (typeof p.dispose === 'function') {
        try { p.dispose() } catch {}
      }
    }
    tools = new Map()
    plugins = []
    writeToolsFile()

    for (const dirName of pluginDirs()) {
      let status
      try {
        status = await loadOne(dirName, disabled, gen)
      } catch (e) {
        status = {
          name: dirName, dir: join(pluginsDir, dirName), packageName: dirName, version: '', title: dirName,
          description: '', homepage: '', state: 'failed', reason: '宿主内部错误：' + errorText(e),
          tools: [], notes: [], needs: [], skippedInjects: [], events: [], hasClient: false,
          clientPlatform: '', clientEntry: '', webOnly: false, hasDshGo: false, dshGoTitle: '', entry: '',
        }
      }
      plugins.push(status)
    }
    plugins.sort((a, b) => a.name.localeCompare(b.name))
    startedAt = startedAt || Date.now()
    refreshedAt = Date.now()
    state = 'running'
    lastError = ''
    publish()
    const okCount = plugins.filter((p) => p.state === 'loaded').length
    log(`[dsh] 载入完成：${okCount}/${plugins.length} 个插件，${tools.size} 个工具`)
    return snapshot()
  }

  function resolveTool(name) {
    if (typeof name !== 'string') return null
    const bare = name.startsWith('dsh_') ? name.slice(4) : name
    const direct = tools.get(sanitizeToolName(bare))
    if (direct) return direct
    for (const tool of tools.values()) {
      if (tool.rawName === bare || tool.rawName === name) return tool
    }
    return null
  }

  function blocksToText(blocks) {
    if (typeof blocks === 'string') return blocks
    if (!Array.isArray(blocks)) {
      if (blocks === undefined || blocks === null) return ''
      try { return JSON.stringify(blocks) } catch { return String(blocks) }
    }
    const parts = []
    for (const b of blocks) {
      if (typeof b === 'string') parts.push(b)
      else if (isRecord(b) && b.type === 'text' && typeof b.text === 'string') parts.push(b.text)
      else {
        try { parts.push(JSON.stringify(b)) } catch { parts.push(String(b)) }
      }
    }
    return parts.join('\n')
  }

  function renderResult(tool, args, value) {
    const out = isRecord(tool.definition.output) ? tool.definition.output : null
    if (out && typeof out.render === 'function') {
      try {
        const text = blocksToText(out.render(args, value))
        if (text && text.trim() !== '') return text
      } catch (e) {
        // DSH 里 render 抛错会让整次调用失败；这里如实说明，同时附上原始值。
        log(`[dsh] ${tool.name} 的 output.render 抛错：${errorText(e)}`)
        const fallback = typeof value === 'string' ? value : JSON.stringify(value)
        return `error: 插件工具 ${tool.rawName} 的 output.render 抛错：${errorText(e)}\n（原始返回值）${fallback}`
      }
    }
    if (typeof value === 'string') return value
    if (value === undefined) return '（工具没有返回值）'
    try {
      return JSON.stringify(value, null, 1)
    } catch {
      return String(value)
    }
  }

  async function call(name, args, timeoutMs) {
    const tool = resolveTool(name)
    if (!tool) {
      const available = [...tools.keys()].join(', ') || '（当前没有工具）'
      return { ok: false, code: 'UNKNOWN_TOOL', error: `插件里没有注册工具 ${name}。已注册：${available}` }
    }
    const limit = Number.isFinite(timeoutMs) && timeoutMs > 0 ? timeoutMs : DEFAULT_CALL_TIMEOUT_MS
    seq += 1
    const callId = `lumo-${Date.now()}-${seq}`
    const controller = new AbortController()
    const exec = {
      callId,
      rootCallId: callId,
      token: callId,
      args: isRecord(args) ? args : {},
      signal: controller.signal,
      definition: tool.definition,
      host: undefined,
      agent: undefined,
      log: loggerFor(tool.plugin),
      deferContext() {},
      concludeTurn() {},
    }
    let timer = null
    const timeout = new Promise((_, reject) => {
      timer = setTimeout(() => {
        try { controller.abort() } catch {}
        reject(new Error(`工具执行超时（${Math.round(limit / 1000)} 秒）`))
      }, limit)
      if (timer && typeof timer.unref === 'function') timer.unref()
    })
    try {
      const value = await Promise.race([
        Promise.resolve().then(() => tool.execute(exec.args, exec)),
        timeout,
      ])
      return { ok: true, out: truncate(renderResult(tool, exec.args, value)), plugin: tool.plugin }
    } catch (e) {
      if (e && e.name === 'ToolArgsError') {
        return {
          ok: false,
          code: 'INVALID_ARGS',
          error: `参数不符合工具 ${tool.rawName} 的声明：${errorText(e)}`,
        }
      }
      log(`[dsh:${tool.plugin}] 工具 ${tool.rawName} 执行失败：${errorText(e)}`)
      return { ok: false, code: 'EXEC_FAILED', error: `插件工具 ${tool.rawName} 执行失败：${errorText(e)}` }
    } finally {
      if (timer) clearTimeout(timer)
    }
  }

  return {
    snapshot,
    get state() { return state },
    start: loadAll,
    refresh: loadAll,
    call,
    resolveTool,
    toolsFile,
    get toolCount() { return tools.size },
  }
}
