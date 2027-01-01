import Foundation
import Combine
import UIKit
import CoreText

struct LumoBoardTask: Identifiable, Codable, Equatable, Sendable {
    struct Question: Identifiable, Codable, Equatable, Sendable {
        var id = UUID()
        var label = ""
        var answer = ""
        var required = true
    }

    static let limit = 120
    var id = UUID()
    var title = ""
    var result = ""
    var progress = 0
    var questions: [Question] = []

    var missing: Int { questions.filter { $0.required && Self.trim($0.answer).isEmpty }.count }
    var done: Bool { progress == 100 }
    var status: String {
        if missing > 0 { return "待补充 \(missing) 项" }
        return done ? "已完成" : (progress == 0 ? "待办" : "进行中 \(progress)%")
    }

    static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var key: String { title.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }

    /// 只在导入、读盘、提交时检查；疑似凭据整条拒绝，不打日志，也不把原文带进报错。
    var issue: String? {
        if Self.trim(title).isEmpty || title.utf8.count > 600 { return "标题不能为空，最多 600 字节。" }
        if result.utf8.count > 2400 { return "结果最多 2400 字节。" }
        if !(0...100).contains(progress) || questions.count > 8 || Set(questions.map(\.id)).count != questions.count {
            return "请检查进度和问题数量。"
        }
        for q in questions {
            if Self.trim(q.label).isEmpty || q.label.utf8.count > 150 || q.answer.utf8.count > 900 {
                return "请给每个问题命名。问题最多 150 字节，回答最多 900 字节。"
            }
        }
        let fields = [title, result] + questions.flatMap { [$0.label, $0.answer] }
        let text = fields.joined(separator: "\n")
        let hints = ["密码", "口令", "密钥", "私钥", "令牌", "验证码", "授权码", "private key", "api key", "bearer "]
        if LumoWorkGuard.isPrivate(text) || hints.contains(where: { text.localizedCaseInsensitiveContains($0) })
            || TerminalTrace.redact(text) != text || TerminalTrace.clean(text) != text {
            return "请移除疑似凭据或控制字符后再保存。"
        }
        if done && missing > 0 { return "必填项未填完，请补齐，或先取消完成再暂存。" }
        return nil
    }

    var prompt: String {
        var lines = ["请继续这项任务：\(title)", "状态：\(status)"]
        for q in questions where !Self.trim(q.answer).isEmpty { lines.append("\(q.label)：\(q.answer)") }
        if !Self.trim(result).isEmpty { lines.append("已记录的结果：\(result)") }
        lines.append("请说明结果与剩余步骤，不要修改 work/Notes.md。")
        return lines.joined(separator: "\n")
    }
}

struct LumoBoardFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct LumoBoardImport: Sendable {
    var tasks: [LumoBoardTask] = []
    var skipped = 0

    /// 不枚举工作区。拒绝过大或非 UTF-8 文件，不把截断的半行当成任务。
    static func preview(existing: [LumoBoardTask]) throws -> LumoBoardImport {
        guard let url = ToolPath(LumoWorkPlan.notesPath).url,
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LumoBoardFailure("找不到可读的 work/Notes.md。")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let cap = LumoWorkLimits.maxNotesBytes
        let data = try file.read(upToCount: cap + 1) ?? Data()
        guard data.count <= cap, let raw = String(data: data, encoding: .utf8) else {
            throw LumoBoardFailure("仅支持不超过 256 KB 的 UTF-8 笔记。")
        }
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var result = LumoBoardImport()
        var keys = Set(existing.map(\.key))
        for line in LumoWorkPlan.items(in: text, limit: 300) {
            let item = LumoBoardTask(title: line.text)
            guard item.issue == nil, keys.insert(item.key).inserted else { result.skipped += 1; continue }
            result.tasks.append(item)
        }
        return result
    }
}

private enum LumoBoardFile {
    static let maxBytes = 2 * 1024 * 1024

