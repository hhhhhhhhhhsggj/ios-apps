import SwiftUI
import WebKit
import Combine

// MARK: - 浏览器标识（UA）
//
// 仿老版 Minis 的浏览器设置：Mobile Safari / Desktop Safari / 自定义 UA。
// 只作用于 Lumo 内置浏览器的用户页面（BrowserBus.shared）；MCP 等外部 Agent 的隔离页保持系统默认。

enum LumoBrowserUAMode: String, CaseIterable, Identifiable {
    case mobile
    case desktop
    case custom

    /// 经典 iPhone Safari UA（与 WKWebView 默认 UA 的差别是带上 Version / Safari 标记）
    static let mobileSafariUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    /// 经典 macOS Safari UA
    static let desktopSafariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
    static let customLimit = 512

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mobile: return "Mobile Safari"
        case .desktop: return "Desktop Safari"
        case .custom: return "自定义 UA"
        }
    }

    var detail: String {
        switch self {
        case .mobile: return "iPhone 版 Safari 的 UA，网页按移动端排版"
        case .desktop: return "Mac 版 Safari 的 UA，配合自定义视口可看桌面版页面"
        case .custom: return "自己填写 UA 字符串；留空时退回系统默认"
        }
    }

    /// 自定义 UA 清洗：去掉控制字符（含换行）与首尾空白；为空或超过 512 字符返回 nil（= 用系统默认 UA）。
    static func customUserAgent(from raw: String) -> String? {
        let cleaned = raw.components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= customLimit else { return nil }
        return cleaned
    }

    /// 应写入 `WKWebView.customUserAgent` 的值；nil 表示恢复系统默认 UA。
    static func resolved(_ mode: LumoBrowserUAMode, custom: String) -> String? {
        switch mode {
        case .mobile: return mobileSafariUA
        case .desktop: return desktopSafariUA
        case .custom: return customUserAgent(from: custom)
        }
    }
}

// MARK: - 网页视口

enum LumoBrowserViewportMode: String, CaseIterable, Identifiable {
    case device
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .device: return "默认（跟随窗口）"
        case .custom: return "自定义宽高"
        }
    }
}

enum LumoBrowserViewport {
    /// 宽高可填范围（CSS px）；高度 0 表示不限制。
    static let range = 200...4096
    static let defaultWidth = 980
    static let defaultHeight = 0

    static func clampWidth(_ value: Int) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    static func clampHeight(_ value: Int) -> Int {
        guard value > 0 else { return 0 }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// 视口完全由注入页面的脚本实现，不改 WKWebView 的 frame：
    /// · 宽度：改写 `<meta name="viewport">` 的 width，页面按 W 个 CSS px 排版，WebKit 再整体缩放适配窗口；
    /// · 高度：Safari 不认 viewport 的 height（非标准项），改用根元素 min-height 固定最小布局高度；
    /// · 单页应用常在加载后改写 viewport，所以注入后 300ms / 1200ms 再对齐两次。
    static func script(width: Int, height: Int) -> String {
        let w = clampWidth(width)
        let h = clampHeight(height)
        return """
        (function () {
          var W = \(w), H = \(h);
          function apply() {
            var head = document.head || document.documentElement;
            if (!head) { return; }
            var metas = head.querySelectorAll('meta[name="viewport"]');
            var meta = metas.length > 0 ? metas[0] : null;
            if (!meta) {
              meta = document.createElement('meta');
              meta.setAttribute('name', 'viewport');
              head.appendChild(meta);
            }
            for (var i = 1; i < metas.length; i++) { metas[i].remove(); }
            var content = 'width=' + W;
            if (meta.getAttribute('content') !== content) { meta.setAttribute('content', content); }
            var root = document.documentElement;
            if (root && root.style) {
              root.style.setProperty('min-width', W + 'px');
              if (H > 0) { root.style.setProperty('min-height', H + 'px'); }
              else { root.style.removeProperty('min-height'); }
            }
          }
          apply();
          setTimeout(apply, 300);
          setTimeout(apply, 1200);
        })();
        """
    }
}

// MARK: - Cookie 元数据
//
// 只使用系统给的元数据接口 WKWebsiteDataStore.dataRecords / fetchDataRecords（WKWebsiteDataRecord 只有
// displayName 与 dataTypes），以及按记录 / 全量的删除接口。全程不读取、不保存、不打印任何 Cookie 名称、值或凭据。

/// 一个域名的 Cookie 记录：只有域名与条数。
struct LumoBrowserCookieSite: Identifiable, Equatable {
    let domain: String
    let count: Int
    var id: String { domain }
}

/// Cookie 元数据的纯函数（不接触 Cookie 内容）。
enum LumoBrowserCookies {
    /// 只查 Cookie 类型；其它站点数据不读也不动。
    static let types: Set<String> = [WKWebsiteDataTypeCookies]

