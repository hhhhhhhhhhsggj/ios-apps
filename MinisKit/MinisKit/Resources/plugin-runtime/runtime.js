/* Lumo 的 DSH 网页端宿主运行时（跑在 WKWebView 里）。
 *
 * 依据（静态核对真实市场包 dsh-plan-note 0.1.2 / dsh-timekeeper 0.3.0 的 lib/client.js 与
 * ccch1mneyyy/dsh-Go 的插件文档）：
 *   - 浏览器半侧是 Cordis 插件打包产物，调用 window.__ModuleLoader__.load({ id, factory })
 *   - factory(require) 返回 module.exports，导出 { apply(ctx), inject }
 *   - inject 声明需要的客户端服务；apply(ctx) 里用
 *       ctx.effect(fn, label) / ctx.inject(deps, scope => …) / ctx.slots.register(meta, Comp) /
 *       ctx.slots.inject(slotName, () => ctx.slots.register(…)) /
 *       ctx.sidebarRightTabs.register({ id, kind, title, guide }) / ctx.sidebarRight.openTab(kind)
 *     注册界面。
 *
 * 本运行时提供 slots / sidebarRight / sidebarRightTabs / locale / layout 五个客户端服务：
 *   - locale：register(ns,{zh,en}) / bind(ns) → t(key)，文案来自插件自己；缺文案时如实返回 key；
 *   - layout：selectPanel(id)，id 为空表示「返回对话」（Lumo 里就是关掉网页端页面）；
 *   - 插件声明了别的服务 → 不调用 apply，直接如实报「缺客户端服务」；
 *   - 插件没声明就取某个服务属性 → 按 Cordis 语义抛 `cannot get property "x" without inject`；
 *   - 其它未提供的服务 → 抛错并说明 Lumo 没有这个服务。绝不伪造能力。
 *
 * 不执行任何下载来的远程脚本：插件代码只由 Swift 侧从 Documents/dsh/plugins 里已安装且启用的
 * 包读取、校验路径/后缀/大小之后传进来（见 Core/DSHWeb.swift）。
 */
