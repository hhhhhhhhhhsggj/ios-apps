import Foundation

/// Lumo 的联网检索后端。
///
/// 设计目标：
/// 1. 只走**公开的结构化接口**（RSS / JSON API），不解析任何搜索结果的 HTML 页面结构，
///    因此搜索引擎改版不会让检索静默失效。
/// 2. 多源并发：通用网页（Bing RSS）、新闻（Google News RSS）、百科（中文/英文维基）、
///    实体摘要（DuckDuckGo Instant Answer）、技术社区（Hacker News、Stack Overflow）。
///    任何单一后端失败都不影响其它后端的结果。
/// 3. 失败与"无结果"严格区分：
///    - 后端请求/解析失败 → 记为 failed，并在输出里用 ❌ 明确列出原因；
///    - 后端正常响应但 0 条 → 记为 ok(0)，不会把失败伪装成"没有搜到结果"；
///    - 全部后端都失败时，返回值以 `error:` 开头，而不是"没有结果"。
/// 4. 不需要任何 API key，不读取本机文件、不接触用户数据。
/// 5. 每条结果都标注来源；末尾给出可直接交给 `web_read` 的网址，供进一步阅读。
enum SearchBackend {

    // MARK: - 结果模型

    struct Item {
        let title: String
        let url: String
        let snippet: String
        let source: String
    }

    enum Outcome {
        case ok([Item])
        /// 携带失败原因（网络错误 / HTTP 状态 / 解析失败），不会被当成"无结果"
        case failed(String)
    }

    private struct Source: Sendable {
        let id: String
        let label: String
        let cap: Int
        let run: @Sendable (_ query: String, _ cap: Int) async -> Outcome
    }

    // MARK: - 公共入口

