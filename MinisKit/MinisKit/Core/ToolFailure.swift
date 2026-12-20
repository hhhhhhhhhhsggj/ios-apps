import Foundation

/// 工具失败分类与重试策略。
///
/// 设计目标：
/// 1. 把失败分成可操作的类型（临时网络 / 超时 / 限流 / 权限 / 参数 / 无匹配 / 取消 / 其它），
///    每类都给出**明确建议**，避免模型对同一失败原样盲重试。
/// 2. 只有"临时性"的失败（网络中断、超时、限流）才允许自动重试，并且：
///    - 最多退避重试 `maxRetries` 次；
///    - 只对幂等、公开、只读的查询类工具重试（`retrySafeTools`），有副作用的工具一律不重试；
///    - 任务被取消（用户停止）时立即停止，不再等待。
/// 3. 原始报错文本永远原样保留在前，分类与建议追加在后，UI 与模型都能看到完整信息。
enum ToolFailure {

    // MARK: - 类型

    enum Kind: String, CaseIterable {
        case cancelled      // 用户取消 / 任务已取消
        case permission     // 权限档位不足、工具未启用
        case arguments      // 参数缺失、类型错误、格式不对、用法不对
        case rateLimited    // 429 / 限流 / 拒绝访问
        case network        // 临时网络中断、无法解析域名、设备未联网
        case timeout        // 等待超时、超过 N 秒没有返回
        case noMatch        // 查询本身成功，但没有匹配结果
        case other          // 未归类的失败

        /// 面向用户的中文标签（同时作为标注文本里的可解析标识）
        var label: String {
            switch self {
            case .cancelled:   return "已取消"
            case .permission:  return "权限不足"
            case .arguments:   return "参数问题"
            case .rateLimited: return "服务限流"
            case .network:     return "临时网络中断"
            case .timeout:     return "超时"
            case .noMatch:     return "没有匹配结果"
            case .other:       return "其它失败"
            }
        }

        /// 图标（SF Symbols），供收据视图使用
        var symbol: String {
            switch self {
            case .cancelled:   return "slash.circle"
            case .permission:  return "lock.circle"
            case .arguments:   return "exclamationmark.triangle"
            case .rateLimited: return "hourglass.circle"
            case .network:     return "wifi.exclamationmark"
            case .timeout:     return "clock.badge.exclamationmark"
            case .noMatch:     return "magnifyingglass.circle"
            case .other:       return "questionmark.circle"
            }
        }

        /// 是否属于"临时性、重试有可能成功"的失败
        var isTransient: Bool {
            self == .network || self == .timeout || self == .rateLimited
        }

        static func fromLabel(_ raw: String) -> Kind? {
            allCases.first { $0.label == raw }
        }
    }

    /// 解析结果，UI 与调用方共用。
    struct Info: Equatable {
        let kind: Kind
        let advice: String
        /// 已发生的退避重试次数（0 表示没有重试）
        let retries: Int
        /// 是否属于"只读查询类、允许自动重试"的工具
        let retrySafe: Bool

        var attempts: Int { retries + 1 }
    }

    // MARK: - 常量

    /// 自动退避重试的最大次数
    static let maxRetries = 2

    /// 幂等、公开、只读的查询类工具：失败（临时网络 / 超时 / 限流）时可以自动退避重试。
    static let retrySafeTools: Set<String> = [
        "web_search", "web_read", "web_to_markdown",
        "github_search", "github_file", "github_project",
        "weather", "currency", "deepseek_balance", "location",
        "dsh_web_list", "dsh_web_status"
    ]

    static let marker = "[失败分类] "
    static let adviceMarker = "[建议] "

    // MARK: - 判定

    static func canRetry(tool: String) -> Bool { retrySafeTools.contains(tool) }

    /// 某一类失败允许的自动重试上限：临时网络 / 限流最多 2 次，超时最多 1 次（避免长时间挂起），其它一律 0。
    static func retryLimit(for kind: Kind) -> Int {
        switch kind {
        case .network, .rateLimited: return maxRetries
        case .timeout: return 1
        default: return 0
        }
    }