    /// 系统按域名聚合记录：只问 Cookie 类型时每个域名一条。
    /// 因此条数取记录里命中的 Cookie 数据类型数（至少 1）；系统不向 App 暴露每个域名下有多少个 Cookie。
    static func sites(from records: [WKWebsiteDataRecord]) -> [LumoBrowserCookieSite] {
        records.compactMap { record in
            let domain = record.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !domain.isEmpty, record.dataTypes.contains(WKWebsiteDataTypeCookies) else { return nil }
            let count = max(record.dataTypes.intersection(types).count, 1)
            return LumoBrowserCookieSite(domain: domain, count: count)
        }
        .sorted { $0.domain.localizedCaseInsensitiveCompare($1.domain) == .orderedAscending }
    }

    /// 按域名搜索（忽略大小写与首尾空白）。
    static func filter(_ sites: [LumoBrowserCookieSite], query: String) -> [LumoBrowserCookieSite] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return sites }
        return sites.filter { $0.domain.lowercased().contains(q) }
    }

    static func total(_ sites: [LumoBrowserCookieSite]) -> Int {
        sites.reduce(0) { $0 + $1.count }
    }

    /// 页面 host 是否落在被清除的域名里（含子域，忽略前导点与大小写）。
    static func matches(host: String, domains: [String]) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !h.isEmpty else { return false }
        return domains.contains { raw in
            let d = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return !d.isEmpty && (h == d || h.hasSuffix("." + d))
        }
    }
}


// MARK: - 偏好存储
//
// 存 UserDefaults，改完防抖 400ms 后实际下推到 BrowserBus.shared 的页面；
// 启动时由 BrowserBus.init 调 applyStored(to:) 读取同一份偏好，所以重启后 UA 与视口仍然生效。

@MainActor
final class LumoBrowserPrefs: ObservableObject {
    static let shared = LumoBrowserPrefs()

    enum Keys {
        static let uaMode = "pref.browser.uaMode"
        static let uaCustom = "pref.browser.uaCustom"
        static let viewportMode = "pref.browser.viewportMode"
        static let viewportWidth = "pref.browser.viewportWidth"
        static let viewportHeight = "pref.browser.viewportHeight"
    }

    private let d = UserDefaults.standard
    private var applyTask: Task<Void, Never>?

    /// 默认 Mobile Safari（与老版 Minis 一致）
    @Published var uaMode: LumoBrowserUAMode {
        didSet { d.set(uaMode.rawValue, forKey: Keys.uaMode); scheduleApply() }
    }
    @Published var uaCustom: String {
        didSet { d.set(uaCustom, forKey: Keys.uaCustom); scheduleApply() }
    }
    @Published var viewportMode: LumoBrowserViewportMode {
        didSet { d.set(viewportMode.rawValue, forKey: Keys.viewportMode); scheduleApply() }
    }
    @Published var viewportWidth: Int {
        didSet { d.set(viewportWidth, forKey: Keys.viewportWidth); scheduleApply() }
    }
    @Published var viewportHeight: Int {
        didSet { d.set(viewportHeight, forKey: Keys.viewportHeight); scheduleApply() }
    }

    init() {
        let defaults = UserDefaults.standard
        uaMode = LumoBrowserUAMode(rawValue: defaults.string(forKey: Keys.uaMode) ?? "") ?? .mobile
        uaCustom = defaults.string(forKey: Keys.uaCustom) ?? ""
        viewportMode = LumoBrowserViewportMode(rawValue: defaults.string(forKey: Keys.viewportMode) ?? "") ?? .device
        viewportWidth = defaults.object(forKey: Keys.viewportWidth) as? Int ?? LumoBrowserViewport.defaultWidth
        viewportHeight = defaults.object(forKey: Keys.viewportHeight) as? Int ?? LumoBrowserViewport.defaultHeight
    }

