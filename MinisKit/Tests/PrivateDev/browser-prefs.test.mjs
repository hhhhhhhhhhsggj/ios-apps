import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'

// 说明：本机没有 Swift 编译器，沿用 Tests/PrivateDev 既有做法——直接读 Swift 源码做契约断言。
// 行为规则在注释里标明对应的类型 / 函数；本测试只读源码，不跑浏览器、不接触任何 Cookie 数据。
const read = file => readFileSync(new URL('../../MinisKit/' + file, import.meta.url), 'utf8')

const view = read('Views/LumoBrowserSettings.swift')
const bus = read('Core/BrowserBus.swift')
const browserView = read('Views/BrowserView.swift')
const mcp = read('Core/MCPServer.swift')

const count = (text, needle) => text.split(needle).length - 1
// 负向断言只看代码行，忽略中文注释（注释里会提到被禁止的 API 名字）
const codeOnly = text => text.split('\n')
  .filter(line => { const t = line.trim(); return !t.startsWith('//') })
  .join('\n')
const sliceBetween = (text, start, end) => {
  const a = text.indexOf(start)
  const b = text.indexOf(end, a + start.length)
  assert.ok(a >= 0 && b > a, `找不到片段：${start} … ${end}`)
  return text.slice(a, b)
}

test('入口：@MainActor LumoBrowserSettings: View，原生 Form + Section，无紫色主题 / 无卡片', () => {
  assert.match(view, /@MainActor\s+struct LumoBrowserSettings: View/)
  assert.match(view, /@ObservedObject private var prefs = LumoBrowserPrefs\.shared/)
  assert.match(view, /@ObservedObject private var cookies = LumoBrowserCookieStore\.shared/)
  assert.match(view, /Form \{\s*\n\s*uaSection\s*\n\s*viewportSection\s*\n\s*cookieSection\s*\n\s*\}/)
  for (const header of ['浏览器标识（UA）', '网页视口', 'Cookie 与站点数据']) {
    assert.match(view, new RegExp(`header: \\{\\s*\\n\\s*Text\\("${header}"\\)`))
  }
  assert.match(view, /\.navigationTitle\("浏览器设置"\)/)
  // 黑色主字 + 灰色说明：主文字不强加紫色，说明统一 .font(.footnote) + .foregroundStyle(.secondary)
  assert.ok(count(view, '.foregroundStyle(.secondary)') >= 8)
  assert.doesNotMatch(view, /LumoTheme|violet|purple|LinearGradient|\.background\(|RoundedRectangle|LumoSummaryCard/)
  // 三个分组用系统 Section，不自己叠卡片
  assert.equal(count(view, 'Section {'), 3)
  assert.equal(count(view, 'header: {'), 3)
  assert.equal(count(view, 'footer: {'), 3)
})

test('UA 三档：Mobile Safari / Desktop Safari / 自定义，自定义清洗并限长', () => {
  const enumBody = sliceBetween(view, 'enum LumoBrowserUAMode', 'enum LumoBrowserViewportMode')
  const cases = [...enumBody.matchAll(/^\s{4}case (\w+)/gm)].map(m => m[1])
  assert.deepEqual(cases, ['mobile', 'desktop', 'custom'])
  assert.match(enumBody, /case \.mobile: return "Mobile Safari"/)
  assert.match(enumBody, /case \.desktop: return "Desktop Safari"/)
  assert.match(enumBody, /case \.custom: return "自定义 UA"/)
  assert.match(enumBody, /static let mobileSafariUA = "Mozilla\/5\.0 \(iPhone; CPU iPhone OS [\d_]+ like Mac OS X\) AppleWebKit\/605\.1\.15 \(KHTML, like Gecko\) Version\/[\d.]+ Mobile\/15E148 Safari\/604\.1"/)
  assert.match(enumBody, /static let desktopSafariUA = "Mozilla\/5\.0 \(Macintosh; Intel Mac OS X 10_15_7\) AppleWebKit\/605\.1\.15 \(KHTML, like Gecko\) Version\/[\d.]+ Safari\/605\.1\.15"/)
  assert.match(enumBody, /static let customLimit = 512/)
  // 自定义 UA：去掉控制字符与首尾空白；空或超长返回 nil（退回系统默认）
  assert.match(enumBody, /raw\.components\(separatedBy: \.controlCharacters\)\.joined\(\)/)
  assert.match(enumBody, /guard !cleaned\.isEmpty, cleaned\.count <= customLimit else \{ return nil \}/)
  assert.match(enumBody, /case \.custom: return customUserAgent\(from: custom\)/)
  // 界面绑定三档选择器
  assert.match(view, /Picker\("浏览器标识", selection: \$prefs\.uaMode\)/)
  assert.match(view, /ForEach\(LumoBrowserUAMode\.allCases\)/)
  assert.match(view, /TextField\("自定义 UA 字符串", text: \$prefs\.uaCustom/)
  // 自定义 UA 提示（空 / 超长退回默认）由 prefs 给出，灰色说明显示
  assert.match(view, /if let hint = prefs\.customUAHint \{\s*\n\s*Text\(hint\)\s*\n\s*\.font\(\.footnote\)\s*\n\s*\.foregroundStyle\(\.secondary\)/)
})

test('视口：默认 / 自定义宽高，注入脚本改写 viewport 宽度并用 min-height 表达高度', () => {
  const modeBody = sliceBetween(view, 'enum LumoBrowserViewportMode', 'enum LumoBrowserViewport {')
  assert.deepEqual([...modeBody.matchAll(/^\s{4}case (\w+)/gm)].map(m => m[1]), ['device', 'custom'])
  assert.match(modeBody, /case \.device: return "默认（跟随窗口）"/)
  assert.match(modeBody, /case \.custom: return "自定义宽高"/)

  const vp = sliceBetween(view, 'enum LumoBrowserViewport {', 'struct LumoBrowserCookieSite')
  assert.match(vp, /static let range = 200\.\.\.4096/)
  assert.match(vp, /static let defaultWidth = 980/)
  assert.match(vp, /static let defaultHeight = 0/)
  assert.match(vp, /static func clampWidth\(_ value: Int\) -> Int \{\s*\n\s*min\(max\(value, range\.lowerBound\), range\.upperBound\)/)
  assert.match(vp, /static func clampHeight\(_ value: Int\) -> Int \{\s*\n\s*guard value > 0 else \{ return 0 \}/)
  // 脚本：改 meta[name=viewport] 的 width；Safari 不认 height，用根元素 min-height
  assert.match(vp, /static func script\(width: Int, height: Int\) -> String/)
  assert.match(vp, /querySelectorAll\('meta\[name="viewport"\]'\)/)
  assert.match(vp, /var content = 'width=' \+ W;/)
  assert.match(vp, /meta\.setAttribute\('content', content\)/)
  assert.match(vp, /root\.style\.setProperty\('min-width', W \+ 'px'\)/)
  assert.match(vp, /root\.style\.setProperty\('min-height', H \+ 'px'\)/)
  assert.match(vp, /root\.style\.removeProperty\('min-height'\)/)
  assert.match(vp, /setTimeout\(apply, 300\);\s*\n\s*setTimeout\(apply, 1200\);/)
  // 只注入页面，不改 WKWebView 自身 frame / 不走私有 API
  assert.doesNotMatch(vp, /frame\s*=|pageZoom|setValue\(|evaluateJavaScript/)
  // 界面：模式选择器 + 宽高输入 + 灰色生效提示
  assert.match(view, /Picker\("网页视口", selection: \$prefs\.viewportMode\)/)
  assert.match(view, /LabeledContent\("宽度"\) \{\s*\n\s*TextField\("宽", value: \$prefs\.viewportWidth, format: \.number\)/)
  assert.match(view, /LabeledContent\("高度"\) \{\s*\n\s*TextField\("高", value: \$prefs\.viewportHeight, format: \.number\)/)
  assert.match(view, /private var viewportSummary: String \{/)
  assert.match(view, /Safari 不支持 viewport 的高度/)
})

test('偏好持久化：改完写入 UserDefaults 并防抖下推到 BrowserBus.shared；重启由 init 读回', () => {
  const prefs = sliceBetween(view, 'final class LumoBrowserPrefs', 'final class LumoBrowserCookieStore')
  // 五个键
  for (const key of ['uaMode', 'uaCustom', 'viewportMode', 'viewportWidth', 'viewportHeight']) {
    assert.match(prefs, new RegExp(`static let ${key} = "pref\\.browser\\.${key}"`))
  }
  // didSet 即时落盘 + 防抖下推
  assert.match(prefs, /@Published var uaMode: LumoBrowserUAMode \{\s*\n\s*didSet \{ d\.set\(uaMode\.rawValue, forKey: Keys\.uaMode\); scheduleApply\(\) \}/)
  assert.match(prefs, /@Published var uaCustom: String \{\s*\n\s*didSet \{ d\.set\(uaCustom, forKey: Keys\.uaCustom\); scheduleApply\(\) \}/)
  assert.match(prefs, /@Published var viewportMode: LumoBrowserViewportMode \{\s*\n\s*didSet \{ d\.set\(viewportMode\.rawValue, forKey: Keys\.viewportMode\); scheduleApply\(\) \}/)
  assert.match(prefs, /@Published var viewportWidth: Int \{\s*\n\s*didSet \{ d\.set\(viewportWidth, forKey: Keys\.viewportWidth\); scheduleApply\(\) \}/)
  assert.match(prefs, /@Published var viewportHeight: Int \{\s*\n\s*didSet \{ d\.set\(viewportHeight, forKey: Keys\.viewportHeight\); scheduleApply\(\) \}/)
  // init 读回（重启后保持上次选择）
  assert.match(prefs, /uaMode = LumoBrowserUAMode\(rawValue: defaults\.string\(forKey: Keys\.uaMode\) \?\? ""\) \?\? \.mobile/)
  assert.match(prefs, /uaCustom = defaults\.string\(forKey: Keys\.uaCustom\) \?\? ""/)
  assert.match(prefs, /viewportMode = LumoBrowserViewportMode\(rawValue: defaults\.string\(forKey: Keys\.viewportMode\) \?\? ""\) \?\? \.device/)
  assert.match(prefs, /viewportWidth = defaults\.object\(forKey: Keys\.viewportWidth\) as\? Int \?\? LumoBrowserViewport\.defaultWidth/)
  assert.match(prefs, /viewportHeight = defaults\.object\(forKey: Keys\.viewportHeight\) as\? Int \?\? LumoBrowserViewport\.defaultHeight/)
  // 下推目标：只推 BrowserBus.shared（不新建实例、不碰隔离页）
  assert.match(prefs, /func applyNow\(\) \{\s*\n\s*BrowserBus\.shared\.applyAppearance\(userAgent: userAgent, viewportScript: viewportScript\)\s*\n\s*\}/)
  assert.doesNotMatch(prefs, /BrowserBus\(/)
  // 逐字输入防抖 400ms，避免每敲一下都重载页面
  assert.match(prefs, /applyTask\?\.cancel\(\)/)
  assert.match(prefs, /try\? await Task\.sleep\(nanoseconds: 400_000_000\)/)
  assert.match(prefs, /guard let self, !Task\.isCancelled else \{ return \}/)
  // 启动读取：同一套键 + reload:false（还没加载页面）
  assert.match(prefs, /static func applyStored\(to bus: BrowserBus\)/)
  assert.match(prefs, /bus\.applyAppearance\(userAgent: ua, viewportScript: script, reload: false\)/)
  assert.match(view, /if viewportMode == \.custom \{\s*\n\s*let w = defaults\.object\(forKey: Keys\.viewportWidth\)/)
})

test('实际应用：BrowserBus.applyAppearance 写 customUserAgent + 用户脚本 + 快照注入 + 必要时重载', () => {
  assert.match(bus, /private var viewportUserScript: WKUserScript\?/)
  assert.match(bus, /func applyAppearance\(userAgent: String\?, viewportScript: String\?, reload: Bool = true\) \{\s*\n\s*guard !isolated else \{ return \}/)
  // UA 真的写到 WKWebView 上
  assert.match(bus, /let nextUA: String\? = trimmed\.isEmpty \? nil : trimmed/)
  assert.match(bus, /let uaChanged = webView\.customUserAgent != nextUA/)
  assert.match(bus, /webView\.customUserAgent = nextUA/)
  // 视口：只换自己那一条用户脚本，不影响其它脚本
  assert.match(bus, /controller\.userScripts\.filter[\s\S]*?controller\.removeAllUserScripts\(\)[\s\S]*?controller\.addUserScript\(existing\)/)
  assert.ok(browserView.includes('BrowserPanel(webView: bus.webView)'))
  assert.match(bus, /let script = WKUserScript\(source: source, injectionTime: \.atDocumentEnd, forMainFrameOnly: true\)/)
  assert.match(bus, /controller\.addUserScript\(script\)/)
  assert.match(bus, /viewportUserScript = script/)
  // 已加载的当前页立刻注入一次，不等下次导航
  assert.match(bus, /if webView\.url != nil \{ webView\.evaluateJavaScript\(source, completionHandler: nil\) \}/)
  // UA 改变 / 从自定义视口切回默认时重载当前页；AI 操作中不打断
  assert.match(bus, /let needsReload = uaChanged \|\| \(hadScript && source/)
  assert.match(bus, /if reload, needsReload, !isAIDriving, webView\.url != nil \{ webView\.reload\(\) \}/)
})

test('重启读取偏好：BrowserBus.init 末尾对非隔离实例套用已保存设置', () => {
  assert.match(bus, /\/\/ 重启后读回用户保存的 UA \/ 视口偏好。隔离实例（MCP 等外部 Agent）不读也不套用。\s*\n\s*if !isolated \{ LumoBrowserPrefs\.applyStored\(to: self\) \}/)
  // 顺序：必须先建好 webView、super.init 之后才调用
  const initBody = sliceBetween(bus, 'init(isolated: Bool) {', '// MARK: 用户浏览器外观')
  const idxWebView = initBody.indexOf('webView = WKWebView(frame: .zero, configuration: cfg)')
  const idxSuper = initBody.indexOf('super.init()')
  const idxApply = initBody.indexOf('if !isolated { LumoBrowserPrefs.applyStored(to: self) }')
  assert.ok(idxWebView >= 0 && idxSuper > idxWebView && idxApply > idxSuper, 'applyStored 必须在 super.init 之后')
})

test('不干扰 MCP 隔离页：隔离实例不套外观、非持久化数据仓不变、Cookie 只操作共享页的数据仓', () => {
  // 隔离实例仍用非持久化数据仓，applyStored 只在 !isolated 分支；applyAppearance 自身也拒绝隔离实例
  assert.match(bus, /if isolated \{ cfg\.websiteDataStore = \.nonPersistent\(\) \}/)
  assert.match(bus, /if !isolated \{ LumoBrowserPrefs\.applyStored\(to: self\) \}/)
  assert.match(bus, /guard !isolated else \{ return \}/)
  assert.equal(count(bus, 'LumoBrowserPrefs.applyStored'), 1)
  assert.match(mcp, /BrowserBus\(isolated:true\)/)
  // Cookie 数据仓取自 BrowserBus.shared 的 webView 配置，不是 .default()，也从不新建 / 触碰隔离实例
  const store = sliceBetween(view, 'final class LumoBrowserCookieStore', '// MARK: - 设置页')
  assert.match(store, /self\.store = store \?\? BrowserBus\.shared\.webView\.configuration\.websiteDataStore/)
  assert.doesNotMatch(codeOnly(store), /BrowserBus\(|\.default\(\)|\.nonPersistent\(\)/)
  assert.doesNotMatch(codeOnly(view), /BrowserBus\(isolated/)
})

test('Cookie 隐私：只读元数据（域名 + 条数），不读取 / 保存 / 输出任何 Cookie 值或凭据', () => {
  // 只查 Cookie 类型
  assert.match(view, /static let types: Set<String> = \[WKWebsiteDataTypeCookies\]/)
  // 只用系统元数据接口：fetchDataRecords / removeData(for:) / removeData(modifiedSince:)
  assert.match(view, /store\.fetchDataRecords\(ofTypes: types\)/)
  assert.match(view, /store\.removeData\(ofTypes: types, for: matched\)/)
  assert.match(view, /store\.removeData\(ofTypes: types, modifiedSince: \.distantPast\)/)
  // 禁止读取 Cookie 内容 / 凭据的接口与字段
  assert.doesNotMatch(codeOnly(view), /getAllCookies|WKHTTPCookieStore|HTTPCookie|document\.cookie|\.value\b|cookieValue|cookieName|\.path\b|expires|isSecure|sameSite|httpOnly/i)
  // 记录模型只有域名与条数；映射只取 displayName 与命中 Cookie 类型的 dataTypes 数量
  const siteStruct = sliceBetween(view, 'struct LumoBrowserCookieSite', 'enum LumoBrowserCookies')
  assert.match(siteStruct, /let domain: String/)
  assert.match(siteStruct, /let count: Int/)
  assert.equal(count(siteStruct, 'let '), 2)
  assert.doesNotMatch(siteStruct, /value|path|expires|secure|token|credential/i)
  const pure = sliceBetween(view, 'enum LumoBrowserCookies', 'final class LumoBrowserPrefs')
  assert.match(pure, /let domain = record\.displayName\.trimmingCharacters\(in: \.whitespacesAndNewlines\)/)
  assert.match(pure, /record\.dataTypes\.contains\(WKWebsiteDataTypeCookies\)/)
  assert.equal(count(pure, 'record.displayName'), 1, '只取域名')
  assert.equal(count(pure, 'record.dataTypes'), 2, '只取数据类型（是否含 Cookie / 命中数）')
  assert.doesNotMatch(codeOnly(pure), /record\.(?!displayName|dataTypes)/)
  // 列表只展示 site.domain 与 site.count
  const row = sliceBetween(view, 'private func cookieRow(_ site: LumoBrowserCookieSite)', 'private var clearAllButton')
  assert.match(row, /Text\(site\.domain\)/)
  assert.match(row, /Text\("\\\(site\.count\) 条记录"\)/)
  // 正文字段只用 domain 与 count（accessibilityLabel 里再引用一次 domain 便于读屏）
  assert.equal(count(row, 'site.domain'), 2)
  assert.equal(count(row, 'site.count'), 1)
  assert.doesNotMatch(codeOnly(row), /site\.(?!domain|count)/)
  // 界面明确说明不读取 Cookie 内容
  assert.match(view, /不提供 Cookie 名称、值或单个域名下的 Cookie 条数，本页也不会读取、显示或输出任何 Cookie 内容与凭据/)
})

test('Cookie 列表：按域名搜索并显示数量；清除单域 / 全部都要二次确认并提示可能退出登录', () => {
  // 搜索框绑定 query，按域名过滤；旁边有手动重新读取按钮（.task 初次加载）
  assert.match(view, /TextField\("按域名搜索", text: \$query\)/)
  assert.match(view, /\.task \{ cookies\.refresh\(\) \}/)
  assert.match(view, /accessibilityLabel\("重新读取 Cookie 域名"\)/)
  assert.doesNotMatch(codeOnly(view), /\.refreshable/)
  assert.match(view, /private var filtered: \[LumoBrowserCookieSite\] \{\s*\n\s*LumoBrowserCookies\.filter\(cookies\.sites, query: query\)/)
  const pure = sliceBetween(view, 'enum LumoBrowserCookies', 'final class LumoBrowserPrefs')
  assert.match(pure, /let q = query\.trimmingCharacters\(in: \.whitespacesAndNewlines\)\.lowercased\(\)/)
  assert.match(pure, /return sites\.filter \{ \$0\.domain\.lowercased\(\)\.contains\(q\) \}/)
  assert.match(view, /return "共 \\\(all\.count\) 个域名 · \\\(LumoBrowserCookies\.total\(all\)\) 条 Cookie 记录"/)
  assert.match(view, /return "匹配 \\\(filtered\.count\) \/ \\\(all\.count\) 个域名 · \\\(LumoBrowserCookies\.total\(filtered\)\) 条 Cookie 记录"/)
  // 单域：行内清除 → 待确认 → 确认弹窗 destructive
  assert.match(view, /@State private var clearTarget: ClearTarget\?/)
  assert.match(view, /Button\("清除"\) \{ clearTarget = \.site\(site\) \}/)
  // 全部：按钮也走同一个确认弹窗
  assert.match(view, /Button\(role: \.destructive\) \{\s*\n\s*clearTarget = \.all\s*\n\s*\} label: \{\s*\n\s*Text\(cookies\.sites\.isEmpty \? "清除全部 Cookie" : "清除全部 Cookie（\\\(cookies\.sites\.count\) 个域名）"\)/)
  assert.match(view, /\.alert\("清除 Cookie？", isPresented: clearing, presenting: clearTarget\) \{ target in\s*\n\s*Button\(clearButtonTitle\(target\), role: \.destructive\) \{ performClear\(target\) \}\s*\n\s*Button\("取消", role: \.cancel\) \{ clearTarget = nil \}/)
  assert.match(view, /case \.site: return "清除该域名的 Cookie"/)
  assert.match(view, /case \.all: return "清除全部 Cookie"/)
  assert.match(view, /清除后该站点可能会退出登录，需要重新登录/)
  assert.match(view, /清除后这些站点可能会退出登录，需要重新登录/)
  // 确认后真正调用系统删除并刷新列表
  assert.match(view, /private func performClear\(_ target: ClearTarget\) \{\s*\n\s*switch target \{\s*\n\s*case \.site\(let site\): cookies\.clear\(site\)\s*\n\s*case \.all: cookies\.clearAll\(\)/)
  const store = sliceBetween(view, 'final class LumoBrowserCookieStore', '// MARK: - 设置页')
  assert.match(store, /func clear\(_ site: LumoBrowserCookieSite\)/)
  assert.match(store, /let matched = records\.filter \{ \$0\.displayName == site\.domain \}/)
  assert.match(store, /func clearAll\(\)/)
  assert.match(store, /self\.status = "已清除「\\\(site\.domain\)」的 Cookie，该站点可能需要重新登录。"/)
  assert.match(store, /self\.status = "已清除全部 Cookie，相关站点可能需要重新登录。"/)
  assert.equal(count(store, 'self.refresh()'), 2)
  // 清除后只重载真正用到该域名的当前页；AI 操作中不打断
  assert.match(store, /guard !bus\.isAIDriving, let host = bus\.webView\.url\?\.host, !host\.isEmpty else \{ return \}/)
  assert.match(store, /private func reloadIfShowing\(domains: \[String\]\?\)/)
  assert.match(store, /bus\.reload\(\)/)
  assert.match(pure, /h == d \|\| h\.hasSuffix\("\." \+ d\)/)
})

test('入口接入：内置浏览器页地址栏右侧有设置齿轮，直接进入 LumoBrowserSettings', () => {
  assert.match(browserView, /NavigationLink \{\s*\n\s*LumoBrowserSettings\(\)\s*\n\s*\} label: \{\s*\n\s*Image\(systemName: "gearshape"\)\.font\(\.title3\)\s*\n\s*\}/)
  assert.match(browserView, /\.accessibilityLabel\("浏览器设置"\)/)
})
