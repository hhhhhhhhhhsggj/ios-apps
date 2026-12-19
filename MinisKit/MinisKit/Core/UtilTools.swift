import Foundation
import CryptoKit

/// 日常高频工具：都是「模型自己算不好」或「需要持久化」的事
extension ToolRunner {

    static let utilSpecs: [ToolSpec] = [
        ToolSpec(name: "date_calc",
                 description: "日期推算。支持：今天加/减天数、两个日期差几天、某个日期是星期几。模型自己算日期经常错，这类问题一律用这个。",
                 parameters: [
                    "days": ["type": "integer", "description": "往后加几天，负数表示往前"],
                    "from": ["type": "string", "description": "起始日期 yyyy-MM-dd，默认今天"],
                    "target": ["type": "string", "description": "目标日期 yyyy-MM-dd，给了就算两个日期差"]
                 ],
                 required: []),

        ToolSpec(name: "currency",
                 description: "汇率换算，实时数据。比如 100 美元是多少人民币。",
                 parameters: [
                    "amount": ["type": "number", "description": "金额，默认 1"],
                    "from": ["type": "string", "description": "源货币代码，如 USD/CNY/EUR/JPY"],
                    "to": ["type": "string", "description": "目标货币代码"]
                 ],
                 required: ["from", "to"]),

        ToolSpec(name: "todo_add",
                 description: "往待办清单加一条。用户说「提醒我做某事」「记一下要干嘛」时用。",
                 parameters: [
                    "text": ["type": "string", "description": "要做的事"],
                    "due": ["type": "string", "description": "截止日期 yyyy-MM-dd，可选"]
                 ],
                 required: ["text"]),

        ToolSpec(name: "todo_list",
                 description: "看待办清单。默认只看未完成的。",
                 parameters: ["all": ["type": "boolean", "description": "true 表示包含已完成的"]],
                 required: []),

        ToolSpec(name: "todo_done",
                 description: "把待办标记成完成，可按序号或关键词。",
                 parameters: ["target": ["type": "string", "description": "序号（如 1）或关键词"]],
                 required: ["target"]),

        ToolSpec(name: "memo_save",
                 description: "快速记事，说完就存。用于记下号码、地址、想法这类零散信息。",
                 parameters: [
                    "text": ["type": "string"],
                    "tag": ["type": "string", "description": "分类标签，可选，如 工作/生活/账号"]
                 ],
                 required: ["text"]),

        ToolSpec(name: "memo_find",
                 description: "翻记事本，按关键词或标签搜。",
                 parameters: ["query": ["type": "string", "description": "关键词，留空看最近全部"]],
                 required: []),

        ToolSpec(name: "password_gen",
                 description: "生成随机密码。注册账号、改密码时用。",
                 parameters: [
                    "length": ["type": "integer", "description": "长度，默认 16"],
                    "symbols": ["type": "boolean", "description": "是否包含符号，默认 true"],
                    "count": ["type": "integer", "description": "生成几个，默认 1"]
                 ],
                 required: []),

        ToolSpec(name: "split_bill",
                 description: "AA 分账。算每人应付多少、谁该给谁转多少。",
                 parameters: [
                    "total": ["type": "number", "description": "总金额"],
                    "people": ["type": "integer", "description": "人数，默认 2"],
                    "tip_percent": ["type": "number", "description": "小费/服务费百分比，可选"]
                 ],
                 required: ["total"]),

        ToolSpec(name: "countdown",
                 description: "倒数日。算距离某个重要日子还有多少天，或者已经过去多少天。",
                 parameters: ["date": ["type": "string", "description": "目标日期 yyyy-MM-dd"],
                              "label": ["type": "string", "description": "事件名，可选"]],
                 required: ["date"]),

        ToolSpec(name: "unit_convert",
                 description: "单位换算：长度、重量、温度、存储、时间。比如 100 km 转英里、华氏度转摄氏度。",
                 parameters: ["value": ["type": "number"],
                              "from": ["type": "string", "description": "如 km/kg/c/mb/h"],
                              "to": ["type": "string"]],
                 required: ["value", "from", "to"]),

        ToolSpec(name: "text_stats",
                 description: "统计文本：字符数、行数、词数、中文字数。写东西时看篇幅用。",
                 parameters: ["text": ["type": "string"]],
                 required: ["text"]),

        ToolSpec(name: "json_tool",
                 description: "JSON 处理：format 美化 / minify 压缩 / get 按点路径取值（如 a.b.0.c）。模型手写 JSON 容易出错，处理 JSON 一律用它。",
                 parameters: ["action": ["type": "string", "description": "format | minify | get"],
                              "json": ["type": "string", "description": "JSON 文本"],
                              "path": ["type": "string", "description": "action=get 时的路径，点号分隔"]],
                 required: ["action", "json"]),

        ToolSpec(name: "base64_tool",
                 description: "Base64 编码或解码（UTF-8 文本）。",
                 parameters: ["action": ["type": "string", "description": "encode | decode"],
                              "text": ["type": "string"]],
                 required: ["action", "text"]),

        ToolSpec(name: "regex_find",
                 description: "正则匹配提取文本。返回所有匹配项（含分组），适合从日志/网页/文本里批量抽字段。",
                 parameters: ["pattern": ["type": "string", "description": "正则表达式"],
                              "text": ["type": "string", "description": "被搜索文本"],
                              "group": ["type": "integer", "description": "取第几个分组，默认 0（整个匹配）"],
                              "limit": ["type": "integer", "description": "最多返回几条，默认 50"]],
                 required: ["pattern", "text"]),

        ToolSpec(name: "diff_text",
                 description: "比较两段文本的行级差异（新增 / 删除）。改文件前预检、总结改动都用它。",
                 parameters: ["a": ["type": "string", "description": "旧文本"],
                              "b": ["type": "string", "description": "新文本"]],
                 required: ["a", "b"]),

        ToolSpec(name: "download_file",
                 description: "把网络文件下载到工作区（work/ 或指定路径），返回大小和保存位置。下载图片、压缩包、数据文件时用。",
                 parameters: ["url": ["type": "string"],
                              "path": ["type": "string", "description": "保存路径，默认按 URL 文件名存到 work/"]],
                 required: ["url"]),

        ToolSpec(name: "hash_text",
                 description: "计算文本的 MD5 / SHA256 摘要，校验文件内容、生成短 ID 用。",
                 parameters: ["text": ["type": "string"],
                              "algo": ["type": "string", "description": "md5 或 sha256，默认 sha256"]],
                 required: ["text"]),

        ToolSpec(name: "timestamp_tool",
                 description: "Unix 时间戳与日期互转。action=now 取当前；from 把时间戳转日期；to 把日期转时间戳。",
                 parameters: ["action": ["type": "string", "description": "now | from | to"],
                              "value": ["type": "string", "description": "时间戳（秒/毫秒）或日期 yyyy-MM-dd HH:mm"]],
                 required: ["action"])
    ]