    /// 当前应写入内置浏览器的 UA；nil = 系统默认 WKWebView UA。
    var userAgent: String? {
        LumoBrowserUAMode.resolved(uaMode, custom: uaCustom)
    }

    /// 当前应注入的视口脚本；nil = 不注入（默认跟随窗口）。
    var viewportScript: String? {
        guard viewportMode == .custom else { return nil }
        return LumoBrowserViewport.script(width: viewportWidth, height: viewportHeight)
    }

    /// 自定义 UA 的可用性提示；nil 表示当前输入可用（或不在自定义模式）。
    var customUAHint: String? {
        guard uaMode == .custom else { return nil }
        let trimmed = uaCustom.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "留空时使用系统默认的 WKWebView UA。" }
        if LumoBrowserUAMode.customUserAgent(from: uaCustom) == nil {
            return "UA 超过 \(LumoBrowserUAMode.customLimit) 个字符或只含控制字符，当前退回系统默认 UA。"
        }
        return nil
    }

    /// 输入防抖：自定义 UA / 宽高是逐字输入的，等停手 400ms 再下推，避免每敲一个字就重载页面。
    private func scheduleApply() {
        applyTask?.cancel()
        applyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled else { return }
            self.applyNow()
        }
    }

    /// 把当前 UA 与视口实际套用到 BrowserBus.shared 的用户页面（隔离实例不受影响）。
    func applyNow() {
        BrowserBus.shared.applyAppearance(userAgent: userAgent, viewportScript: viewportScript)
    }

    /// 启动时把已保存的偏好套用到给定浏览器（BrowserBus.shared 在 init 末尾调用，页面还没开始加载）。
    static func applyStored(to bus: BrowserBus) {
        let defaults = UserDefaults.standard
        let mode = LumoBrowserUAMode(rawValue: defaults.string(forKey: Keys.uaMode) ?? "") ?? .mobile
        let ua = LumoBrowserUAMode.resolved(mode, custom: defaults.string(forKey: Keys.uaCustom) ?? "")
        let viewportMode = LumoBrowserViewportMode(rawValue: defaults.string(forKey: Keys.viewportMode) ?? "") ?? .device
        var script: String?
        if viewportMode == .custom {
            let w = defaults.object(forKey: Keys.viewportWidth) as? Int ?? LumoBrowserViewport.defaultWidth
            let h = defaults.object(forKey: Keys.viewportHeight) as? Int ?? LumoBrowserViewport.defaultHeight
            script = LumoBrowserViewport.script(width: w, height: h)
        }
        bus.applyAppearance(userAgent: ua, viewportScript: script, reload: false)
    }
}

// MARK: - Cookie 数据仓（只读元数据 + 确认后删除）

@MainActor
final class LumoBrowserCookieStore: ObservableObject {
    static let shared = LumoBrowserCookieStore()

    @Published private(set) var sites: [LumoBrowserCookieSite] = []
    @Published private(set) var loading = false
    @Published private(set) var status: String?

    /// 只操作内置浏览器用户页面（BrowserBus.shared）的数据仓。
    /// MCP 隔离页在 BrowserBus.init 里用 .nonPersistent() 自己的数据仓，不会出现在这里，也不会被清除。
    private let store: WKWebsiteDataStore
    /// 系统返回的记录对象（只有域名与数据类型），留在内存里供按域名删除使用。
    private var records: [WKWebsiteDataRecord] = []

    init(store: WKWebsiteDataStore? = nil) {
        self.store = store ?? BrowserBus.shared.webView.configuration.websiteDataStore
    }

    /// 重新读取域名列表。只请求 Cookie 类型的元数据，不读取任何 Cookie 名称、值与凭据。
    func refresh() {
        loading = true
        let types = LumoBrowserCookies.types
        store.fetchDataRecords(ofTypes: types) { [weak self] records in
            Task { @MainActor in
                guard let self else { return }
                self.records = records
                self.sites = LumoBrowserCookies.sites(from: records)
                self.loading = false
            }
        }
    }