    static func url(create: Bool) throws -> URL {
        let fm = FileManager.default
        let root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: create)
        var dir = root.appendingPathComponent("LumoTaskBoard", isDirectory: true)
        if create {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.complete])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try dir.setResourceValues(values)
        }
        return dir.appendingPathComponent("tasks-v1.json")
    }

    static func load() throws -> [LumoBoardTask] {
        let file: FileHandle
        do { file = try FileHandle(forReadingFrom: url(create: false)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
        defer { try? file.close() }
        guard let data = try file.read(upToCount: maxBytes + 1), data.count <= maxBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let tasks = try JSONDecoder().decode([LumoBoardTask].self, from: data)
        guard tasks.count <= LumoBoardTask.limit, Set(tasks.map(\.id)).count == tasks.count,
              Set(tasks.map(\.key)).count == tasks.count, tasks.allSatisfy({ $0.issue == nil }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return tasks
    }

    static func write(_ tasks: [LumoBoardTask]) throws {
        let data = try JSONEncoder().encode(tasks)
        guard data.count <= maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try data.write(to: url(create: true), options: [.atomic, .completeFileProtection])
    }
}

/// 多个入口共用同一份队列。保存中拒绝交错修改；落盘失败时不更新列表。
@MainActor
final class LumoTaskBoard: ObservableObject {
    static let shared = LumoTaskBoard()
    static let limit = LumoBoardTask.limit
    @Published private(set) var tasks: [LumoBoardTask] = []
    @Published private(set) var ready = false
    @Published private(set) var loadFailed = false
    @Published private(set) var busy = false
    private init() {}

    func load() async {
        guard !busy, !ready else { return }
        busy = true
        defer { busy = false }
        await LumoBoardPDF.shared.sweep()
        do {
            tasks = try await Task.detached(priority: .userInitiated) { try LumoBoardFile.load() }.value
            ready = true
            loadFailed = false
        } catch { loadFailed = true }
    }

    /// 新建和导入用追加；编辑或删除必须带上打开时的旧值，防止回写过期快照。
    func save(_ changes: [LumoBoardTask], replacing old: LumoBoardTask? = nil) async -> String? {
        guard ready, !busy else { return "队列正在读写，请稍后重试。" }
        var next = tasks
        if let old {
            guard let index = next.firstIndex(of: old) else { return "任务已变化，请返回后重新打开。" }
            next.replaceSubrange(index...index, with: changes)
        } else { next += changes }
        guard next.count <= Self.limit else { return "队列最多 \(Self.limit) 条，请减少选择或删除旧任务。" }
        guard Set(next.map(\.key)).count == next.count, Set(next.map(\.id)).count == next.count else {
            return "队列已有同名任务，请改名或重新预览。"
        }
        busy = true
        defer { busy = false }
        let snapshot = next
        do {
            try await Task.detached(priority: .userInitiated) {
                for item in changes {
                    if let issue = item.issue { throw LumoBoardFailure(issue) }
                }
                try LumoBoardFile.write(snapshot)
            }.value
            tasks = snapshot
            return nil
        } catch let failure as LumoBoardFailure { return failure.message }
        catch { return "保存失败，原队列未改动。请检查设备解锁状态和可用空间。" }
    }
}

/// 独立的临时目录只存本功能生成的 PDF。串行清理上次进程意外退出的残留。
actor LumoBoardPDF {
    static let shared = LumoBoardPDF()
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LumoBoardReports", isDirectory: true)
    private var swept = false

    func sweep() {
        guard !swept else { return }
        swept = true
        if let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "pdf" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
                remove(file)
            }
        }
    }

    func remove(_ file: URL) {
        guard file.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: file)
    }

    func make(_ tasks: [LumoBoardTask], results: Bool, image: UIImage?) throws -> URL {
        guard !tasks.isEmpty else { throw LumoBoardFailure("请先添加任务。") }
        sweep()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        let url = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("pdf")
        let data = try LumoBoardTable.render(tasks, results: results, image: image)
        try Task.checkCancellation()
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
}

/// 只排版标题、状态、经用户同意的结果和一张缩略图，不导出问题和回答。
private enum LumoBoardTable {
    static let page = CGRect(x: 0, y: 0, width: 595, height: 842)

    static func label(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 12) {
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
            .font: UIFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: UIColor.black
        ])
    }

    static func render(_ tasks: [LumoBoardTask], results: Bool, image: UIImage?) throws -> Data {
        var failed = false
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { pdf in
            var pageNumber = 0
            var y: CGFloat = 0
            let context = pdf.cgContext
            func line() {
                context.setFillColor(UIColor.lightGray.cgColor)
                context.fill(CGRect(x: 36, y: y, width: 523, height: 0.5))
            }
            func startPage(photo: Bool = false) {
                pdf.beginPage()
                pageNumber += 1
                label("Lumo · 任务结果报告", 36, 32, size: 20)
                label("已完成 \(tasks.filter(\.done).count) / \(tasks.count)", 414, 38)
                label("第 \(pageNumber) 页", 505, 806, size: 11)
                label(photo ? "附图 · 用户选择的截图" : (results ? "任务 / 结果" : "任务"), 36, 75)
                if !photo { label("状态", 447, 75) }
                y = 99
                line()
                y += 9
            }
            startPage()
            for (index, item) in tasks.enumerated() {
                var text = "\(index + 1). \(item.title)"
                if results && !item.result.isEmpty { text += "\n结果：\(item.result)" }
                let body = NSAttributedString(string: text, attributes: [
                    .font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.black
                ])
                let typesetter = CTTypesetterCreateWithAttributedString(body as CFAttributedString)
                var offset = 0
                while offset < body.length {
                    if Task.isCancelled || pageNumber > 180 { failed = true; return }
                    let newPage = y + 22 > 780
                    if newPage { startPage() }
                    if offset == 0 || newPage { label(item.status, 447, y) }
                    // CoreText 按 UTF-16 范围排版，保留中文、显式换行与组合字符。
                    let count = CTTypesetterSuggestLineBreak(typesetter, offset, 390)
                    guard count > 0 else { failed = true; return }
                    let row = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: count))
                    context.saveGState()
                    context.translateBy(x: 36, y: y + 14)
                    context.scaleBy(x: 1, y: -1)
                    context.textMatrix = .identity
                    context.textPosition = .zero
                    CTLineDraw(row, context)
                    context.restoreGState()
                    offset += count
                    y += 21
                }
                y += 5
                line()
                y += 9
            }
            if let image {
                startPage(photo: true)
                let size = image.size
                let scale = min(523 / size.width, 665 / size.height)
                let width = size.width * scale
                image.draw(in: CGRect(x: (page.width - width) / 2, y: y, width: width, height: size.height * scale))
            }
        }
        if failed || data.isEmpty { throw LumoBoardFailure("内容太长或排版失败，请精简结果后重试。") }
        return data
    }
}
