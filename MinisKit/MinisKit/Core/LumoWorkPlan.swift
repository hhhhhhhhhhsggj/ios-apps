import Foundation
import UIKit
import AppIntents

// MARK: - Floe 式工作区任务产物中心（只读 work/）
//
// 约定：
// 1. 扫描直接复用已有的 WorkspaceFiles.scan（已经跳过隐藏文件与符号链接），
//    这里只补上「限深度、限数量、跳过疑似凭据」三条，路径一律经真实的 ToolPath 复核。
// 2. 本文件只读文件：不写 work/Notes.md、不建目录、不删文件，也不调用任何发送接口。
// 3. 耗时的枚举与读取都在后台线程跑（视图里用 Task.detached 调用 LumoWorkReader.load）。

enum LumoWorkLimits {
    /// 允许的最深目录层数：work/a/b/c.md 记为 3 层
    static let maxDepth = 3
    /// 产物列表最多展示的条数
    static let maxFiles = 240
    /// 传给 WorkspaceFiles.scan 的硬上限，避免超大工作区一直扫
    static let maxScan = 800
    /// work/Notes.md 最多读取的字节数
    static let maxNotesBytes = 256 * 1024
}

// MARK: - 产物类型（按类型过滤用）

enum LumoWorkKind: String, CaseIterable, Identifiable {
    case image, document, web, data, code, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .image: return "图片"
        case .document: return "文档"
        case .web: return "网页"
        case .data: return "数据"
        case .code: return "代码"
        case .other: return "其他"
        }
    }

    static func of(_ name: String) -> LumoWorkKind {
        switch (name as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "heic", "webp", "gif", "bmp", "ico", "svg": return .image
        case "pdf", "md", "markdown", "txt", "rtf", "doc", "docx", "xls", "xlsx",
             "ppt", "pptx", "pages", "numbers", "key": return .document
        case "html", "htm", "css", "js", "mjs", "ts", "tsx", "jsx": return .web
        case "json", "csv", "tsv", "xml", "yaml", "yml", "sql", "log": return .data
        case "swift", "py", "sh", "c", "h", "cpp", "java", "rb", "go", "rs", "kt": return .code
        default: return .other
        }
    }
}

// MARK: - 疑似凭据（只做排除，不读取内容）

enum LumoWorkGuard {
    static let privateExts: Set<String> = [
        "pem", "key", "p12", "pfx", "cer", "crt", "der", "mobileprovision",
        "provisionprofile", "keystore", "jks", "asc", "gpg", "env", "mobileconfig"
    ]
    static let privateWords: [String] = [
        "token", "secret", "credential", "password", "passwd", "apikey",
        "api_key", "api-key", "cookie", "keychain", "privatekey", "private_key", "id_rsa"
    ]

    static func isPrivate(_ name: String) -> Bool {
        let lower = name.lowercased()
        if privateExts.contains((name as NSString).pathExtension.lowercased()) { return true }
        return privateWords.contains { lower.contains($0) }
    }
}

// MARK: - 产物与计划条目

struct LumoWorkArtifact: Identifiable, Hashable {
    let rel: String
    let name: String
    let size: Int
    let modified: Date
    let kind: LumoWorkKind

    var id: String { rel }

    /// 交给 QuickLook / 分享前再走一次真实的 ToolPath：越界与符号链接都会拿到 nil
    var url: URL? { ToolPath("work/" + rel).url }
}

struct LumoWorkPlanItem: Identifiable, Hashable {
    /// work/Notes.md 里的 1 起始行号
    let line: Int
    let text: String

    var id: Int { line }
}

// MARK: - 计划：`- [ ] 任务` → 提示词

enum LumoWorkPlan {
    static let notesPath = "work/Notes.md"
    static let prefix = "- [ ] "

    /// 只认未勾选的 `- [ ] ` 行；`- [x]`、普通正文、空任务都不算。
    static func items(in text: String, limit: Int = 40) -> [LumoWorkPlanItem] {
        var out: [LumoWorkPlanItem] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix(prefix) else { continue }
            let body = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty else { continue }
            out.append(LumoWorkPlanItem(line: index + 1, text: body))
            if out.count >= limit { break }
        }
        return out
    }

    /// 提示词：只交代读哪一行、做什么，并要求原文件里的勾选项由用户自己改。
    static func prompt(for item: LumoWorkPlanItem) -> String {
        "按 \(notesPath) 第 \(item.line) 行的计划继续：\(item.text)\n"
            + "做完告诉我改了哪些文件、还有哪条没完成；不要改 \(notesPath) 里的勾选项。"
    }
}

// MARK: - 后台读取（枚举 work/ + 读 Notes.md）

struct LumoWorkSnapshot: Sendable {
    var artifacts: [LumoWorkArtifact] = []
    var plans: [LumoWorkPlanItem] = []
    var note = ""
    var planNote = ""
}