    /// 清除一个域名的 Cookie：调用系统按记录删除的接口，只删 Cookie 类型，其它站点数据保留。
    func clear(_ site: LumoBrowserCookieSite) {
        let matched = records.filter { $0.displayName == site.domain }
        guard !matched.isEmpty else { refresh(); return }
        let types = LumoBrowserCookies.types
        store.removeData(ofTypes: types, for: matched) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.status = "已清除「\(site.domain)」的 Cookie，该站点可能需要重新登录。"
                self.reloadIfShowing(domains: [site.domain])
                self.refresh()
            }
        }
    }

    /// 清除全部域名的 Cookie：只删除 Cookie 类型（modifiedSince 取最远的过去 = 全量），其它站点数据保留。
    func clearAll() {
        let types = LumoBrowserCookies.types
        store.removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.status = "已清除全部 Cookie，相关站点可能需要重新登录。"
                self.reloadIfShowing(domains: nil)
                self.refresh()
            }
        }
    }

    /// 清除后让当前页面立即反映结果：只重载用到被清域名的页面（全部清除时重载当前页）。
    /// AI 正在操作页面时不打断它。
    private func reloadIfShowing(domains: [String]?) {
        let bus = BrowserBus.shared
        guard !bus.isAIDriving, let host = bus.webView.url?.host, !host.isEmpty else { return }
        if let domains, !LumoBrowserCookies.matches(host: host, domains: domains) { return }
        bus.reload()
    }
}


// MARK: - 设置页

/// 浏览器设置：外观（UA）/ 网页视口 / Cookie 与站点数据。
/// 入口由侧栏与设置页接入。界面只用系统原生 Form + Section：主字用系统主色、说明用次要灰色，
/// 不套紫色渐变主题，也不额外叠卡片。
@MainActor
struct LumoBrowserSettings: View {
    @ObservedObject private var prefs = LumoBrowserPrefs.shared
    @ObservedObject private var cookies = LumoBrowserCookieStore.shared

    @State private var query = ""
    @State private var clearTarget: ClearTarget?

    /// 待确认的清除目标：单个域名或全部。
    private enum ClearTarget {
        case site(LumoBrowserCookieSite)
        case all
    }

    var body: some View {
        Form {
            uaSection
            viewportSection
            cookieSection
        }
        .navigationTitle("浏览器设置")
        .navigationBarTitleDisplayMode(.inline)
        .task { cookies.refresh() }
        .scrollDismissesKeyboard(.interactively)
        .alert("清除 Cookie？", isPresented: clearing, presenting: clearTarget) { target in
            Button(clearButtonTitle(target), role: .destructive) { performClear(target) }
            Button("取消", role: .cancel) { clearTarget = nil }
        } message: { target in
            Text(clearMessage(target))
        }
    }

    // MARK: 浏览器标识