    // MARK: 分发

    func runUtil(_ name: String, _ args: [String: Any]) async -> String? {
        switch name {

        case "json_tool":   return jsonTool(args)
        case "base64_tool": return base64Tool(args)
        case "regex_find":  return regexFind(args)
        case "diff_text":   return diffText(args)
        case "download_file": return await downloadFile(args)
        case "hash_text":   return hashText(args)
        case "timestamp_tool": return timestampTool(args)
        case "date_calc":       return dateCalc(args)
        case "currency":        return await currency(args)
        case "todo_add":        return todoAdd(args)
        case "todo_list":       return todoList(args)
        case "todo_done":       return todoDone(args)
        case "memo_save":       return memoSave(args)
        case "memo_find":       return memoFind(args)
        case "password_gen":    return passwordGen(args)
        case "split_bill":      return splitBill(args)
        case "countdown":       return countdown(args)
        case "unit_convert":
            let v = (args["value"] as? Double) ?? Double(args["value"] as? Int ?? 0)
            return convert(v,
                           from: (args["from"] as? String ?? "").lowercased(),
                           to: (args["to"] as? String ?? "").lowercased())
        case "text_stats":
            let t = args["text"] as? String ?? ""
            let cjk = t.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
            return """
            字符数：\(t.count)
            行数：\(t.components(separatedBy: "\n").count)
            词数：\(t.split { $0 == " " || $0 == "\n" || $0 == "\t" }.count)
            中文字数：\(cjk)
            """
        default:
            return nil
        }
    }