enum LumoWorkReader {
    /// 纯读取，可以被后台任务直接调用。
    static func load() -> LumoWorkSnapshot {
        var snap = LumoWorkSnapshot()
        var deep = 0, privateCount = 0
        for item in WorkspaceFiles.scan(includeDirs: false, limit: LumoWorkLimits.maxScan) {
            if item.rel.split(separator: "/").count - 1 > LumoWorkLimits.maxDepth { deep += 1; continue }
            if LumoWorkGuard.isPrivate(item.name) { privateCount += 1; continue }
            snap.artifacts.append(LumoWorkArtifact(rel: item.rel, name: item.name, size: item.size,
                                                   modified: item.modified, kind: LumoWorkKind.of(item.name)))
        }
        snap.artifacts.sort { $0.modified == $1.modified ? $0.rel < $1.rel : $0.modified > $1.modified }
        if snap.artifacts.count > LumoWorkLimits.maxFiles {
            snap.artifacts = Array(snap.artifacts.prefix(LumoWorkLimits.maxFiles))
            snap.note += "只显示最新的 \(LumoWorkLimits.maxFiles) 个。"
        }
        if privateCount > 0 { snap.note += "已跳过 \(privateCount) 个疑似凭据文件。" }
        if deep > 0 { snap.note += "\(deep) 个文件在 \(LumoWorkLimits.maxDepth) 层之外，未列出。" }
        let notes = readNotes()
        snap.plans = notes.items
        snap.planNote = notes.note
        return snap
    }

    private static func readNotes() -> (items: [LumoWorkPlanItem], note: String) {
        guard let url = ToolPath(LumoWorkPlan.notesPath).url else {
            return ([], "work/Notes.md 路径不可用")
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else {
            return ([], "还没有 work/Notes.md：在里面写「- [ ] 任务」就会出现在这里。")
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ([], "work/Notes.md 打不开") }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: LumoWorkLimits.maxNotesBytes)) ?? Data()
        let cut = (values.fileSize ?? 0) > LumoWorkLimits.maxNotesBytes
        return (LumoWorkPlan.items(in: String(decoding: data, as: UTF8.self)),
                cut ? "work/Notes.md 很大，只读了开头 \(LumoWorkLimits.maxNotesBytes / 1024) KB。" : "")
    }
}

// MARK: - 快捷指令 → 工作台的本机交接（只在内存里，不需要 App Group，不落盘）

/// 交接只在内存里，并且只停到用户自己关掉工作台为止。
/// `requested` 给根视图用（冷启动 / 任何 tab / 桌面主题都能把工作台弹出来），
/// `pending` 只放文本：空文本表示「只打开工作台」，不会写进输入框。
@MainActor final class LumoWorkHandoffCenter: ObservableObject {
    static let shared = LumoWorkHandoffCenter()
    @Published private(set) var requested = false
    private init() {}

    func request() { if !requested { requested = true } }
    /// 用户自己关掉工作台（或已经离开前台）：撤掉这次交接，不残留请求。
    func dismiss() { if requested { requested = false } }
}

enum LumoWorkHandoff {
    static let changed = Notification.Name("lumo.workplan.handoff")
    @MainActor private static var pending: String?

    /// 只记下文本并交给根视图；不写文件、不写输入框、不发送。
    @MainActor static func offer(_ text: String) {
        pending = text
        LumoWorkHandoffCenter.shared.request()
        NotificationCenter.default.post(name: changed, object: nil)
    }

    @MainActor static func peek() -> String? { pending }

    @MainActor static func clear() { pending = nil }
}

// MARK: - iOS 17+ 快捷指令入口
//
// 只在 App 前台把一句提示词交给工作台：不读写文件、不打开别的 App、不自动发送。
// 设备锁定时系统不会把 App 拉到前台，这里直接返回说明文案。

@available(iOS 17.0, *)
struct LumoWorkPlanIntent: AppIntent {
    static let title: LocalizedStringResource = "把任务带进 Lumo 工作台"
    static let description = IntentDescription("打开 Lumo 并把这句提示词带到工作台，由你自己决定是否填入输入框；不自动发送，也不读写文件。")
    static let openAppWhenRun = true

    @Parameter(title: "任务提示词", description: "自己在快捷指令里填写的文本；留空只打开工作台。")
    var task: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard UIApplication.shared.isProtectedDataAvailable else {
            return .result(dialog: "设备还锁着，请先解锁再运行这个快捷指令。")
        }
        let text = (task ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 空文本也交接：根视图会把工作台打开，只是不带入任何提示词。
        LumoWorkHandoff.offer(text)
        guard !text.isEmpty else { return .result(dialog: "已打开 Lumo 工作台，没有带入任务。") }
        return .result(dialog: "任务已带到工作台，请在列表里点「填入」后自己发送。")
    }
}