    /// 输出是否可以视为失败（与收据视图的判定保持一致，并兼容已标注的结果）。
    static func looksFailed(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return false }
        if t.hasPrefix("⚠️") { return true }
        if t.prefix(10).lowercased().contains("error:") { return true }
        if t.contains(marker) { return true }
        // 查询本身成功、但确实一条都没有：按"没有匹配结果"处理（不重试，只给建议）
        if t.contains("没有找到与") && t.contains("后端本身是正常的") { return true }
        if t.contains("（无匹配记忆）") || t.contains("（无匹配）") { return true }
        return false
    }

    /// 细分失败类型。非失败文本返回 nil。
    static func kind(of text: String) -> Kind? {
        guard looksFailed(text) else { return nil }
        let s = text.lowercased()

        // 1. 取消：用户主动停止，任何情况下都不该重试
        if s.contains("已取消") || s.contains("cancelled") || s.contains("canceled") { return .cancelled }

        // 2. 权限 / 工具未启用
        if s.contains("权限") || s.contains("未授权") || s.contains("unauthorized")
            || s.contains("forbidden") || s.contains("未启用") { return .permission }

        // 3. 限流 / 服务端暂时拒绝
        if s.contains("限流") || s.contains("too many requests") || s.contains("rate limit")
            || s.contains("http 429") || s.contains("http 403") { return .rateLimited }

        // 4. 临时网络故障（先于超时：多源搜索"全部后端失败"时，明细里往往带"超时"字样）
        if s.contains("未联网") || s.contains("断网") || s.contains("离线") || s.contains("offline")
            || s.contains("网络错误") || s.contains("网络连接") || s.contains("网络受限")
            || s.contains("域名无法解析") || s.contains("无法解析") || s.contains("连接失败")
            || s.contains("无法连接") || s.contains("搜索后端全部失败") || s.contains("unable to")
            || s.contains("nsurl") || s.contains("not connected to the internet")
            || s.contains("http 500") || s.contains("http 502") || s.contains("http 503") || s.contains("http 504") {
            return .network
        }

        // 5. 超时（放在网络之后：报错里既有"超时"又有网络原因时按网络处理）
        if s.contains("超时") || s.contains("timed out") || s.contains("timeout")
            || s.contains("秒没有返回") || s.contains("已中断") { return .timeout }

        // 6. 无匹配：查询正常但确实没有结果
        if s.contains("无匹配") || s.contains("没有找到") || s.contains("找不到")
            || s.contains("未找到") || s.contains("不存在") || s.contains("没有搜到")
            || s.contains("无结果") || s.contains("0 条") || s.contains("没有匹配")
            || s.contains("not found") || s.contains("no match") || s.contains("空文件") {
            return .noMatch
        }

        // 7. 参数 / 用法问题
        let argHints = ["缺少", "必填", "参数", "无效", "用法", "usage", "格式", "请填写",
                        "请使用", "请用 ", "不支持", "必须", "需要", "不能为空", "只支持",
                        "不是完整 json", "重定向"]
        if argHints.contains(where: { s.contains($0) }) { return .arguments }

        return .other
    }

    // MARK: - 建议

    static func advice(for kind: Kind, tool: String, retries: Int, retrySafe: Bool) -> String {
        switch kind {
        case .cancelled:
            return "已按用户要求停止，不要自动重试；等待用户新的指示。"

        case .permission:
            return "当前权限档位不足或工具未启用。请在工具箱中切换权限，或改用不需要该权限的工具；重复调用同一工具只会得到同样的拒绝。"

        case .arguments:
            return "参数不合法。按报错修正参数（补齐必填项、检查类型与格式、确认路径在允许范围内）后再调用一次；不要原样重试。"

        case .rateLimited:
            return retries > 0
                ? "已退避重试 \(retries) 次仍被限流。停止重试：缩小请求量或改用其它来源，并告知用户稍后再试。"
                : (retrySafe
                    ? "服务端限流。已自动退避重试；若仍失败请稍后再试，不要连续重复请求。"
                    : "服务端限流。该工具不是公开只读查询，未自动重试；请减少请求量后由用户决定是否重来。")

        case .network:
            if retries > 0 {
                return "已退避重试 \(retries) 次仍失败，说明当前网络确实不可用。不要继续原样重试：改用本地已有信息作答，或告知用户恢复网络后再试。"
            }
            return retrySafe
                ? "临时性网络问题，可稍后重试一次。"
                : "该工具有副作用或不是公开只读查询，未自动重试。确认网络恢复后由用户决定是否重来，避免重复执行。"

        case .timeout:
            if retries > 0 {
                return "已退避重试 \(retries) 次仍超时。不要原样重复提交：缩小范围（更短的查询、更小的文件、更少的行数）或换用其它工具。"
            }
            return retrySafe
                ? "等待超时，已自动重试。若持续超时请缩小范围再试。"
                : "该工具耗时超出上限且不可自动重试。缩小输入范围后由用户决定是否重来。"

        case .noMatch:
            return "请求本身是成功的，只是没有匹配结果。换关键词、放宽或收窄范围，或直接说明没有找到；不要重复相同的查询。"

        case .other:
            return "未归类的失败。先阅读原始报错再决定下一步；不要原样重复调用。"
        }
    }

    // MARK: - 退避

    /// 第 attempt 次重试前的等待秒数（attempt 从 1 开始）。
    static func backoff(attempt: Int, kind: Kind) -> Double {
        let step = max(1, attempt)
        let base: Double
        switch kind {
        case .rateLimited: base = 1.5
        case .timeout:     base = 0.6
        default:           base = 0.8
        }
        return min(base * pow(2.0, Double(step - 1)), 6.0)
    }

    // MARK: - 标注

    /// 在原始输出后面追加分类与建议。原始文本一个字符都不改，重复调用不会重复追加。
    static func decorate(_ text: String, kind: Kind, tool: String, retries: Int, retrySafe: Bool) -> String {
        if text.contains(marker) { return text }
        let head: String
        if retries > 0 {
            head = "\(kind.label)｜只读查询已退避重试 \(retries) 次仍失败（共 \(retries + 1) 次尝试），已停止重试"
        } else if kind.isTransient && !retrySafe {
            head = "\(kind.label)｜该工具不是幂等的公开只读查询，未自动重试"
        } else if kind.isTransient {
            head = "\(kind.label)｜未重试"
        } else {
            head = "\(kind.label)｜不自动重试"
        }
        let body = advice(for: kind, tool: tool, retries: retries, retrySafe: retrySafe)
        return text + "\n\n" + marker + head + "\n" + adviceMarker + body
    }

    // MARK: - 解析（供 UI 展示）

    /// 从最终消息文本里还原分类信息；不是失败则返回 nil。
    static func info(for text: String, tool: String) -> Info? {
        let safe = canRetry(tool: tool)
        if let range = text.range(of: marker) {
            let rest = text[range.upperBound...]
            let head = String(rest.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            let label = head.components(separatedBy: "｜").first ?? head
            let raw = String(text[..<range.lowerBound])
            let resolved: Kind = Kind.fromLabel(label.trimmingCharacters(in: .whitespaces)) ?? ToolFailure.kind(of: raw) ?? .other
            var body = ""
            if let ar = text.range(of: adviceMarker) {
                body = String(text[ar.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let retries = parseRetries(head)
            return Info(kind: resolved,
                        advice: body.isEmpty ? advice(for: resolved, tool: tool, retries: retries, retrySafe: safe) : body,
                        retries: retries, retrySafe: safe)
        }
        guard let k = kind(of: text) else { return nil }
        return Info(kind: k, advice: advice(for: k, tool: tool, retries: 0, retrySafe: safe), retries: 0, retrySafe: safe)
    }

    /// 从 "…已退避重试 2 次…" / "…重试 1 次后…" 里取出重试次数
    private static func parseRetries(_ head: String) -> Int {
        guard let r = head.range(of: "退避重试 ") ?? head.range(of: "重试 ") else { return 0 }
        let digits = head[r.upperBound...].prefix { $0.isNumber }
        return Int(digits) ?? 0
    }
}