    // MARK: 日期

    private static let ymd: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone.current
        return f
    }()

    private static let ymdCN: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy年M月d日 EEEE"
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone.current
        return f
    }()

    private func dateCalc(_ args: [String: Any]) -> String {
        let cal = Calendar.current
        let base = (args["from"] as? String).flatMap { Self.ymd.date(from: $0) } ?? Date()

        if let targetRaw = args["target"] as? String,
           let target = Self.ymd.date(from: targetRaw) {
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: base),
                                          to: cal.startOfDay(for: target)).day ?? 0
            let dir = days > 0 ? "还有 \(days) 天" : (days < 0 ? "已经过去 \(-days) 天" : "就是今天")
            return "\(Self.ymdCN.string(from: target))，\(dir)"
        }

        let add = args["days"] as? Int ?? 0
        let result = cal.date(byAdding: .day, value: add, to: base) ?? base
        let weeks = ["日", "一", "二", "三", "四", "五", "六"]
        let w = cal.component(.weekday, from: result) - 1
        return "\(Self.ymd.string(from: base)) \(add >= 0 ? "+" : "")\(add) 天 = "
            + "\(Self.ymd.string(from: result))（星期\(weeks[w])）"
    }

    // MARK: 倒数日

    private func countdown(_ args: [String: Any]) -> String {
        guard let raw = args["date"] as? String,
              let target = Self.ymd.date(from: raw) else {
            return "error: 日期格式要是 yyyy-MM-dd"
        }
        let cal = Calendar.current
        let days = cal.dateComponents([.day],
                                      from: cal.startOfDay(for: Date()),
                                      to: cal.startOfDay(for: target)).day ?? 0
        let label = (args["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "这一天"
        if days == 0 { return "\(label)就是今天" }
        if days > 0 { return "距离\(label)还有 \(days) 天（\(Self.ymd.string(from: target))）" }
        return "\(label)已经过去 \(-days) 天（\(Self.ymd.string(from: target))）"
    }

    // MARK: 汇率

    private func currency(_ args: [String: Any]) async -> String {
        let from = (args["from"] as? String ?? "").uppercased()
        let to = (args["to"] as? String ?? "").uppercased()
        let amount = (args["amount"] as? Double) ?? Double(args["amount"] as? Int ?? 1)
        guard !from.isEmpty, !to.isEmpty else { return "error: 需要 from 和 to" }
        if from == to { return "\(amount) \(from) = \(amount) \(to)" }

        let urlStr = "https://api.frankfurter.app/latest?amount=\(amount)&from=\(from)&to=\(to)"
        guard let u = URL(string: urlStr) else { return "error: 地址无效" }
        var req = URLRequest(url: u)
        req.timeoutInterval = 15

        guard let (d, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let rates = obj["rates"] as? [String: Any],
              let v = rates[to] as? Double else {
            return "error: 汇率服务不可用（只支持常见货币，如 USD/CNY/EUR/JPY/GBP/KRW）"
        }
        let date = obj["date"] as? String ?? ""
        return String(format: "%.2f %@ = %.2f %@（%@）", amount, from, v, to, date)
    }

    // MARK: 待办

    private struct Todo: Codable, Identifiable {
        var id = UUID()
        var text: String
        var due: String?
        var done = false
        var at = Date()
    }

    private var todoURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("todos.json")
    }

    private func loadTodos() -> [Todo] {
        guard let d = try? Data(contentsOf: todoURL),
              let v = try? JSONDecoder().decode([Todo].self, from: d) else { return [] }
        return v
    }

    private func saveTodos(_ list: [Todo]) {
        if let d = try? JSONEncoder().encode(list) {
            try? d.write(to: todoURL, options: .atomic)
        }
    }

    private func todoAdd(_ args: [String: Any]) -> String {
        let text = (args["text"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return "error: 缺少 text" }
        var list = loadTodos()
        list.append(Todo(text: text, due: args["due"] as? String))
        saveTodos(list)
        let pending = list.filter { !$0.done }.count
        return "已加入待办：\(text)（现在共 \(pending) 条未完成）"
    }

    private func todoList(_ args: [String: Any]) -> String {
        let all = args["all"] as? Bool ?? false
        let list = loadTodos()
        let shown = all ? list : list.filter { !$0.done }
        guard !shown.isEmpty else { return all ? "清单是空的" : "没有未完成的待办" }

        var out: [String] = []
        for (i, t) in shown.enumerated() {
            let mark = t.done ? "✓" : "○"
            var line = "\(i + 1). \(mark) \(t.text)"
            if let due = t.due, !due.isEmpty { line += "（截止 \(due)）" }
            out.append(line)
        }
        let doneCount = list.filter { $0.done }.count
        out.append("")
        out.append("未完成 \(list.count - doneCount) 条，已完成 \(doneCount) 条")
        return out.joined(separator: "\n")
    }

    private func todoDone(_ args: [String: Any]) -> String {
        let target = (args["target"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return "error: 需要序号或关键词" }
        var list = loadTodos()

        var idx: Int?
        if let n = Int(target), n >= 1, n <= list.count {
            idx = n - 1
        } else if let i = list.firstIndex(where: {
            !$0.done && $0.text.localizedCaseInsensitiveContains(target)
        }) {
            idx = i
        }

        guard let i = idx else { return "没找到这一条" }
        list[i].done = true
        saveTodos(list)
        return "已完成：\(list[i].text)"
    }

    // MARK: 记事

    private struct Memo: Codable, Identifiable {
        var id = UUID()
        var text: String
        var tag: String?
        var at = Date()
    }

    private var memoURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("memos.json")
    }

    private func loadMemos() -> [Memo] {
        guard let d = try? Data(contentsOf: memoURL),
              let v = try? JSONDecoder().decode([Memo].self, from: d) else { return [] }
        return v
    }

    private func memoSave(_ args: [String: Any]) -> String {
        let text = (args["text"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return "error: 缺少 text" }
        var list = loadMemos()
        list.insert(Memo(text: text, tag: args["tag"] as? String), at: 0)
        if let d = try? JSONEncoder().encode(list) {
            try? d.write(to: memoURL, options: .atomic)
        }
        return "已记下（共 \(list.count) 条）"
    }

    private func memoFind(_ args: [String: Any]) -> String {
        let q = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        var list = loadMemos()
        guard !list.isEmpty else { return "记事本还是空的" }

        if !q.isEmpty {
            list = list.filter {
                $0.text.localizedCaseInsensitiveContains(q)
                || ($0.tag ?? "").localizedCaseInsensitiveContains(q)
            }
        }
        guard !list.isEmpty else { return "没找到包含「\(q)」的记录" }

        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return list.prefix(20).map { m in
            var line = "[\(f.string(from: m.at))] \(m.text)"
            if let tag = m.tag, !tag.isEmpty { line = "[\(tag)] " + line }
            return line
        }.joined(separator: "\n")
    }

    // MARK: 密码

    private func passwordGen(_ args: [String: Any]) -> String {
        let len = min(max(args["length"] as? Int ?? 16, 6), 64)
        let useSymbols = args["symbols"] as? Bool ?? true
        let count = min(max(args["count"] as? Int ?? 1, 1), 10)

        var pool = "abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        if useSymbols { pool += "!@#$%^&*-_=+?" }

        var out: [String] = []
        for _ in 0..<count {
            let pw = String((0..<len).compactMap { _ in pool.randomElement() })
            out.append(pw)
        }
        return out.joined(separator: "\n")
    }

    // MARK: 分账

    private func splitBill(_ args: [String: Any]) -> String {
        let total = (args["total"] as? Double) ?? Double(args["total"] as? Int ?? 0)
        guard total > 0 else { return "error: 总金额要大于 0" }
        let people = max(args["people"] as? Int ?? 2, 1)
        let tip = (args["tip_percent"] as? Double) ?? 0

        let final = total * (1 + tip / 100)
        let each = final / Double(people)
        var out = [
            "总计 \(String(format: "%.2f", final))（含 \(String(format: "%.0f", tip))% 服务费）",
            "\(people) 人每人 \(String(format: "%.2f", each))"
        ]
        let rounded = (each * 100).rounded() / 100
        let diff = final - rounded * Double(people)
        if abs(diff) > 0.005 {
            out.append("按 \(String(format: "%.2f", rounded)) 收，差额 \(String(format: "%.2f", diff))")
        }
        return out.joined(separator: "\n")
    }

    // MARK: 单位换算

    private func convert(_ v: Double, from: String, to: String) -> String {
        if ["c", "f", "k"].contains(from), ["c", "f", "k"].contains(to) {
            let c: Double
            switch from {
            case "f": c = (v - 32) * 5 / 9
            case "k": c = v - 273.15
            default:  c = v
            }
            let out: Double
            switch to {
            case "f": out = c * 9 / 5 + 32
            case "k": out = c + 273.15
            default:  out = c
            }
            return String(format: "%.2f %@ = %.2f %@", v, from.uppercased(), out, to.uppercased())
        }

        let table: [String: Double] = [
            "mm": 0.001, "cm": 0.01, "m": 1, "km": 1000,
            "in": 0.0254, "ft": 0.3048, "yd": 0.9144, "mi": 1609.344,
            "mg": 0.000001, "g": 0.001, "kg": 1, "t": 1000,
            "oz": 0.0283495, "lb": 0.453592,
            "kb": 1024, "mb": 1048576, "gb": 1073741824, "tb": 1099511627776,
            "s": 1, "min": 60, "h": 3600, "d": 86400
        ]
        guard let a = table[from], let b = table[to] else {
            return "error: 不认识的单位 \(from) 或 \(to)"
        }
        return String(format: "%.4g %@ = %.4g %@", v, from, v * a / b, to)
    }


    // MARK: 新增工具

    private func jsonTool(_ args: [String: Any]) -> String {
        let action = (args["action"] as? String ?? "format").lowercased()
        let raw = args["json"] as? String ?? ""
        guard let d = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) else {
            return "error: JSON 解析失败"
        }
        if action == "minify" {
            guard let out = try? JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed]),
                  let str = String(data: out, encoding: .utf8) else { return "error: 序列化失败" }
            return str
        }
        if action == "get" {
            let path = args["path"] as? String ?? ""
            var cur: Any = obj
            for key in path.split(separator: ".").map(String.init) {
                if let arr = cur as? [Any], let i = Int(key), i < arr.count { cur = arr[i] }
                else if let dict = cur as? [String: Any], let v = dict[key] { cur = v }
                else { return "error: 路径 \(path) 不存在" }
            }
            if let s = cur as? String { return s }
            if let d2 = try? JSONSerialization.data(withJSONObject: cur, options: [.fragmentsAllowed, .prettyPrinted]),
               let str = String(data: d2, encoding: .utf8) { return str }
            return "\(cur)"
        }
        guard let out = try? JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed, .prettyPrinted]),
              let str = String(data: out, encoding: .utf8) else { return "error: 序列化失败" }
        return str
    }

    private func base64Tool(_ args: [String: Any]) -> String {
        let action = (args["action"] as? String ?? "encode").lowercased()
        let text = args["text"] as? String ?? ""
        if action == "encode" {
            return Data(text.utf8).base64EncodedString()
        }
        guard let d = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
              let s = String(data: d, encoding: .utf8) else { return "error: Base64 解码失败" }
        return s
    }

    private func regexFind(_ args: [String: Any]) -> String {
        let pattern = args["pattern"] as? String ?? ""
        let text = args["text"] as? String ?? ""
        let group = args["group"] as? Int ?? 0
        let limit = max(1, min(500, args["limit"] as? Int ?? 50))
        guard let re = try? NSRegularExpression(pattern: pattern) else { return "error: 正则不合法" }
        let ns = text as NSString
        let ms = re.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(limit)
        if ms.isEmpty { return "（没有匹配）" }
        var out: [String] = []
        for m in ms {
            if group < m.numberOfRanges, let r = Range(m.range(at: group), in: text) {
                out.append(String(text[r]))
            }
        }
        return out.joined(separator: "\n")
    }

    private func diffText(_ args: [String: Any]) -> String {
        let a = (args["a"] as? String ?? "").components(separatedBy: "\n")
        let b = (args["b"] as? String ?? "").components(separatedBy: "\n")
        if a == b { return "两份文本相同" }
        guard a.count + b.count <= 5000 else { return "error: 请分段比较，每次合计最多 5000 行" }
        let changes = b.difference(from: a)
        var out: [String] = []
        for change in changes.prefix(200) {
            switch change {
            case .remove(let n, let line, _): out.append("- \(n + 1) │ \(line)")
            case .insert(let n, let line, _): out.append("+ \(n + 1) │ \(line)")
            }
        }
        if changes.count > 200 { out.append("共 \(changes.count) 处，仅显示前 200 处") }
        return out.joined(separator: "\n")
    }

    private func downloadFile(_ args: [String: Any]) async -> String {
        guard let raw = args["url"] as? String, let url = URL(string: raw),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let path = args["path"] as? String, ToolPath(path).writable else { return "error: 下载地址或保存位置无效" }
        do {
            let (tmp, resp) = try await URLSession.shared.download(from: url)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { return "error: HTTP \(code)" }
            let fm = FileManager.default
            guard let dest = resolve(path), !fm.fileExists(atPath: dest.path), ToolAccess.level >= ToolAccess.minimum("download_file", args) else { return "error: 文件已存在或没有写入权限" }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let count = try tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try fm.moveItem(at: tmp, to: dest)
            return "已下载 \(count) 字节 → \(path)"
        } catch { return "error: \(error.localizedDescription)" }
    }

    private func hashText(_ args: [String: Any]) -> String {
        let text = args["text"] as? String ?? ""
        let algo = (args["algo"] as? String ?? "sha256").lowercased()
        let d = Data(text.utf8)
        if algo == "md5" {
            return Insecure.MD5.hash(data: d).map { String(format: "%02x", $0) }.joined()
        }
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    private func timestampTool(_ args: [String: Any]) -> String {
        let action = (args["action"] as? String ?? "now").lowercased()
        let now = Date()
        if action == "now" {
            return "秒: \(Int(now.timeIntervalSince1970))\n毫秒: \(Int(now.timeIntervalSince1970 * 1000))"
        }
        let raw = args["value"] as? String ?? ""
        if action == "from" {
            var v = Double(raw) ?? 0
            if v > 1_000_000_000_000 { v /= 1000 }
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; f.locale = Locale(identifier: "zh_CN")
            return f.string(from: Date(timeIntervalSince1970: v))
        }
        let p = DateFormatter(); p.locale = Locale(identifier: "zh_CN")
        p.dateFormat = raw.count <= 10 ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        guard let d = p.date(from: raw) else { return "error: 日期格式应为 yyyy-MM-dd 或 yyyy-MM-dd HH:mm" }
        return "秒: \(Int(d.timeIntervalSince1970))"
    }
}