(function (global) {
  'use strict'

  var VERSION = 2
  var AVAILABLE_SERVICES = ['slots', 'sidebarRight', 'sidebarRightTabs', 'locale', 'layout']
  // 只是做属性访问时的“别乱报错”清单：真正被禁止的服务一律抛错，这里仅放行 JS 内部会摸的元属性。
  var META_PROPS = ['then', 'toJSON', 'constructor', 'valueOf', 'toString', 'inspect', 'nodeType', '$$typeof', 'length', 'name', 'prototype']

  function errorText(e) {
    if (!e) return String(e)
    if (typeof e === 'string') return e
    var msg = typeof e.message === 'string' ? e.message : String(e)
    var code = typeof e.code === 'string' && msg.indexOf(e.code) < 0 ? ' [' + e.code + ']' : ''
    return msg + code
  }

  function stackHead(e, n) {
    var s = e && e.stack ? String(e.stack) : ''
    return s.split('\n').slice(0, n || 3).join('\n')
  }

  /** 和宿主半侧（dsh-host.mjs）一样的 inject 归一化：数组 / {required, optional} / {服务: bool} */
  function normalizeInject(value) {
    if (value === undefined || value === null) return { required: [], optional: [] }
    if (typeof value === 'string') return { required: [value], optional: [] }
    if (Array.isArray(value)) {
      return { required: value.filter(function (s) { return typeof s === 'string' }), optional: [] }
    }
    if (typeof value === 'object') {
      if (Array.isArray(value.required) || Array.isArray(value.optional)) {
        return {
          required: Array.isArray(value.required) ? value.required.filter(function (s) { return typeof s === 'string' }) : [],
          optional: Array.isArray(value.optional) ? value.optional.filter(function (s) { return typeof s === 'string' }) : []
        }
      }
      var required = []
      var optional = []
      Object.keys(value).forEach(function (key) {
        var spec = value[key]
        var isRequired = (spec && typeof spec === 'object') ? spec.required !== false : Boolean(spec)
        if (isRequired) required.push(key)
        else optional.push(key)
      })
      return { required: required, optional: optional }
    }
    return { required: [], optional: [] }
  }

  function titleText(t, fallback) {
    if (typeof t === 'function') {
      try {
        var v = t()
        if (typeof v === 'string' && v) return v
      } catch (e) { /* 标题函数抛错不该拦住宿主 */ }
    }
    if (typeof t === 'string' && t) return t
    return fallback
  }

  function isComponent(v) {
    return typeof v === 'function' || (v !== null && typeof v === 'object' && v.$$typeof !== undefined)
  }

  /**
   * 创建宿主。env：{ React, ReactDOM, primitives, stage, doc, post, log, global }
   * 纯逻辑（inject 判定、注册收集、视图映射）不依赖 DOM，便于在 Node 测试里跑。
   */
  // MARK: - 受限兼容层：插件自己的 /plugins/<id>/ 与 /api/<id>/ 路由

  /* Lumo 没有 DSH 的 webServer（宿主 HTTP 服务）。真实插件（如 dsh-go-workbuddy）的页面会
   * 请求自己的 /plugins/dsh-go-workbuddy/oauth 之类路由；在真实 DSH 里由 webServer 提供。
   * 这里提供一层「受限兼容层」，绝不做任意代理：
   *   - 路由表只来自插件静态输入（Swift 侧扫描 package.json / 静态入口 / 本机配置后传进来）；
   *   - 只允许当前已载入插件访问它自己的 /plugins/<自身 id>/ 与 /api/<自身 id>/；别的插件 id 一律 403；
   *   - 只读 GET / HEAD 默认放行（命中静态声明的路由时）；POST / PUT 必须配置里明确声明并且用户已确认，
   *     否则返回明确的 JSON 拒绝（405 / 403），不静默吞掉；
   *   - 未声明的路由 → 真实 JSON 404（code=ROUTE_NOT_DECLARED），带说明，页面能拿到 status 与 body，
   *     而不是空回调 / 未定义；
   *   - 真转发由 Swift 侧做（只连本机回环、10 秒超时、响应 ≤ 2MB、并发 ≤ 2、不转发 Cookie / API key）。
   */
  var ROUTE_READ_METHODS = ['GET', 'HEAD']
  var ROUTE_WRITE_METHODS = ['POST', 'PUT']
  var ROUTE_ALL_METHODS = ['GET', 'HEAD', 'POST', 'PUT']
  var ROUTE_MAX_RESPONSE_BYTES = 2 * 1024 * 1024
  var ROUTE_MAX_CONCURRENCY = 2
  var ROUTE_TIMEOUT_MS = 10000
  var ROUTE_LOOPBACK_HOSTS = ['127.0.0.1', 'localhost', '::1', '[::1]']

  function routeMethod(m) { return String(m || 'GET').trim().toUpperCase() }

  /** 拆出插件路由；返回 {kind:'plugins'|'api'|'none', owner, path, query, bad} */
  function parsePluginPath(input) {
    var raw = String(input === undefined || input === null ? '' : input).trim()
    // 去掉 scheme://host（页面里相对地址 / 绝对地址都可能出现），以及 ?query / #hash
    var noHash = raw.split('#')[0]
    var qAt = noHash.indexOf('?')
    var query = qAt >= 0 ? noHash.slice(qAt) : ''
    var path = qAt >= 0 ? noHash.slice(0, qAt) : noHash
    var schemeAt = path.indexOf('://')
    if (schemeAt >= 0) {
      var afterScheme = path.slice(schemeAt + 3)
      var slash = afterScheme.indexOf('/')
      path = slash >= 0 ? afterScheme.slice(slash) : '/'
    }
    if (!path) path = '/'
    if (path.charAt(0) !== '/') path = '/' + path

    var out = { kind: 'none', owner: '', path: path, query: query, bad: false }
    // 路径穿越 / 编码穿越 / 双斜杠 / 反斜杠 / NUL：一律判坏，不做任何归一化后放行
    var decoded = path
    try { decoded = decodeURIComponent(path) } catch (e) { out.bad = true; return out }
    if (decoded.indexOf('..') >= 0 || decoded.indexOf('\\') >= 0 || decoded.indexOf('\0') >= 0 ||
        decoded.indexOf('//') >= 0 || /%2e/i.test(path) || /%2f/i.test(path)) {
      out.bad = true
      return out
    }
    var segs = decoded.split('/').filter(function (s) { return s !== '' })
    if (!segs.length) return out
    var head = segs[0]
    if (head !== 'plugins' && head !== 'api') return out
    if (segs.length < 2) { out.kind = head; out.bad = true; return out }
    out.kind = head
    out.owner = segs[1]
    out.path = '/' + segs.join('/')
    return out
  }

  /** 静态路由表归一化：条目可以是 'GET /plugins/x/oauth' 字符串，或 {method, path, write}。 */
  function normalizeRoutes(routes) {
    var out = []
    if (!Array.isArray(routes)) return out
    routes.forEach(function (item) {
      var method = 'GET'
      var path = ''
      var write = false
      if (typeof item === 'string') {
        var text = item.trim()
        var sp = text.indexOf(' ')
        if (sp > 0) { method = routeMethod(text.slice(0, sp)); path = text.slice(sp + 1).trim() }
        else { path = text }
      } else if (item && typeof item === 'object') {
        method = routeMethod(item.method || 'GET')
        path = String(item.path || '').trim()
        write = item.write === true
      }
      if (ROUTE_ALL_METHODS.indexOf(method) < 0) return
      if (!path || path.charAt(0) !== '/') return
      if (path.indexOf('..') >= 0 || path.indexOf('\\') >= 0) return
      if (ROUTE_WRITE_METHODS.indexOf(method) >= 0) write = true
      var dup = out.some(function (r) { return r.method === method && r.path === path })
      if (dup) return
      out.push({ method: method, path: path, write: write })
    })
    return out
  }

  function routeMatches(pattern, path) {
    if (pattern === path) return true
    if (pattern.slice(-2) === '/*') return path.indexOf(pattern.slice(0, -1)) === 0
    return false
  }

  function routeJSON(status, code, message, extra) {
    var payload = { ok: false, code: code, error: message }
    if (extra) Object.keys(extra).forEach(function (k) { payload[k] = extra[k] })
    return { allowed: false, status: status, code: code, headers: { 'Content-Type': 'application/json; charset=utf-8' }, json: payload, body: JSON.stringify(payload) }
  }

  /** 把「未放行」的判定变成真实的 JSON 响应（status + body 都有，页面不会拿到空回调）。 */
  function syntheticResponse(result) {
    if (result && result.allowed) {
      var okPayload = { ok: false, code: 'NO_TRANSPORT', error: '这条路由已放行，但当前环境没有可用的本机传输（只能由 Swift 宿主转发到本机回环）。' }
      return { status: 502, headers: { 'Content-Type': 'application/json; charset=utf-8' }, json: okPayload, body: JSON.stringify(okPayload) }
    }
    return {
      status: result.status,
      headers: result.headers || { 'Content-Type': 'application/json; charset=utf-8' },
      json: result.json,
      body: result.body
    }
  }

  /**
   * 核心判定。request = {url, method}；table = {pluginID, routes, allowWrite, confirmed, base}。
   * 返回 {allowed:true, dispatch:{...}} 或 {allowed:false, status, headers, json, body, code}。
   */
  function resolveRoute(request, table) {
    request = request || {}
    table = table || {}
    var method = routeMethod(request.method)
    var pluginID = String(table.pluginID || '')
    var parsed = parsePluginPath(request.url || request.path || '')
    var target = parsed.path + (parsed.query || '')

    if (parsed.bad) {
      return routeJSON(400, 'BAD_PATH', '路由路径不合法（含 .. / // / 编码穿越）：' + String(request.url || '').slice(0, 160), { plugin: pluginID })
    }
    if (parsed.kind === 'none') {
      return routeJSON(404, 'NOT_PLUGIN_ROUTE', '这不是插件路由：' + parsed.path + '。Lumo 网页端只处理已启用插件自己的 /plugins/<id>/ 与 /api/<id>/ 路由。', { plugin: pluginID, path: parsed.path })
    }
    if (!pluginID) {
      return routeJSON(404, 'NO_PLUGIN_LOADED', '当前网页端还没有载入任何插件，没有路由表：' + target, { path: parsed.path })
    }
    if (parsed.owner !== pluginID) {
      return routeJSON(403, 'FORBIDDEN_PLUGIN', '已载入的插件 ' + pluginID + ' 不能访问插件 ' + parsed.owner + ' 的路由（' + target + '）。每个插件只能访问它自己的 /plugins/' + pluginID + '/ 与 /api/' + pluginID + '/。', { plugin: pluginID, owner: parsed.owner, path: parsed.path })
    }
    if (ROUTE_ALL_METHODS.indexOf(method) < 0) {
      return routeJSON(405, 'METHOD_NOT_ALLOWED', '兼容层只支持 GET / HEAD（默认只读）；' + method + ' 不在允许的方法里：' + target, { method: method, path: parsed.path, allow: 'GET, HEAD' })
    }
    var routes = normalizeRoutes(table.routes)
    var hit = null
    for (var i = 0; i < routes.length; i++) {
      if (routes[i].method === method && routeMatches(routes[i].path, parsed.path)) { hit = routes[i]; break }
    }
    // HEAD 可以由声明了 GET 的同路径路由回答（仍然只读）
    if (!hit && method === 'HEAD') {
      for (var j = 0; j < routes.length; j++) {
        if (routes[j].method === 'GET' && routeMatches(routes[j].path, parsed.path)) { hit = routes[j]; break }
      }
    }
    if (!hit) {
      var writeish = ROUTE_WRITE_METHODS.indexOf(method) >= 0
      var hint = '插件 ' + pluginID + ' 没有在静态清单（package.json 的 dsh.webServer.routes / 入口里用 webServer.' +
        (method === 'POST' ? 'post' : method === 'PUT' ? 'put' : method === 'HEAD' ? 'head' : 'get') +
        ' 声明的路由 / 本机配置）里声明 ' + method + ' ' + parsed.path + '。Lumo 没有 DSH 的 webServer 宿主服务，也不会代理任意 URL，所以这条路由真实不存在。'
      if (writeish) hint += ' 写方法（POST / PUT）还必须在配置里明确声明并在调用前由用户确认。'
      return routeJSON(404, 'ROUTE_NOT_DECLARED', hint, {
        plugin: pluginID, path: parsed.path, method: method, declared: routes.length,
        declaredRoutes: routes.map(function (r) { return r.method + ' ' + r.path })
      })
    }
    if (hit.write || ROUTE_WRITE_METHODS.indexOf(method) >= 0) {
      if (table.allowWrite !== true) {
        return routeJSON(403, 'WRITE_NOT_ENABLED', method + ' ' + parsed.path + ' 是写方法：兼容层默认只读，必须在插件配置里明确声明允许写，并且每次调用前由用户确认。', { plugin: pluginID, path: parsed.path, method: method })
      }
      if (table.confirmed !== true) {
        return routeJSON(403, 'WRITE_NEEDS_CONFIRMATION', method + ' ' + parsed.path + ' 需要用户确认后才能发送；这一次没有确认，所以没有转发。', { plugin: pluginID, path: parsed.path, method: method })
      }
    }
    var base = String(table.base || '').trim()
    if (base) {
      // 不用 URL 构造器（页面/测试环境都可能没有），直接按 scheme://host 校验回环
      var badBase = true
      var m = /^(https?):\/\/(\[[^\]]+\]|[^\/:?#]+)(?::(\d+))?\/?$/i.exec(base)
      if (m) {
        var scheme = m[1].toLowerCase()
        var host = m[2].toLowerCase()
        if ((scheme === 'http' || scheme === 'https') && ROUTE_LOOPBACK_HOSTS.indexOf(host) >= 0) badBase = false
      }
      if (badBase) {
        return routeJSON(403, 'NON_LOOPBACK_BASE', '配置的 webServer 地址不是本机回环（127.0.0.1 / localhost / ::1），兼容层拒绝转发：' + base, { plugin: pluginID, path: parsed.path })
      }
    } else {
      return routeJSON(503, 'WEB_SERVER_UNCONFIGURED', '路由 ' + method + ' ' + parsed.path + ' 已在静态清单里声明，但没有配置本机回环 webServer 地址（如 127.0.0.1:PORT，协议 http + 回环主机）。Lumo 不会去外部地址找它。', { plugin: pluginID, path: parsed.path, method: method })
    }
    return {
      allowed: true,
      status: 200,
      method: method,
      path: parsed.path,
      query: parsed.query || '',
      dispatch: {
        method: method,
        url: base.replace(/\/+$/, '') + parsed.path + (parsed.query || ''),
        // 绝不转发 Cookie / Authorization / API key：只有这两个安全头
        headers: { 'Accept': 'application/json, text/plain; */*' },
        credentials: 'omit',
        timeoutMs: ROUTE_TIMEOUT_MS,
        maxBytes: ROUTE_MAX_RESPONSE_BYTES
      }
    }
  }

  /** 生成一个真实的 Response（有 Response 就用真的；测试环境没有就返回等价对象）。 */
  function makeResponse(globalObj, result) {
    var headers = result.headers || { 'Content-Type': 'application/json; charset=utf-8' }
    var body = typeof result.body === 'string' ? result.body : String(result.body === undefined ? '' : result.body)
    var status = Number(result.status) || 200
    if (globalObj && typeof globalObj.Response === 'function') {
      try {
        return new globalObj.Response(body, { status: status, headers: headers })
      } catch (e) { /* 继续走下面的等价对象 */ }
    }
    var lower = {}
    Object.keys(headers).forEach(function (k) { lower[k.toLowerCase()] = headers[k] })
    return {
      ok: status >= 200 && status < 300,
      status: status,
      statusText: '',
      headers: { get: function (k) { return lower[String(k).toLowerCase()] || null } },
      text: function () { return Promise.resolve(body) },
      json: function () {
        return new Promise(function (resolve, reject) {
          try { resolve(JSON.parse(body)) } catch (e) { reject(e) }
        })
      },
      clone: function () { return makeResponse(globalObj, result) }
    }
  }

  /**
   * 在页面里接管指向插件路由的 fetch：命中兼容层就回真实 JSON（成功或明确的失败），
   * 其它地址（本地运行时资源）走原 fetch。返回的句柄可以随时换路由表 / 卸载。
   */
  function createRouteBridge(env) {
    env = env || {}
    var globalObj = env.global || global
    var post = typeof env.post === 'function' ? env.post : function () {}
    var originalFetch = typeof globalObj.fetch === 'function' ? globalObj.fetch.bind(globalObj) : null
    var table = {
      pluginID: env.pluginID || '',
      routes: normalizeRoutes(env.routes),
      allowWrite: env.allowWrite === true,
      confirmed: env.confirmed === true,
      base: env.base || ''
    }
    var installed = false

    function tableSnapshot() {
      return {
        pluginID: table.pluginID, routes: table.routes.slice(),
        allowWrite: table.allowWrite, confirmed: table.confirmed, base: table.base
      }
    }

    function setTable(next) {
      next = next || {}
      table = {
        pluginID: next.pluginID === undefined ? table.pluginID : String(next.pluginID || ''),
        routes: next.routes === undefined ? table.routes : normalizeRoutes(next.routes),
        allowWrite: next.allowWrite === undefined ? table.allowWrite : next.allowWrite === true,
        confirmed: next.confirmed === undefined ? table.confirmed : next.confirmed === true,
        base: next.base === undefined ? table.base : String(next.base || '')
      }
      return tableSnapshot()
    }

    async function fetchRoute(url, init) {
      init = init || {}
      var method = routeMethod(init.method || 'GET')
      var decision = resolveRoute({ url: url, method: method }, tableSnapshot())
      if (!decision.allowed) {
        post({ type: 'route_denied', text: decision.json.code + ' ' + method + ' ' + (decision.json.path || String(url).slice(0, 120)) })
        return makeResponse(globalObj, decision)
      }
      if (!originalFetch) {
        return makeResponse(globalObj, syntheticResponse(decision))
      }
      try {
        // 只转发到本机回环；不携带页面 Cookie / Authorization，凭据模式固定 omit
        var res = await originalFetch(decision.dispatch.url, {
          method: decision.dispatch.method,
          headers: decision.dispatch.headers,
          credentials: 'omit',
          cache: 'no-store',
          redirect: 'manual'
        })
        return res
      } catch (e) {
        var failed = routeJSON(502, 'WEB_SERVER_UNREACHABLE', '已声明的路由 ' + method + ' ' + decision.path + ' 没能连上本机 webServer：' + errorText(e) + '。Lumo 没有 DSH 的 webServer 宿主服务，不会去外部地址找它。', { plugin: table.pluginID, path: decision.path })
        post({ type: 'route_error', text: failed.json.code + ' ' + method + ' ' + decision.path })
        return makeResponse(globalObj, failed)
      }
    }

    function install() {
      if (installed || !originalFetch) return installed
      globalObj.fetch = function (input, init) {
        var url = typeof input === 'string' ? input : (input && input.url) ? input.url : String(input)
        var parsed = parsePluginPath(url)
        if (parsed.kind === 'none') return originalFetch(input, init)
        return fetchRoute(url, init || {})
      }
      installed = true
      return installed
    }

    function uninstall() {
      if (!installed || !originalFetch) return
      globalObj.fetch = originalFetch
      installed = false
    }

    return {
      table: tableSnapshot,
      setTable: setTable,
      resolve: function (url, method) { return resolveRoute({ url: url, method: method || 'GET' }, tableSnapshot()) },
      fetchRoute: fetchRoute,
      install: install,
      uninstall: uninstall,
      installed: function () { return installed }
    }
  }

  function createHost(env) {
    env = env || {}
    var React = env.React || null
    var ReactDOM = env.ReactDOM || null
    var primitives = env.primitives || {}
    var globalObj = env.global || global
    var doc = env.doc !== undefined ? env.doc : globalObj.document
    var stage = env.stage !== undefined ? env.stage : (globalObj.document ? globalObj.document.getElementById('stage') : null)
    var post = typeof env.post === 'function' ? env.post : function () {}
    var log = typeof env.log === 'function' ? env.log : function () {}

    var state = freshState()
    var loader = null

    // 受限兼容层：只带当前插件自己的静态路由表（由 Swift 扫描 package.json / 静态入口 / 本机配置后传入）。
    var routeBridge = createRouteBridge({ global: globalObj, post: post })
    if (env.routes) {
      routeBridge.setTable({
        pluginID: env.pluginID || '',
        routes: env.routes,
        allowWrite: env.allowWrite === true,
        confirmed: env.confirmed === true,
        base: env.base || ''
      })
    }

    function freshState() {
      return {
        plugin: null,
        moduleShape: '',
        exportsKeys: [],
        declaredInject: [],
        skippedInjects: [],
        slots: [],
        tabs: [],
        openTabRequests: [],
        events: [],
        notes: [],
        views: [],
        disposers: [],
        activeView: '',
        selectedPanel: '',
        locales: {},
        root: null,
        applied: false,
        seq: 0
      }
    }

    function note(text) {
      if (!text) return
      if (state.notes.indexOf(text) < 0) state.notes.push(text)
      log('· ' + text)
    }

    // MARK: 清理

    function teardown() {
      if (state.root) {
        try { state.root.unmount() } catch (e) { /* ignore */ }
        state.root = null
      }
      var ds = state.disposers.slice().reverse()
      state.disposers = []
      ds.forEach(function (d) {
        try { if (typeof d === 'function') d() } catch (e) { /* 插件的清理函数抛错不该拦住宿主 */ }
      })
      clearStage()
      try { delete globalObj.__ModuleLoader__ } catch (e) { globalObj.__ModuleLoader__ = undefined }
      loader = null
      state = freshState()
    }

    function clearStage() {
      if (stage && typeof stage.replaceChildren === 'function') {
        try { stage.replaceChildren() } catch (e) { /* ignore */ }
      } else if (stage) {
        try { stage.innerHTML = '' } catch (e) { /* ignore */ }
      }
    }

    // MARK: 模块加载

    function installLoader() {
      var capture = { called: false, module: null }
      globalObj.__ModuleLoader__ = {
        load: function (m) {
          capture.called = true
          capture.module = m
        }
      }
      return capture
    }

    function createRequire() {
      var jsx = function (type, props, key) {
        var p = props || {}
        if (key !== undefined && key !== null) {
          p = Object.assign({}, p, { key: key })
        }
        return React.createElement(type, p)
      }
      var jsxRuntime = { jsx: jsx, jsxs: jsx, jsxDEV: jsx, Fragment: React ? React.Fragment : undefined }
      var deps = {
        'react': React,
        'react/jsx-runtime': jsxRuntime,
        'react/jsx-dev-runtime': jsxRuntime,
        'react-dom': ReactDOM,
        'react-dom/client': ReactDOM,
        '@deepseek-ai/dsh-client-ui-primitives': primitives
      }
      return function require(name) {
        if (Object.prototype.hasOwnProperty.call(deps, name) && deps[name] !== undefined) return deps[name]
        throw new Error("Cannot find module '" + String(name) +
          "'（Lumo 的网页端运行时只提供 react / react-dom / @deepseek-ai/dsh-client-ui-primitives）")
      }
    }

    function normalizeLoaderModule(loaded, fallbackId) {
      if (typeof loaded === 'function') return { id: fallbackId, factory: loaded }
      if (!loaded || typeof loaded !== 'object') return { id: fallbackId, factory: null }
      var factory = typeof loaded.factory === 'function' ? loaded.factory : null
      return { id: typeof loaded.id === 'string' ? loaded.id : fallbackId, factory: factory }
    }

    function pickPageComponent(out) {
      if (typeof out === 'function') return out
      if (!out || typeof out !== 'object') return null
      var keys = ['Page', 'App', 'default']
      for (var i = 0; i < keys.length; i += 1) {
        if (isComponent(out[keys[i]])) return out[keys[i]]
      }
      return null
    }

    // MARK: 客户端服务

    function createSlots() {
      return {
        register: function (meta, component) {
          if (!meta || typeof meta !== 'object') throw new Error('slots.register 需要 meta 对象')
          if (!isComponent(component)) throw new Error('slots.register 需要一个 React 组件（第二个参数）')
          var rec = {
            name: typeof meta.name === 'string' ? meta.name : '',
            key: meta.key === undefined || meta.key === null ? '' : String(meta.key),
            order: typeof meta.order === 'number' ? meta.order : 0,
            select: typeof meta.select === 'function' ? meta.select : null,
            inject: typeof meta.inject === 'function' ? meta.inject : null,
            meta: meta,
            component: component
          }
          if (!rec.name) throw new Error('slots.register 的 meta.name 不能为空')
          state.slots.push(rec)
          log('注册插槽 ' + rec.name + (rec.key ? '（key=' + rec.key + '）' : ''))
          return function () {
            var i = state.slots.indexOf(rec)
            if (i >= 0) state.slots.splice(i, 1)
          }
        },
        inject: function (slotName, cb) {
          // 真实 DSH 里是“等这个插槽容器出现再注册”。Lumo 的插槽表一直在，所以立即执行回调。
          if (typeof cb !== 'function') throw new Error('slots.inject 需要回调函数')
          var dispose = cb()
          return typeof dispose === 'function' ? dispose : function () {}
        },
        list: function () {
          return state.slots.map(function (s) { return s.name + (s.key ? '#' + s.key : '') })
        },
        has: function (name) {
          return state.slots.some(function (s) { return s.name === name })
        }
      }
    }

    function createSidebarRightTabs() {
      return {
        register: function (spec) {
          if (!spec || typeof spec !== 'object') throw new Error('sidebarRightTabs.register 需要 spec 对象')
          var id = typeof spec.id === 'string' && spec.id ? spec.id : (typeof spec.kind === 'string' ? spec.kind : '')
          if (!id) throw new Error('sidebarRightTabs.register 需要 id 或 kind')
          var dup = state.tabs.filter(function (t) { return t.id === id })
          if (dup.length > 0) throw new Error('tab type "' + id + '" already registered')
          var rec = {
            id: id,
            kind: typeof spec.kind === 'string' && spec.kind ? spec.kind : id,
            title: titleText(spec.title, id),
            guide: Array.isArray(spec.guide) ? spec.guide.length : 0,
            spec: spec
          }
          state.tabs.push(rec)
          log('注册右侧栏标签类型 ' + rec.kind + '（' + rec.title + '）')
          return function () {
            var i = state.tabs.indexOf(rec)
            if (i >= 0) state.tabs.splice(i, 1)
          }
        },
        list: function () {
          return state.tabs.map(function (t) { return t.kind })
        }
      }
    }

    /** locale：插件自带文案表。没有被插件注册过的 key 一律原样返回，绝不编造文案。 */
    function createLocale() {
      var language = 'zh'
      return {
        register: function (ns, messages) {
          if (typeof ns !== 'string' || !ns) throw new Error('locale.register 需要 namespace')
          if (!messages || typeof messages !== 'object') throw new Error('locale.register 需要文案对象')
          state.locales[ns] = messages
          log('注册文案 ' + ns)
          return function () {
            try { delete state.locales[ns] } catch (e) { /* ignore */ }
          }
        },
        bind: function (ns) {
          var table = typeof ns === 'string' && ns ? ns : 'default'
          var t = function (key, vars) {
            var messages = state.locales[table] || {}
            var pack = messages[language] || messages.zh || messages.en || {}
            var value = pack[key]
            if (value === undefined && messages.zh) value = messages.zh[key]
            if (value === undefined) return String(key)
            value = String(value)
            if (vars && typeof vars === 'object') {
              value = value.replace(/\{(\w+)\}/g, function (m, k) {
                return vars[k] === undefined || vars[k] === null ? m : String(vars[k])
              })
            }
            return value
          }
          t.locale = table
          return t
        },
        language: function () { return language },
        setLanguage: function (next) { language = next === 'en' ? 'en' : 'zh' },
        namespaces: function () { return Object.keys(state.locales) }
      }
    }

    /**
     * layout：真实 DSH 壳里的「切面板」。
     *   selectPanel(id)  切到某个面板（在 Lumo 里，插件页面本身就是它的面板，记下选择即可）；
     *   selectPanel(null) 表示回到对话 → 在 Lumo 里就是关掉这个网页端页面，这是真实动作。
     */
    function createLayout() {
      return {
        selectPanel: function (id) {
          var key = id === undefined || id === null ? '' : String(id)
          state.selectedPanel = key
          log('插件请求切换面板：' + (key || '返回对话'))
          post({ type: 'panel_select', text: key })
          return true
        },
        selectedPanel: function () { return state.selectedPanel || '' }
      }
    }

    function createSidebarRight() {
      return {
        openTab: function (kind) {
          var k = String(kind === undefined || kind === null ? '' : kind)
          state.openTabRequests.push(k)
          log('插件请求打开右侧栏标签 ' + k)
          post({ type: 'open_tab', text: k })
          // 已经载入且只有这一个标签页时，插件明确要打开它，就直接切过去（不 pretend 一个不存在的侧栏）。
          var view = null
          for (var i = 0; i < state.views.length; i += 1) {
            var v = state.views[i]
            if (v.kind === 'pane' && v.openable && (v.tabKind === k || v.tabID === k)) { view = v; break }
          }
          if (view && state.activeView !== view.id) {
            try { openView(view.id) } catch (e) { /* ignore */ }
          }
          return true
        },
        activeTab: function () {
          return state.openTabRequests.length ? state.openTabRequests[state.openTabRequests.length - 1] : ''
        }
      }
    }

    var services = {
      slots: null,
      sidebarRight: null,
      sidebarRightTabs: null,
      locale: null,
      layout: null
    }

    // MARK: ctx（Cordis 风格：没 inject 就取服务属性 → 抛错）

    function createCtx(allowed) {
      var allow = {}
      ;(allowed || []).forEach(function (s) { allow[s] = true })
      var core = {
        effect: function (fn, label) {
          if (typeof fn !== 'function') return function () {}
          try {
            var r = fn()
            if (typeof r === 'function') {
              state.disposers.push(r)
              return r
            }
          } catch (e) {
            note('ctx.effect' + (label ? '（' + label + '）' : '') + ' 抛错：' + errorText(e))
          }
          return function () {}
        },
        inject: function (deps, cb) {
          var req = normalizeInject(deps)
          var missing = req.required.filter(function (s) { return AVAILABLE_SERVICES.indexOf(s) < 0 })
          if (missing.length > 0) {
            missing.forEach(function (s) { if (state.skippedInjects.indexOf(s) < 0) state.skippedInjects.push(s) })
            note('未满足的 ctx.inject 依赖：' + missing.join('、') + '（对应回调没有执行）')
            return function () {}
          }
          if (typeof cb !== 'function') return function () {}
          var child = createCtx(req.required)
          try {
            var r = cb(child)
            if (typeof r === 'function') {
              state.disposers.push(r)
              return r
            }
          } catch (e) {
            note('ctx.inject 回调抛错：' + errorText(e))
          }
          return function () {}
        },
        on: function (event) {
          state.events.push(String(event))
          return function () {}
        },
        once: function (event) { return core.on(event) },
        emit: function () {},
        plugin: function () {
          note('插件调用了 ctx.plugin()：Lumo 不加载子插件，已忽略')
          return function () {}
        },
        dispose: function () {
          var ds = state.disposers.splice(0)
          ds.forEach(function (d) { try { d() } catch (e) {} })
        },
        // Cordis 的 ctx.get(name) 是「有就拿、没有就 undefined」，不做 inject 强制。
        get: function (name) {
          if (typeof name !== 'string') return undefined
          if (AVAILABLE_SERVICES.indexOf(name) < 0) return undefined
          if (!services[name]) services[name] = makeService(name)
          return services[name]
        },
        set: function () {}
      }

      var target = {
        pluginName: state.plugin ? state.plugin.id : ''
      }

      var proxy = new Proxy(target, {
        get: function (t, prop) {
          if (typeof prop === 'symbol') return undefined
          if (META_PROPS.indexOf(prop) >= 0) {
            if (prop === 'then') return undefined
            if (prop === 'toString' || prop === 'valueOf' || prop === 'constructor') return Object.prototype[prop]
            if (prop === 'name') return 'dsh-client-ctx'
            return undefined
          }
          if (Object.prototype.hasOwnProperty.call(core, prop)) return core[prop]
          if (AVAILABLE_SERVICES.indexOf(prop) >= 0) {
            if (allow[prop]) {
              if (!services[prop]) services[prop] = makeService(prop)
              return services[prop]
            }
            // 和真实 Cordis 一致：没在 inject 里声明就取服务，会直接报错，而不是悄悄给 undefined。
            throw new Error('cannot get property "' + prop + '" without inject')
          }
          throw new Error('DSH 客户端服务 "' + String(prop) + '" 不可用：Lumo 的网页端宿主只提供 ' +
            AVAILABLE_SERVICES.join(' / '))
        },
        set: function (t, prop, value) {
          try { t[prop] = value } catch (e) {}
          return true
        }
      })
      return proxy
    }

    function makeService(name) {
      if (name === 'slots') return createSlots()
      if (name === 'sidebarRight') return createSidebarRight()
      if (name === 'sidebarRightTabs') return createSidebarRightTabs()
      if (name === 'locale') return createLocale()
      if (name === 'layout') return createLayout()
      throw new Error('DSH 客户端服务 "' + name + '" 不可用')
    }

    // MARK: 视图（页面调起）

    function buildViews() {
      var views = []
      var seen = {}

      function add(v) {
        if (seen[v.id]) return
        seen[v.id] = true
        views.push(v)
      }

      // 1) 真实 DSH 网页端插件：右侧栏标签类型 + sidebar.right.pane.tab 插槽正文
      var usedSlots = []
      state.tabs.forEach(function (tab) {
        var pane = null
        state.slots.forEach(function (s) {
          if (s.name !== 'sidebar.right.pane.tab') return
          if (pane) return
          if (s.key && (s.key === tab.id || s.key === tab.kind)) pane = s
        })
        if (pane) usedSlots.push(pane)
        add({
          id: 'tab:' + tab.kind,
          kind: 'pane',
          title: tab.title || tab.kind,
          tabKind: tab.kind,
          tabID: tab.id,
          slotRecord: pane,
          component: pane ? pane.component : null,
          openable: Boolean(pane),
          reason: pane ? '' : '注册了侧栏标签「' + tab.id + '」，但没有注册对应的 sidebar.right.pane.tab 正文插槽'
        })
      })

      // 2) 没有匹配标签类型的 pane 插槽也列出来（插件可能自己 openTab）
      state.slots.forEach(function (s) {
        if (s.name !== 'sidebar.right.pane.tab') return
        if (!s.key) return
        if (usedSlots.indexOf(s) >= 0) return
        add({
          id: 'tab:' + s.key,
          kind: 'pane',
          title: s.key,
          tabKind: s.key,
          tabID: s.key,
          slotRecord: s,
          component: s.component,
          openable: true,
          reason: ''
        })
      })

      // 2.5) 面板型插件（真实包 dsh-cyberegg 0.1.8 的注册方式：
      //      inject = ['slots','locale']，注册 sidebar.panellist 入口 + main 面板正文）：
      //      main 插槽带 key → 一个可打开的整页面；sidebar.panellist 只是侧栏入口按钮。
      var panellist = []
      state.slots.forEach(function (s) {
        if (s.name !== 'sidebar.panellist') return
        var meta = s.meta || {}
        var pid = meta.id === undefined || meta.id === null || meta.id === '' ? '' : String(meta.id)
        if (!pid) pid = s.key || 'panel'
        panellist.push({ slot: s, id: pid, label: titleText(meta.label, pid), order: s.order || 0 })
      })
      panellist.sort(function (a, b) { return (a.order || 0) - (b.order || 0) })

      var mainViews = {}
      state.slots.forEach(function (s) {
        if (s.name !== 'main') return
        if (!s.key) return
        var entry = null
        panellist.forEach(function (p) { if (!entry && p.id === s.key) entry = p })
        var viewID = 'page:' + s.key
        var openable = isComponent(s.component)
        add({
          id: viewID,
          kind: 'page',
          title: entry ? entry.label : s.key,
          tabKind: '',
          tabID: s.key,
          slotRecord: s,
          component: s.component,
          openable: openable,
          reason: openable ? '' : 'main 插槽（key=' + s.key + '）没有可渲染的 React 组件'
        })
        mainViews[s.key] = viewID
      })

      panellist.forEach(function (p) {
        var target = mainViews[p.id] || ''
        add({
          id: 'entry:' + p.id,
          kind: 'entry',
          title: p.label,
          tabKind: '',
          tabID: p.id,
          slotRecord: p.slot,
          component: null,
          openable: Boolean(target),
          alias: target,
          reason: target
            ? ''
            : '侧栏入口按钮「' + p.label + '」：插件没有注册同 id 的 main 面板，Lumo 没有 DSH 的侧栏外壳，不能单独显示这个按钮'
        })
      })

      // 3) 其它插槽：需要 DSH 页面传进来的数据（如 pendingInteraction），不能伪造，只能如实列出
      state.slots.forEach(function (s) {
        if (s.name === 'sidebar.right.pane.tab') return
        if (s.name === 'main') return
        if (s.name === 'sidebar.panellist') return
        var id = 'slot:' + s.name + (s.key ? '#' + s.key : '')
        add({
          id: id,
          kind: 'slot',
          title: s.name,
          slotRecord: s,
          component: s.component,
          openable: false,
          reason: '插槽 ' + s.name + ' 需要 DSH 页面传入的数据（例如会话里的 pendingInteraction），' +
            'Lumo 没有 DSH 对话宿主，不能伪造这些数据独立渲染；它只在 DSH 页面里才会显示'
        })
      })

      return views
    }

    function findView(id) {
      for (var i = 0; i < state.views.length; i += 1) {
        if (state.views[i].id === id) return state.views[i]
      }
      return null
    }

    function safeInject(rec) {
      if (!rec || typeof rec.inject !== 'function') return {}
      try {
        var v = rec.inject()
        return (v && typeof v === 'object') ? v : {}
      } catch (e) {
        note('插槽 ' + rec.name + ' 的 inject() 抛错：' + errorText(e))
        return {}
      }
    }

    function makeBoundary(view) {
      return class DshRenderBoundary extends React.Component {
        constructor(props) {
          super(props)
          this.state = { error: null }
        }
        static getDerivedStateFromError(err) {
          return { error: err }
        }
        componentDidCatch(err) {
          var text = '页面渲染出错：' + errorText(err)
          post({ type: 'view_error', view: view ? view.id : '', text: text })
          log('✗ ' + text)
        }
        render() {
          if (this.state.error) {
            return React.createElement('pre', { className: 'dsh-render-error' }, '页面渲染出错：' + errorText(this.state.error))
          }
          return this.props && this.props.children !== undefined ? this.props.children : null
        }
      }
    }

    function renderInto(el) {
      if (!ReactDOM || typeof ReactDOM.createRoot !== 'function') {
        throw new Error('react-dom 没有 createRoot（本地 react-dom.js 没加载成功）')
      }
      if (!stage) throw new Error('页面里没有 #stage 容器')
      if (state.root) {
        try { state.root.unmount() } catch (e) { /* ignore */ }
        state.root = null
      }
      clearStage()
      var root = ReactDOM.createRoot(stage)
      state.root = root
      root.render(el)
    }

    function tabInfoFor(view) {
      return function () {
        return {
          tab: {
            id: view.tabID || view.id,
            kind: view.tabKind || '',
            title: view.title,
            actions: {
              close: function () { closeView() }
            }
          }
        }
      }
    }

    function openView(rawId) {
      var id = String(rawId === undefined || rawId === null ? '' : rawId)
      var view = findView(id)
      if (!view) {
        var list = state.views.map(function (v) { return v.id }).join(', ')
        return {
          ok: false, view: id,
          error: '插件没有注册视图 ' + (id || '（空）') + '。已注册：' + (list || '（无）')
        }
      }
      // 侧栏入口（entry:xxx）指向它对应的 main 面板：直接调起真正的页面
      if (view.alias) {
        var target = findView(view.alias)
        if (target) view = target
      }
      if (!view.openable || !view.component) {
        return { ok: false, view: id, error: view.reason || '这个视图不能独立渲染' }
      }
      if (!React) return { ok: false, view: id, error: 'React 没加载，无法渲染' }
      var props = safeInject(view.slotRecord || {})
      if (view.kind === 'pane') props.useTabInfo = tabInfoFor(view)
      var Boundary = makeBoundary(view)
      try {
        renderInto(React.createElement(Boundary, null, React.createElement(view.component, props)))
      } catch (e) {
        var msg = '渲染失败：' + errorText(e)
        post({ type: 'view_error', view: id, text: msg })
        return { ok: false, view: id, error: msg }
      }
      state.activeView = id
      post({ type: 'view_opened', view: view.id, text: view.title })
      log('已打开视图 ' + view.title + '（' + id + '）')
      return { ok: true, view: view.id, kind: view.kind, title: view.title }
    }

    function closeView() {
      if (state.root) {
        try { state.root.unmount() } catch (e) { /* ignore */ }
        state.root = null
      }
      if (!state.activeView) return { ok: true, closed: false }
      state.activeView = ''
      clearStage()
      renderChooser()
      post({ type: 'view_closed', text: '' })
      return { ok: true, closed: true }
    }

    // MARK: 没有可自动打开的视图时，用原生 DOM 列出注册到的视图（页面调起入口）

    function renderChooser() {
      if (!doc || !stage) return
      if (typeof doc.createElement !== 'function') return
      if (state.root) {
        try { state.root.unmount() } catch (e) { /* ignore */ }
        state.root = null
      }
      clearStage()
      var wrap = doc.createElement('div')
      wrap.className = 'dsh-chooser'
      var head = doc.createElement('div')
      head.className = 'dsh-chooser-head'
      head.textContent = state.views.length
        ? '这个插件注册了 ' + state.views.length + ' 处界面。点一个打开：'
        : '这个插件没有注册可显示的界面。'
      wrap.appendChild(head)
      state.views.forEach(function (v) {
        var row = doc.createElement('button')
        row.className = 'dsh-chooser-row' + (v.openable ? '' : ' dim')
        row.textContent = (v.openable ? '▸ ' : '· ') + v.title + ' — ' + v.id
        row.disabled = !v.openable
        row.onclick = function () {
          if (!v.openable) return
          openView(v.id)
        }
        wrap.appendChild(row)
        if (!v.openable && v.reason) {
          var why = doc.createElement('div')
          why.className = 'dsh-chooser-why'
          why.textContent = v.reason
          wrap.appendChild(why)
        }
      })
      stage.appendChild(wrap)
    }

    // MARK: 载入一个插件

    function fail(message, stack, needs) {
      post({ type: 'module_error', text: message })
      return snapshot(false, message, stack, needs)
    }

    function snapshot(okFlag, error, stack, needs) {
      return {
        ok: okFlag,
        id: state.plugin ? state.plugin.id : '',
        title: state.plugin ? state.plugin.title : '',
        module: state.moduleShape,
        exports: state.exportsKeys.slice(),
        services: AVAILABLE_SERVICES.slice(),
        declaredInject: state.declaredInject.slice(),
        skippedInjects: state.skippedInjects.slice(),
        tabs: state.tabs.map(function (t) { return { id: t.id, kind: t.kind, title: t.title } }),
        slots: state.slots.map(function (s) { return { name: s.name, key: s.key } }),
        views: state.views.map(function (v) {
          return { id: v.id, kind: v.kind, title: v.title, openable: Boolean(v.openable), reason: v.reason || '' }
        }),
        notes: state.notes.slice(),
        events: state.events.slice(),
        openTabs: state.openTabRequests.slice(),
        error: error || '',
        stack: stack || '',
        needs: needs || [],
        applied: state.applied,
        activeView: state.activeView,
        selectedPanel: state.selectedPanel || '',
        localeNamespaces: Object.keys(state.locales || {})
      }
    }

    async function loadSource(payload) {
      var id = payload && payload.id ? String(payload.id) : ''
      var title = payload && payload.title ? String(payload.title) : id
      state.plugin = {
        id: id,
        title: title,
        entry: payload && payload.entry ? String(payload.entry) : '',
        hostState: payload && payload.hostState ? String(payload.hostState) : ''
      }
      if (!React || !ReactDOM) {
        return fail('网页端的 React 没加载成功（Resources/plugin-runtime 里的 react.js / react-dom.js 缺失）')
      }
      var source = payload && typeof payload.source === 'string' ? payload.source : ''
      if (!source) return fail('插件网页端文件是空的')

      log('开始载入 ' + id + (state.plugin.entry ? '（' + state.plugin.entry + '）' : ''))
      var capture = installLoader()
      try {
        // 间接 eval：在全局作用域执行打包产物（和真实 DSH 网页端一样由 __ModuleLoader__ 收模块）。
        ;(0, eval)(source)
      } catch (e) {
        var msg = errorText(e)
        if (e && e.name === 'SyntaxError') {
          if (/(^|\n)\s*(export|import)\s/.test(source)) {
            msg = '文件是 ESM 模块（含 import/export 语句），不是 DSH 网页端的 __ModuleLoader__ 打包产物；' +
              'Lumo 不做打包/转译：' + msg
          } else {
            msg = '语法错误：' + msg
          }
        }
        return fail('插件网页端代码执行失败：' + msg, stackHead(e))
      }
      if (!capture.called) {
        return fail('脚本没有调用 window.__ModuleLoader__.load(...)，不是 DSH 网页端插件包')
      }
      var mod = normalizeLoaderModule(capture.module, id)
      if (!mod.factory) return fail('__ModuleLoader__.load 传进来的模块没有 factory 函数')

      var out
      try {
        out = mod.factory(createRequire())
      } catch (e) {
        return fail('模块 factory 执行失败：' + errorText(e), stackHead(e))
      }
      if (out === undefined || out === null) out = {}
      state.exportsKeys = Object.keys(out)

      if (out && typeof out.apply === 'function') {
        return await applyModule(out, mod)
      }
      var page = pickPageComponent(out)
      if (page) {
        state.moduleShape = 'react-page'
        state.views = [{
          id: 'page', kind: 'page', title: '页面', component: page, openable: true, reason: '', slotRecord: null
        }]
        state.applied = true
        log('✓ 已载入 React 页面组件（导出：' + (state.exportsKeys.join(', ') || 'default') + '）')
        return snapshot(true, '', '', [])
      }
      return fail('模块既没有导出 apply(ctx)（DSH 网页端插件），也没有可渲染的 React 组件（Page / App / default）。导出：' +
        (state.exportsKeys.join(', ') || '（空）'))
    }

    async function applyModule(out, mod) {
      state.moduleShape = 'apply'
      var declared = normalizeInject(out.inject)
      state.declaredInject = declared.required.slice()
      var missing = declared.required.filter(function (s) { return AVAILABLE_SERVICES.indexOf(s) < 0 })
      if (missing.length > 0) {
        state.skippedInjects = missing.slice()
        return fail('插件声明需要客户端服务 ' + missing.join('、') + '；Lumo 的网页端宿主只提供 ' +
          AVAILABLE_SERVICES.join(' / ') + '，没有调用 apply(ctx)', '', missing)
      }
      var ctx = createCtx(declared.required)
      try {
        var ret = out.apply(ctx)
        if (ret && typeof ret.then === 'function') await ret
      } catch (e) {
        return fail('apply(ctx) 抛错：' + errorText(e), stackHead(e))
      }
      state.applied = true
      state.views = buildViews()
      log('✓ ' + (mod.id || state.plugin.id) + ' 已 apply：注册 ' + state.slots.length + ' 个插槽、' +
        state.tabs.length + ' 个标签类型、' + state.views.length + ' 个视图' +
        (state.exportsKeys.length ? '（导出 ' + state.exportsKeys.join(', ') + '）' : ''))
      return snapshot(true, '', '', [])
    }

    // MARK: 结果回传（宿主要求「异步回传」时用）

    // WebKit 的 callAsyncJavaScript 偶尔拿不到 Promise 的返回值（返回 nil / 非字符串），
    // 所以每次调起都带一个 token：结果同时记进这张表，宿主可以再用 takeOutcome(token) 取一次。
    var outcomes = {}
    var order = []
    var lastJSON = ''

    function rememberOutcome(token, json) {
      lastJSON = json
      if (!token) return json
      outcomes[token] = json
      try { post({ type: "outcome", token: token, json: json }) } catch (_) {}
      order.push(token)
      while (order.length > 8) {
        var old = order.shift()
        if (old !== token) delete outcomes[old]
      }
      return json
    }

    function takeOutcome(token) {
      var key = String(token === undefined || token === null ? '' : token)
      var found = Object.prototype.hasOwnProperty.call(outcomes, key) ? outcomes[key] : ''
      delete outcomes[key]
      return typeof found === 'string' ? found : ''
    }

    /** 出错时也回一份和正常结果同形状的 JSON，绝不让宿主拿到空字符串。 */
    function failureJSON(payload, message, stack) {
      var id = payload && payload.id ? String(payload.id) : ''
      return JSON.stringify({
        ok: false,
        id: id,
        title: payload && payload.title ? String(payload.title) : id,
        module: state.moduleShape || '',
        exports: state.exportsKeys.slice(),
        services: AVAILABLE_SERVICES.slice(),
        declaredInject: state.declaredInject.slice(),
        skippedInjects: state.skippedInjects.slice(),
        tabs: [], slots: [], views: [],
        notes: state.notes.slice(),
        events: state.events.slice(), openTabs: [], needs: [],
        error: String(message || '插件网页端没有给出原因的失败'),
        stack: String(stack || ''),
        applied: state.applied,
        activeView: '', selectedPanel: '', localeNamespaces: []
      })
    }

    async function runPlugin(payload) {
      teardown()
      payload = payload || {}
      var result = await loadSource(payload)
      if (!result.ok) return JSON.stringify(result)
      var wanted = payload.view ? String(payload.view) : ''
      var auto = wanted
        ? wanted
        : (function () {
          var open = state.views.filter(function (v) { return v.openable && v.component })
          return open.length === 1 ? open[0].id : ''
        })()
      if (auto) {
        var opened = openView(auto)
        if (opened.ok) {
          result.activeView = opened.view
        } else {
          result.viewError = opened.error
          post({ type: 'view_error', view: auto, text: opened.error })
        }
      } else {
        renderChooser()
      }
      return JSON.stringify(result)
    }

    /** 宿主入口：永远 resolve 成一个 JSON 字符串（失败也一样），并记进 token 邮箱。 */
    async function openPlugin(payload) {
      payload = payload || {}
      var token = payload.token ? String(payload.token) : ''
      var json = ''
      // 每次载入都换掉路由表：没传 routes 就是空表（绝不留上一个插件的路由）。
      routeBridge.setTable({
        pluginID: payload.id ? String(payload.id) : '',
        routes: Array.isArray(payload.routes) ? payload.routes : [],
        allowWrite: payload.allowWrite === true,
        confirmed: payload.confirmed === true,
        base: payload.base ? String(payload.base) : ''
      })
      try {
        json = await runPlugin(payload)
      } catch (e) {
        json = failureJSON(payload, '插件网页端执行抛错：' + errorText(e), stackHead(e, 4))
      }
      if (typeof json !== 'string' || !json) {
        json = failureJSON(payload, '插件网页端没有返回结果（运行时内部异常）', '')
      }
      return rememberOutcome(token, json)
    }

    return {
      version: VERSION,
      services: AVAILABLE_SERVICES.slice(),
      openPlugin: openPlugin,
      takeOutcome: takeOutcome,
      lastOutcome: function () { return lastJSON },
      openSource: function (payload) {
        payload = payload || {}
        return openPlugin({ id: payload.id, title: payload.title || payload.id, entry: '', source: payload.source, view: payload.view, token: payload.token })
      },
      openView: function (id) { return JSON.stringify(openView(id)) },
      closeView: function () { return JSON.stringify(closeView()) },
      // 受限路由兼容层（页面 / 宿主 / 测试共用同一套判定）
      routes: function () { return routeBridge.table() },
      resolveRoute: function (url, method) { return routeBridge.resolve(url, method) },
      fetchRoute: function (url, init) { return routeBridge.fetchRoute(url, init) },
      setRoutes: function (next) { return routeBridge.setTable(next) },
      installRouteBridge: function () { return routeBridge.install() },
      uninstallRouteBridge: function () { return routeBridge.uninstall() },
      dispose: teardown,
      viewer: function () { return doc && stage ? true : false }
    }
  }

  global.DSHWebRuntime = {
    version: VERSION,
    services: AVAILABLE_SERVICES.slice(),
    normalizeInject: normalizeInject,
    errorText: errorText,
    createHost: createHost,
    routeModel: {
      normalizeRoutes: normalizeRoutes,
      parsePluginPath: parsePluginPath,
      resolveRoute: resolveRoute,
      syntheticResponse: syntheticResponse,
      makeResponse: makeResponse,
      createRouteBridge: createRouteBridge,
      routeJSON: routeJSON,
      READ_METHODS: ROUTE_READ_METHODS.slice(),
      WRITE_METHODS: ROUTE_WRITE_METHODS.slice(),
      MAX_RESPONSE_BYTES: ROUTE_MAX_RESPONSE_BYTES,
      MAX_CONCURRENCY: ROUTE_MAX_CONCURRENCY,
      TIMEOUT_MS: ROUTE_TIMEOUT_MS,
      LOOPBACK_HOSTS: ROUTE_LOOPBACK_HOSTS.slice()
    }
  }

  // MARK: - 浏览器里自启动

  var isBrowser = typeof window !== 'undefined' && typeof window.document !== 'undefined'
  if (isBrowser && window.React && window.ReactDOM) {
    var $ = function (id) { return window.document.getElementById(id) }
    var logEl = $('log')
    var stageEl = $('stage')
    var dotEl = $('dot')
    var stateEl = $('state')

    var uiLog = function (text, cls) {
      if (!logEl) return
      var span = window.document.createElement('span')
      if (cls) span.className = cls
      span.textContent = String(text) + '\n'
      logEl.appendChild(span)
    }
    var uiSet = function (text, cls) {
      if (stateEl) stateEl.textContent = text
      if (dotEl) dotEl.className = cls || ''
    }
    var postToHost = function (message) {
      try {
        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dsh) {
          window.webkit.messageHandlers.dsh.postMessage(message)
        }
      } catch (e) { /* 宿主不在也不影响页面自身 */ }
    }

    window.DSHWeb = createHost({
      React: window.React,
      ReactDOM: window.ReactDOM,
      primitives: window.DSHPrimitives || {},
      stage: stageEl,
      doc: window.document,
      global: window,
      post: postToHost,
      log: function (text) { uiLog(text) }
    })

    // 老接口（6d 的兼容预览用的 window.DSH.load）保留，内部走同一套真实加载。
    window.DSH = {
      ready: true,
      load: function (id, src) {
        return window.DSHWeb.openSource({ id: String(id || ''), title: String(id || ''), source: String(src || '') })
      }
    }

    var primCount = 0
    try { primCount = Object.keys(window.DSHPrimitives || {}).length } catch (e) { primCount = 0 }
    uiSet('网页运行时 ' + VERSION + ' 就绪', 'ok')
    uiLog('✓ react ' + (window.React.version || '?') + ' / react-dom ' + (window.ReactDOM.version || '?'), 'ok')
    uiLog('✓ 客户端服务：' + AVAILABLE_SERVICES.join(' / ') + '；primitives 导出 ' + primCount + ' 项', 'ok')
    uiLog('✓ 界面原语是本地兼容实现，不是 @deepseek-ai/dsh-client-ui-primitives 真包', 'dim')
    postToHost({ type: 'ready', text: String(VERSION) })
  } else if (isBrowser) {
    var failPost = function (text) {
      try {
        window.webkit.messageHandlers.dsh.postMessage({ type: 'error', text: text })
      } catch (e) { /* ignore */ }
      var el = window.document.getElementById('state')
      if (el) el.textContent = text
      var dd = window.document.getElementById('dot')
      if (dd) dd.className = 'bad'
    }
    failPost('网页运行时缺少 React / ReactDOM（Resources/plugin-runtime 资源没打进 App？）')
  }
})(typeof window !== 'undefined' ? window : globalThis)