    /// 联网检索。返回可直接交给模型的文本（标题 / 链接 / 摘要 + 来源标注 + web_read 回退网址）。
    static func search(_ query: String, limit: Int) async -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return "error: 缺少 query" }
        let n = max(1, min(limit, 10))

        let sources: [Source] = [
            Source(id: "bing", label: "Bing 网页(RSS)", cap: n) { query, c in await bingWeb(query, c) },
            Source(id: "gnews", label: "Google 新闻(RSS)", cap: min(n, 4)) { query, c in await googleNews(query, c) },
            Source(id: "wzh", label: "中文维基百科", cap: min(n, 3)) { query, c in await wikipedia(query, c, lang: "zh") },
            Source(id: "wen", label: "英文维基百科", cap: min(n, 3)) { query, c in await wikipedia(query, c, lang: "en") },
            Source(id: "ddg", label: "DuckDuckGo 摘要", cap: min(n, 3)) { query, c in await duckDuckGo(query, c) },
            Source(id: "hn", label: "Hacker News", cap: min(n, 3)) { query, c in await hackerNews(query, c) },
            Source(id: "so", label: "Stack Overflow", cap: min(n, 3)) { query, c in await stackOverflow(query, c) }
        ]

        // 并发拉取，结果按 sources 的固定顺序回填，输出稳定可预期
        let outcomes: [Outcome] = await withTaskGroup(of: (Int, Outcome).self) { group in
            for (i, s) in sources.enumerated() {
                let run = s.run
                let cap = s.cap
                group.addTask { (i, await run(q, cap)) }
            }
            var buf = [Outcome?](repeating: nil, count: sources.count)
            for await (i, o) in group { buf[i] = o }
            return buf.map { $0 ?? .failed("未执行") }
        }

        // 汇总状态
        var okLines: [String] = []
        var zeroLines: [String] = []
        var failLines: [String] = []
        var sections: [String] = []
        var okCount = 0
        var totalItems = 0
        var seen = Set<String>()

        for (i, s) in sources.enumerated() {
            switch outcomes[i] {
            case .failed(let reason):
                failLines.append("❌ \(s.label)：\(reason)")
            case .ok(let items):
                okCount += 1
                if items.isEmpty {
                    zeroLines.append(s.label)
                    continue
                }
                okLines.append("\(s.label) \(items.count) 条")
                var lines: [String] = ["【\(s.label)】\(items.count) 条"]
                var shown = 0
                for it in items {
                    if shown >= s.cap { break }
                    let key = normalize(it.url)
                    if key.isEmpty || seen.contains(key) { continue }
                    seen.insert(key)
                    shown += 1
                    totalItems += 1
                    lines.append("\(shown). \(clip(it.title, 110))")
                    lines.append("   \(it.url)")
                    if !it.snippet.isEmpty {
                        lines.append("   \(clip(it.snippet, 170))")
                    }
                }
                if shown > 0 { sections.append(lines.joined(separator: "\n")) }
            }
        }

        let fallback = fallbackURLs(q)
        let statusOK = okLines.isEmpty ? "（无）" : okLines.joined(separator: " · ")
        let statusZero = zeroLines.isEmpty ? "" : "\n⚪️ 正常响应但 0 条（不是失败）：\(zeroLines.joined(separator: "、"))"
        let statusFail = failLines.isEmpty ? "" : "\n" + failLines.joined(separator: "\n")

        // 情况一：所有后端都失败 —— 必须报错，不能伪装成"没有结果"
        if okCount == 0 {
            return """
            error: 搜索后端全部失败（共 \(sources.count) 个），没有任何后端成功响应，这不代表"没有结果"
            \(failLines.joined(separator: "\n"))
            可改用 web_read 直接读这些地址，或稍后重试：
            \(fallback)
            """
        }

        // 情况二：后端正常，但确实 0 条
        if totalItems == 0 {
            return """
            没有找到与「\(q)」匹配的条目，但后端本身是正常的 —— 已成功响应的后端：\(statusOK)\(statusZero)\(statusFail)
            可改用 web_read 直接读这些搜索页/条目页：
            \(fallback)
            """
        }

        // 情况三：有结果（可能伴随部分后端失败 / 个别后端 0 条）
        var out: [String] = []
        out.append("搜索「\(q)」· 多源结构化检索（RSS/JSON API，不解析搜索页 HTML）")
        out.append("✅ 有结果的后端：\(statusOK)（共 \(totalItems) 条）")
        if !statusZero.isEmpty { out.append(statusZero.trimmingCharacters(in: .newlines)) }
        if !statusFail.isEmpty { out.append("以下后端本次不可用（不代表没有结果）：\n" + failLines.joined(separator: "\n")) }
        out.append("")
        out.append(sections.joined(separator: "\n\n"))
        out.append("")
        out.append("—— 补充阅读：上面每条都是真实链接，可用 web_read 读正文；也可直接读这些网址：\n" + fallback)
        return out.joined(separator: "\n")
    }

    /// 给 web_read 的直接网址提示
    private static func fallbackURLs(_ q: String) -> String {
        let e = encode(q)
        return [
            "· 必应搜索页：https://cn.bing.com/search?q=\(e)",
            "· 中文维基搜索：https://zh.wikipedia.org/w/index.php?search=\(e)",
            "· 英文维基搜索：https://en.wikipedia.org/w/index.php?search=\(e)",
            "· 百度百科：https://baike.baidu.com/search/word?word=\(e)",
            "· DuckDuckGo：https://html.duckduckgo.com/html/?q=\(e)"
        ].joined(separator: "\n")
    }

    // MARK: - 通用网页：Bing RSS

    /// Bing 的 RSS 输出（`format=rss`）。注意：不带 `count` 参数时部分查询会返回 0 条，必须带上。
    private static func bingWeb(_ q: String, _ cap: Int) async -> Outcome {
        let e = encode(q)
        let count = max(cap, 10)
        let urls = [
            "https://www.bing.com/search?format=rss&count=\(count)&q=\(e)",
            "https://cn.bing.com/search?format=rss&count=\(count)&q=\(e)",
            "https://www.bing.com/search?format=rss&count=\(count)&mkt=zh-CN&q=\(e)"
        ]
        var reasons: [String] = []
        var emptySuccess = false
        for (i, s) in urls.enumerated() {
            guard let u = URL(string: s) else { continue }
            do {
                let data = try await get(u)
                guard let feed = parseRSS(data), feed.isFeed else {
                    reasons.append("第 \(i + 1) 个地址返回的不是 RSS（可能被重定向到验证页）")
                    continue
                }
                let items = feed.items.compactMap { raw -> Item? in
                    let title = clean(raw.title)
                    let link = raw.link.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty, link.hasPrefix("http") else { return nil }
                    return Item(title: title, url: link, snippet: clean(raw.description), source: "bing")
                }
                if items.isEmpty {
                    // RSS 合法但 0 条：记录后换下一个地址再确认一次
                    emptySuccess = true
                    reasons.append("第 \(i + 1) 个地址返回了合法 RSS 但 0 条")
                    continue
                }
                return .ok(items)
            } catch {
                reasons.append((error as? FetchError)?.reason ?? error.localizedDescription)
            }
        }
        if emptySuccess && reasons.allSatisfy({ $0.contains("0 条") }) {
            return .ok([])
        }
        return .failed(reasons.isEmpty ? "没有可用地址" : reasons.joined(separator: "；"))
    }

    // MARK: - 新闻：Google News RSS

    private static func googleNews(_ q: String, _ cap: Int) async -> Outcome {
        let e = encode(q)
        let zh = "https://news.google.com/rss/search?q=\(e)&hl=zh-CN&gl=CN&ceid=CN:zh-Hans"
        let en = "https://news.google.com/rss/search?q=\(e)&hl=en-US&gl=US&ceid=US:en"
        let urls = containsCJK(q) ? [zh, en] : [en, zh]
        var reasons: [String] = []
        var sawEmpty = false
        for (i, s) in urls.enumerated() {
            guard let u = URL(string: s) else { continue }
            do {
                let data = try await get(u)
                guard let feed = parseRSS(data), feed.isFeed else {
                    reasons.append("第 \(i + 1) 个源返回的不是 RSS")
                    continue
                }
                let items = feed.items.compactMap { raw -> Item? in
                    var title = clean(raw.title)
                    let link = raw.link.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty, link.hasPrefix("http") else { return nil }
                    let outlet = clean(raw.source)
                    // Google News 标题形如「… - 媒体名」，去掉后缀避免与出处重复
                    if !outlet.isEmpty, title.hasSuffix(" - " + outlet) {
                        title = String(title.dropLast(outlet.count + 3))
                    }
                    var meta: [String] = []
                    if !outlet.isEmpty { meta.append(outlet) }
                    if let d = parsePubDate(raw.pubDate) { meta.append(d) }
                    return Item(title: title, url: link, snippet: meta.joined(separator: " · "), source: "gnews")
                }
                if items.isEmpty { sawEmpty = true; continue }
                return .ok(items)
            } catch {
                reasons.append((error as? FetchError)?.reason ?? error.localizedDescription)
            }
        }
        if sawEmpty { return .ok([]) }
        return .failed(reasons.isEmpty ? "没有可用地址" : reasons.joined(separator: "；"))
    }

    // MARK: - 百科：维基（REST 搜索 + action=query 兜底）

    private static func wikipedia(_ q: String, _ cap: Int, lang: String) async -> Outcome {
        let e = encode(q)
        var reasons: [String] = []

        // 首选：REST 搜索接口（结构化 JSON，带 description / excerpt）
        if let u = URL(string: "https://\(lang).wikipedia.org/w/rest.php/v1/search/page?q=\(e)&limit=\(cap)") {
            do {
                let data = try await get(u)
                guard let root = try? JSONSerialization.jsonObject(with: data),
                      let obj = root as? [String: Any],
                      let pages = obj["pages"] as? [[String: Any]] else {
                    reasons.append("REST 搜索返回结构异常")
                    return await wikipediaQuery(q, cap, lang: lang, extraReason: reasons)
                }
                let items = pages.compactMap { p -> Item? in
                    guard let key = p["key"] as? String, !key.isEmpty else { return nil }
                    let title = clean(p["title"] as? String ?? key)
                    var snippet = clean((p["excerpt"] as? String) ?? "")
                    if let d = p["description"] as? String, !d.isEmpty {
                        snippet = snippet.isEmpty ? clean(d) : clean(d) + " — " + snippet
                    }
                    return Item(title: title,
                                url: "https://\(lang).wikipedia.org/wiki/\(encodePath(key))",
                                snippet: snippet, source: "wiki")
                }
                return .ok(items)
            } catch {
                reasons.append((error as? FetchError)?.reason ?? error.localizedDescription)
            }
        }
        return await wikipediaQuery(q, cap, lang: lang, extraReason: reasons)
    }

    /// 兜底：MediaWiki action=query 搜索（另一个接口）
    private static func wikipediaQuery(_ q: String, _ cap: Int, lang: String,
                                       extraReason: [String]) async -> Outcome {
        let e = encode(q)
        var reasons = extraReason
        guard let u = URL(string: "https://\(lang).wikipedia.org/w/api.php?action=query&list=search&srsearch=\(e)&srlimit=\(cap)&format=json&utf8=1") else {
            return .failed("URL 构造失败")
        }
        do {
            let data = try await get(u)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let query = obj["query"] as? [String: Any],
                  let hits = query["search"] as? [[String: Any]] else {
                reasons.append("action=query 返回结构异常")
                return .failed(reasons.joined(separator: "；"))
            }
            let items = hits.compactMap { h -> Item? in
                guard let title = h["title"] as? String, !title.isEmpty else { return nil }
                let key = title.replacingOccurrences(of: " ", with: "_")
                return Item(title: clean(title),
                            url: "https://\(lang).wikipedia.org/wiki/\(encodePath(key))",
                            snippet: clean(h["snippet"] as? String ?? ""), source: "wiki")
            }
            return .ok(items)
        } catch {
            reasons.append((error as? FetchError)?.reason ?? error.localizedDescription)
            return .failed(reasons.joined(separator: "；"))
        }
    }

    // MARK: - 实体摘要：DuckDuckGo Instant Answer

    private static func duckDuckGo(_ q: String, _ cap: Int) async -> Outcome {
        guard let u = URL(string: "https://api.duckduckgo.com/?q=\(encode(q))&format=json&no_html=1&skip_disambig=1&t=miniskit") else {
            return .failed("URL 构造失败")
        }
        do {
            let data = try await get(u)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failed("返回的不是 JSON")
            }
            var items: [Item] = []
            let heading = clean(obj["Heading"] as? String ?? "")
            let abstract = clean(obj["AbstractText"] as? String ?? "")
            if let absURL = obj["AbstractURL"] as? String, absURL.hasPrefix("http"), !abstract.isEmpty || !heading.isEmpty {
                var snip = abstract
                if let src = obj["AbstractSource"] as? String, !src.isEmpty {
                    snip = snip.isEmpty ? "来自 \(src)" : "来自 \(src)：" + snip
                }
                items.append(Item(title: heading.isEmpty ? q : heading, url: absURL, snippet: snip, source: "ddg"))
            }
            if let results = obj["Results"] as? [[String: Any]] {
                for r in results {
                    guard let link = r["FirstURL"] as? String, link.hasPrefix("http") else { continue }
                    let text = clean(r["Text"] as? String ?? "")
                    items.append(Item(title: text, url: link, snippet: "", source: "ddg"))
                }
            }
            func walk(_ topics: [[String: Any]]) {
                for t in topics {
                    if let sub = t["Topics"] as? [[String: Any]] { walk(sub); continue }
                    guard let link = t["FirstURL"] as? String, link.hasPrefix("http"),
                          !link.contains("duckduckgo.com/c/") else { continue }
                    let text = clean(t["Text"] as? String ?? "")
                    guard !text.isEmpty else { continue }
                    items.append(Item(title: text, url: link, snippet: "", source: "ddg"))
                }
            }
            if let related = obj["RelatedTopics"] as? [[String: Any]] { walk(related) }
            var seen = Set<String>()
            let unique = items.filter { seen.insert(normalize($0.url)).inserted }
            return .ok(Array(unique.prefix(max(cap, 1) + 1)))
        } catch {
            return .failed((error as? FetchError)?.reason ?? error.localizedDescription)
        }
    }

    // MARK: - 技术社区：Hacker News (Algolia)

    private static func hackerNews(_ q: String, _ cap: Int) async -> Outcome {
        guard let u = URL(string: "https://hn.algolia.com/api/v1/search?query=\(encode(q))&tags=story&hitsPerPage=\(max(cap, 3))") else {
            return .failed("URL 构造失败")
        }
        do {
            let data = try await get(u)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let hits = obj["hits"] as? [[String: Any]] else {
                return .failed("返回结构异常（缺少 hits）")
            }
            let items = hits.compactMap { h -> Item? in
                let title = clean(h["title"] as? String ?? "")
                guard !title.isEmpty else { return nil }
                let oid = (h["objectID"] as? String) ?? ""
                let link = (h["url"] as? String) ?? (oid.isEmpty ? "" : "https://news.ycombinator.com/item?id=\(oid)")
                guard link.hasPrefix("http") else { return nil }
                var meta: [String] = []
                if let p = h["points"] as? Int { meta.append("\(p) 分") }
                if let c = h["num_comments"] as? Int { meta.append("\(c) 评论") }
                if let d = h["created_at"] as? String, d.count >= 10 { meta.append(String(d.prefix(10))) }
                return Item(title: title, url: link, snippet: meta.joined(separator: " · "), source: "hn")
            }
            return .ok(items)
        } catch {
            return .failed((error as? FetchError)?.reason ?? error.localizedDescription)
        }
    }

    // MARK: - 技术问答：Stack Overflow (StackExchange API)

    private static func stackOverflow(_ q: String, _ cap: Int) async -> Outcome {
        let url = "https://api.stackexchange.com/2.3/search/advanced?order=desc&sort=relevance&site=stackoverflow&pagesize=\(max(cap, 3))&q=\(encode(q))"
        guard let u = URL(string: url) else { return .failed("URL 构造失败") }
        do {
            let data = try await get(u)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failed("返回的不是 JSON")
            }
            if let errName = obj["error_name"] as? String {
                return .failed("API 报错 \(errName)：\(obj["error_message"] as? String ?? "")")
            }
            guard let hits = obj["items"] as? [[String: Any]] else {
                return .failed("返回结构异常（缺少 items）")
            }
            let items = hits.compactMap { h -> Item? in
                let title = clean(h["title"] as? String ?? "")
                guard let link = h["link"] as? String, link.hasPrefix("http"), !title.isEmpty else { return nil }
                var meta: [String] = []
                if let s = h["score"] as? Int { meta.append("得分 \(s)") }
                if let a = h["answer_count"] as? Int { meta.append("\(a) 个回答") }
                if let ok = h["is_answered"] as? Bool { meta.append(ok ? "已解决" : "未解决") }
                return Item(title: title, url: link, snippet: meta.joined(separator: " · "), source: "so")
            }
            return .ok(items)
        } catch {
            return .failed((error as? FetchError)?.reason ?? error.localizedDescription)
        }
    }

    // MARK: - HTTP

    private struct FetchError: Error { let reason: String }

    private static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private static func get(_ url: URL, timeout: TimeInterval = 20) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        req.setValue("application/json, application/rss+xml, application/xml, text/xml, */*", forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await LumoNetworkPolicy.session(scope:"web").data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                throw FetchError(reason: "HTTP \(code)")
            }
            guard !data.isEmpty else { throw FetchError(reason: "响应为空") }
            return data
        } catch let e as FetchError {
            throw e
        } catch let e as URLError {
            switch e.code {
            case .timedOut: throw FetchError(reason: "超时")
            case .notConnectedToInternet: throw FetchError(reason: "设备未联网")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                throw FetchError(reason: "域名无法解析/连接（可能网络受限）")
            case .networkConnectionLost: throw FetchError(reason: "连接中断")
            default: throw FetchError(reason: "网络错误 \(e.code.rawValue)：\(e.localizedDescription)")
            }
        } catch {
            throw FetchError(reason: error.localizedDescription)
        }
    }

    // MARK: - RSS 解析（XMLParser，不依赖页面 HTML 结构）

    private struct RawRSS {
        var title = ""
        var link = ""
        var description = ""
        var pubDate = ""
        var source = ""
    }

    private struct Feed {
        let isFeed: Bool
        let items: [RawRSS]
    }

    private final class RSSDelegate: NSObject, XMLParserDelegate {
        var isFeed = false
        var items: [RawRSS] = []
        private var cur: RawRSS?
        private var buf = ""
        private var inItem = false
        private var sawChannel = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let tag = name.lowercased()
            buf = ""
            switch tag {
            case "rss", "feed": isFeed = true
            case "channel": sawChannel = true
            case "item": inItem = true; cur = RawRSS()
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            buf += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if let s = String(data: CDATABlock, encoding: .utf8) { buf += s }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            let tag = name.lowercased()
            let text = buf
            buf = ""
            guard inItem, cur != nil else { return }
            switch tag {
            case "title": cur?.title = text
            case "link": cur?.link = text
            case "description": cur?.description = text
            case "pubdate": cur?.pubDate = text
            case "source": cur?.source = text
            case "item":
                if let c = cur { items.append(c) }
                cur = nil
                inItem = false
            default: break
            }
        }
    }

    /// 解析 RSS/Atom 文本；无法识别为 feed 时返回 nil 或 isFeed=false，调用方据此判定"后端失败"而非"无结果"
    private static func parseRSS(_ data: Data) -> Feed? {
        let delegate = RSSDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        let ok = parser.parse()
        if delegate.isFeed {
            if ok || !delegate.items.isEmpty { return Feed(isFeed: true, items: delegate.items) }
        }
        // XMLParser 失败（个别源会带畸形实体）时的轻量兜底：按 <item> 块提取
        if let text = String(data: data, encoding: .utf8), text.contains("<item") {
            let regexItems = matches(#"<item[\s\S]*?</item>"#, in: text)
            var items: [RawRSS] = []
            for block in regexItems {
                var r = RawRSS()
                r.title = first(#"<title[^>]*>([\s\S]*?)</title>"#, in: block)
                r.link = first(#"<link[^>]*>([\s\S]*?)</link>"#, in: block)
                r.description = first(#"<description[^>]*>([\s\S]*?)</description>"#, in: block)
                r.pubDate = first(#"<pubDate[^>]*>([\s\S]*?)</pubDate>"#, in: block)
                r.source = first(#"<source[^>]*>([\s\S]*?)</source>"#, in: block)
                items.append(r)
            }
            if !items.isEmpty || text.contains("<rss") || text.contains("<channel") {
                return Feed(isFeed: true, items: items)
            }
        }
        return nil
    }

    // MARK: - 文本工具

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    private static func first(_ pattern: String, in text: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return "" }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return "" }
        return ns.substring(with: m.range(at: 1))
    }

    /// 去标签 + 解实体 + 压缩空白（用于 RSS description / 维基 excerpt 等字段内的 HTML 片段）
    private static func clean(_ s: String) -> String {
        guard !s.isEmpty else { return "" }
        var t = s
        // RSS 里 description 可能被转义过一次
        if t.contains("&lt;") { t = decodeEntities(t) }
        t = t.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        t = decodeEntities(t)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(_ s: String) -> String {
        var t = s
        let map = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
                   "&#39;": "'", "&#x27;": "'", "&apos;": "'", "&hellip;": "…", "&mdash;": "—", "&ndash;": "–"]
        for (k, v) in map { t = t.replacingOccurrences(of: k, with: v) }
        // 数字实体 &#123; / &#x1F600;
        if t.contains("&#"), let re = try? NSRegularExpression(pattern: "&#(x?[0-9A-Fa-f]{1,6});") {
            let ns = t as NSString
            var out = ""
            var last = 0
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let body = ns.substring(with: m.range(at: 1))
                let scalarValue = body.hasPrefix("x") || body.hasPrefix("X")
                    ? UInt32(body.dropFirst(), radix: 16)
                    : UInt32(body)
                if let v = scalarValue, let sc = Unicode.Scalar(v) {
                    out.unicodeScalars.append(sc)
                } else {
                    out += ns.substring(with: m.range)
                }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            t = out
        }
        return t
    }

    private static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count <= n ? t : String(t.prefix(n)) + "…"
    }

    /// RFC 3986 查询值编码：只保留 unreserved 字符，空格 → %20，避免 & / + / # 破坏参数
    private static func encode(_ s: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// 路径段编码（维基条目名），保留 / 之外的常规字符
    private static func encodePath(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func containsCJK(_ s: String) -> Bool {
        for u in s.unicodeScalars {
            let v = u.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x3040...0x30FF).contains(v) {
                return true
            }
        }
        return false
    }

    private static func normalize(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for p in ["https://", "http://"] where s.hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        if s.hasPrefix("www.") { s = String(s.dropFirst(4)) }
        while s.hasSuffix("/") { s = String(s.dropLast()) }
        // 去掉常见追踪参数
        if let r = s.range(of: "?") { s = String(s[..<r.lowerBound]) }
        if let r = s.range(of: "#") { s = String(s[..<r.lowerBound]) }
        return s
    }

    private static func parsePubDate(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        guard let d = f.date(from: s) else { return nil }
        let out = DateFormatter()
        out.locale = Locale(identifier: "en_US_POSIX")
        out.dateFormat = "yyyy-MM-dd HH:mm"
        return out.string(from: d)
    }
}