    private var uaSection: some View {
        Section {
            Picker("浏览器标识", selection: $prefs.uaMode) {
                ForEach(LumoBrowserUAMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()

            if prefs.uaMode == .custom {
                TextField("自定义 UA 字符串", text: $prefs.uaCustom, axis: .vertical)
                    .lineLimit(1...4)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.footnote, design: .monospaced))
                    .onSubmit { prefs.applyNow() }
                if let hint = prefs.customUAHint {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(prefs.uaMode.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("浏览器标识（UA）")
        } footer: {
            Text("只影响 Lumo 内置浏览器的用户页面。UA 改动后当前页面会自动重载一次；MCP 等外部 Agent 的隔离页面仍使用系统默认 UA。")
        }
    }

    // MARK: 网页视口

    private var viewportSection: some View {
        Section {
            Picker("网页视口", selection: $prefs.viewportMode) {
                ForEach(LumoBrowserViewportMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()

            if prefs.viewportMode == .custom {
                LabeledContent("宽度") {
                    TextField("宽", value: $prefs.viewportWidth, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(minWidth: 72)
                }
                LabeledContent("高度") {
                    TextField("高", value: $prefs.viewportHeight, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(minWidth: 72)
                }
                Text(viewportSummary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("网页视口")
        } footer: {
            Text("默认跟随浏览器窗口。自定义宽度会把页面 viewport 设为该宽度，桌面版页面按此宽度排版并整体缩小显示；Safari 不支持 viewport 的高度，所以高度只作为最小布局高度（min-height），不会改变浏览器窗口本身的大小。改动立即作用于当前页面，并用于之后每次加载。")
        }
    }

    private var viewportSummary: String {
        let w = LumoBrowserViewport.clampWidth(prefs.viewportWidth)
        let h = LumoBrowserViewport.clampHeight(prefs.viewportHeight)
        let r = LumoBrowserViewport.range
        let height = h > 0 ? "\(h)" : "不限制"
        return "实际生效：宽 \(w) × 高 \(height) CSS px（可填 \(r.lowerBound)–\(r.upperBound)，高度填 0 表示不限制）"
    }

    // MARK: Cookie 与站点数据

    private var cookieSection: some View {
        Section {
            searchRow
            if !cookies.sites.isEmpty {
                Text(cookieSummary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let status = cookies.status {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            cookieRows
            clearAllButton
        } header: {
            Text("Cookie 与站点数据")
        } footer: {
            Text("只显示域名与记录数：系统（WKWebsiteDataStore）只给按域名的元数据，不提供 Cookie 名称、值或单个域名下的 Cookie 条数，本页也不会读取、显示或输出任何 Cookie 内容与凭据。清除只删除 Cookie 类型，本地存储等其它数据保留；相关站点可能需要重新登录。MCP 隔离页使用独立的非持久化数据仓，不在此列表，也不受清除影响。")
        }
    }

    private var searchRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("按域名搜索", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
            Button {
                cookies.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("重新读取 Cookie 域名")
        }
    }

    @ViewBuilder
    private var cookieRows: some View {
        if cookies.loading && cookies.sites.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在读取站点数据…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if filtered.isEmpty {
            Text(emptyText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            ForEach(filtered) { site in
                cookieRow(site)
            }
        }
    }

    private func cookieRow(_ site: LumoBrowserCookieSite) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(site.domain)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(site.count) 条记录")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("清除") { clearTarget = .site(site) }
                .font(.subheadline)
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
                .accessibilityLabel("清除 \(site.domain) 的 Cookie")
        }
    }

    private var clearAllButton: some View {
        Button(role: .destructive) {
            clearTarget = .all
        } label: {
            Text(cookies.sites.isEmpty ? "清除全部 Cookie" : "清除全部 Cookie（\(cookies.sites.count) 个域名）")
        }
        .disabled(cookies.sites.isEmpty)
    }

    // MARK: 搜索与确认

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filtered: [LumoBrowserCookieSite] {
        LumoBrowserCookies.filter(cookies.sites, query: query)
    }

    private var cookieSummary: String {
        let all = cookies.sites
        if trimmedQuery.isEmpty {
            return "共 \(all.count) 个域名 · \(LumoBrowserCookies.total(all)) 条 Cookie 记录"
        }
        return "匹配 \(filtered.count) / \(all.count) 个域名 · \(LumoBrowserCookies.total(filtered)) 条 Cookie 记录"
    }

    private var emptyText: String {
        if trimmedQuery.isEmpty {
            return "内置浏览器还没有 Cookie 记录。"
        }
        return "没有匹配「\(trimmedQuery)」的域名。"
    }

    private var clearing: Binding<Bool> {
        Binding(get: { clearTarget != nil }, set: { newValue in
            if !newValue { clearTarget = nil }
        })
    }

    private func clearButtonTitle(_ target: ClearTarget) -> String {
        switch target {
        case .site: return "清除该域名的 Cookie"
        case .all: return "清除全部 Cookie"
        }
    }

    private func clearMessage(_ target: ClearTarget) -> String {
        switch target {
        case .site(let site):
            return "将删除「\(site.domain)」的 \(site.count) 条 Cookie 记录。清除后该站点可能会退出登录，需要重新登录；本地存储等其它网站数据不受影响。"
        case .all:
            return "将删除内置浏览器里全部 \(cookies.sites.count) 个域名的 Cookie。清除后这些站点可能会退出登录，需要重新登录；本地存储等其它网站数据不受影响。"
        }
    }

    private func performClear(_ target: ClearTarget) {
        switch target {
        case .site(let site): cookies.clear(site)
        case .all: cookies.clearAll()
        }
        clearTarget = nil
    }
}
