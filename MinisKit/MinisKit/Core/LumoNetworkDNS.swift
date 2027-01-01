import Foundation
import Combine
import Darwin

// MARK: - 目标容器

enum LumoNetworkDNSTarget: String, CaseIterable, Identifiable, Sendable {
    case ish
    case guestKit

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ish: return "iSH 容器（Alpine）"
        case .guestKit: return "GuestKit 容器"
        }
    }

    var shortTitle: String {
        switch self {
        case .ish: return "iSH"
        case .guestKit: return "GuestKit"
        }
    }
}

enum LumoDNSFileState: Equatable {
    case unknown
    case present
    case missing
}

// MARK: - 输入校验（只接受 IPv4 / IPv6 字面量）

enum LumoDNSInputIssue: Error, LocalizedError, Equatable {
    case empty
    case tooMany(Int)
    case invalidIPv4(String)
    case invalidIPv6(String)
    case linkLocal(String)
    case hostnameNotAllowed(String)
    case portNotAllowed(String)
    case zoneNotAllowed(String)
    case cidrNotAllowed(String)
    case mappedIPv4(String)

    var errorDescription: String? {
        switch self {
        case .empty:
            return "请至少填写 1 个 DNS 服务器地址，例如 1.1.1.1 或 2606:4700:4700::1111。"
        case .tooMany(let count):
            return "填了 \(count) 个地址，最多 3 个（Linux 解析器只读取 /etc/resolv.conf 里前 3 个 nameserver）。"
        case .invalidIPv4(let value):
            return "不是有效的 IPv4 地址：\(value)（需要 4 段 0–255，例如 1.1.1.1）。"
        case .invalidIPv6(let value):
            return "不是有效的 IPv6 地址：\(value)（例如 2606:4700:4700::1111，不要加方括号）。"
        case .linkLocal(let value):
            return "不支持链路本地地址 \(value)（fe80:: 需要 zone，Linux 解析器不接受）。"
        case .hostnameNotAllowed(let value):
            return "只接受 IP 字面量，不接受主机名或其它字符：\(value)。例如 1.1.1.1 或 2606:4700:4700::1111。"
        case .portNotAllowed(let value):
            return "不要带端口：\(value)（DNS 固定使用 53 端口）。"
        case .zoneNotAllowed(let value):
            return "不支持带 % 的地址：\(value)（resolv.conf 的 nameserver 不接受 zone）。"
        case .cidrNotAllowed(let value):
            return "不支持网段 / 前缀写法：\(value)（请填单个服务器地址）。"
        case .mappedIPv4(let value):
            return "不要把 IPv4 写成 IPv4 映射的 IPv6 地址：\(value)（请直接填 IPv4，如 1.1.1.1）。"
        }
    }
}

enum LumoDNSInput {
    /// Linux 解析器只使用前 3 个 nameserver，这里直接限制输入上限，避免写进无效内容。
    static let maxServers = 3

    /// 解析用户输入：支持换行 / 逗号 / 空白分隔，允许整段粘贴 `nameserver 1.1.1.1` 行与 # 注释。
    /// 结果去重、规范化（inet_ntop 形式），最多 3 个。
    static func parse(_ raw: String) -> Result<[String], LumoDNSInputIssue> {
        let normalized = raw
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "；", with: ";")
            .replacingOccurrences(of: "、", with: ",")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{3000}", with: " ")
        var servers: [String] = []
        var seen = Set<String>()
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            if let comment = line.firstIndex(where: { $0 == "#" || $0 == ";" }) {
                line = String(line[..<comment])
            }
            var tokens = line.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\t" }).map(String.init)
            if let first = tokens.first, first.lowercased() == "nameserver" {
                tokens.removeFirst()
            }
            for token in tokens {
                let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
                if value.isEmpty { continue }
                switch canonical(value) {
                case .success(let address):
                    if seen.insert(address).inserted { servers.append(address) }
                case .failure(let issue):
                    return .failure(issue)
                }
            }
        }
        if servers.isEmpty { return .failure(.empty) }
        if servers.count > maxServers { return .failure(.tooMany(servers.count)) }
        return .success(servers)
    }

    /// 单个地址的严格校验 + 规范化。
    static func canonical(_ token: String) -> Result<String, LumoDNSInputIssue> {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return .failure(.empty) }
        if value.contains("/") { return .failure(.cidrNotAllowed(value)) }
        if value.contains("%") { return .failure(.zoneNotAllowed(value)) }
        let colonCount = value.filter { $0 == ":" }.count
        if value.contains("."), colonCount == 1, !value.contains("[") {
            return .failure(.portNotAllowed(value))
        }
        if colonCount > 0 {
            if value.contains("[") || value.contains("]") { return .failure(.invalidIPv6(value)) }
            var addr = in6_addr()
            guard inet_pton(AF_INET6, value, &addr) == 1 else { return .failure(.invalidIPv6(value)) }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &addr, &buffer, socklen_t(buffer.count)) != nil else {
                return .failure(.invalidIPv6(value))
            }
            let canonical = String(cString: buffer)
            let lower = canonical.lowercased()
            if lower.hasPrefix("::ffff:") { return .failure(.mappedIPv4(value)) }
            if lower == "::" { return .failure(.invalidIPv6(value)) }
            if lower.hasPrefix("fe80:") || lower.hasPrefix("fe80::") { return .failure(.linkLocal(value)) }
            return .success(canonical)
        }
        var addr4 = in_addr()
        guard inet_pton(AF_INET, value, &addr4) == 1 else {
            let digitsAndDots = value.allSatisfy { $0.isNumber || $0 == "." }
            return .failure(digitsAndDots ? .invalidIPv4(value) : .hostnameNotAllowed(value))
        }
        var buffer4 = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addr4, &buffer4, socklen_t(buffer4.count)) != nil else {
            return .failure(.invalidIPv4(value))
        }
        return .success(String(cString: buffer4))
    }
}

// MARK: - Shell 命令构造与输出解析
//
// 复用的只是现有引擎的公开接口：
//   · iSH：AlpineSession.shared.run(_:interactive:timeout:)
//   · GuestKit：GuestKitSession.shared.executeCommand(_:timeout:workingDirectory:)
// 两条路径都只执行普通的容器内 shell 命令，不碰宿主（真实设备）文件系统。

enum LumoDNSConfScript {
    static let rcMarker = "LUMO_DNS_RC="
    static let stateMarker = "LUMO_DNS_STATE="
    static let path = "/etc/resolv.conf"
    static let headerLine = "# Written by Lumo (user-confirmed)"

    struct Parsed: Equatable {
        var state: String?
        var rc: Int?
        var message: String
        var content: String
    }

    /// 读取：用 `-f` 判断存在（会跟随符号链接，GuestKit 的 /etc/resolv.conf 常是符号链接）。
    static func readCommand() -> String {
        "if [ -f \(path) ]; then printf 'LUMO_DNS_STATE=present\\n'; cat \(path); else printf 'LUMO_DNS_STATE=missing\\n'; fi; printf '\\nLUMO_DNS_RC=%d\\n' $?"
    }

    /// 写入的 nameserver 行（不含 Lumo 头部注释之外的其它行）。
    static func serverLines(_ servers: [String]) -> [String] {
        servers.map { "nameserver \($0)" }
    }

    /// 界面里预览将要写入的完整内容。
    static func previewText(_ servers: [String]) -> String {
        ([headerLine] + serverLines(servers)).joined(separator: "\n") + "\n"
    }

    /// 写入：把已经校验过的 IPv4 / IPv6 字面量用 printf 写进 /etc/resolv.conf。
    /// 双保险：任意一个地址含非 [0-9a-fA-F.:] 字符就返回 nil，不生成命令。
    static func writeServersCommand(_ servers: [String]) -> String? {
        guard !servers.isEmpty else { return nil }
        for server in servers {
            guard !server.isEmpty, server.utf8.count <= 45 else { return nil }
            guard server.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" }) else { return nil }
        }
        let arguments = [headerLine] + serverLines(servers)
        let quoted = arguments.map { "'\($0)'" }.joined(separator: " ")
        return "printf '%s\\n' \(quoted) > \(path); printf 'LUMO_DNS_RC=%d\\n' $?"
    }

    /// 原样恢复备份（可能含任意注释 / 搜索域等原始内容）：用随机定界符的 heredoc，内容不做展开。
    /// stderr 仍回到引擎输出便于排错；stdout 才写入 /etc/resolv.conf。
    static func writeExactCommand(_ content: String) -> String {
        let token = "LUMO_DNS_EOF_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)
        let normalized = content.hasSuffix("\n") ? content : content + "\n"
        let safeBody = normalized.replacingOccurrences(of: token, with: "LUMO_DNS_EOF_SANITIZED")
        return "cat 2>&1 > \(path) <<'\(token)'\n\(safeBody)\(token)\nprintf 'LUMO_DNS_RC=%d\\n' $?"
    }

    /// 写入前容器里没有 /etc/resolv.conf 时，撤销就是删掉本次创建的文件。
    static func removeCommand() -> String {
        "rm -f \(path); printf 'LUMO_DNS_RC=%d\\n' $?"
    }

    /// 解析引擎输出：统一换行、去掉 GuestKit 的 exit_code 行、取最后一个 LUMO_DNS_RC= 行。
    static func parse(_ raw: String) -> Parsed {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\0", with: "")
        var state: String?
        var rc: Int?
        var messageLines: [String] = []
        var contentLines: [String] = []
        var seenState = false
        for line in normalized.components(separatedBy: "\n") {
            if line.hasPrefix(rcMarker) {
                let value = line.dropFirst(rcMarker.count).trimmingCharacters(in: .whitespaces)
                rc = Int(value)
                break
            }
            if line.hasPrefix(stateMarker) {
                state = line.dropFirst(stateMarker.count).trimmingCharacters(in: .whitespaces)
                seenState = true
                continue
            }
            if !seenState {
                if line.hasPrefix("exit_code=") { continue }
                messageLines.append(line)
            } else {
                contentLines.append(line)
            }
        }
        // readCommand 在 RC 前打印了一个 '\n' 作为分隔：去掉它带来的一行空行。
        if let last = contentLines.last, last.isEmpty, seenState {
            contentLines.removeLast()
        }
        return Parsed(state: state,
                      rc: rc,
                      message: messageLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                      content: contentLines.joined(separator: "\n"))
    }
}

// MARK: - 服务

/// 修改「当前 Linux 容器」的 /etc/resolv.conf：只通过现有引擎公开接口执行命令，用户确认后才写，可撤销。
/// 备份（第一次写入前的原内容）保存在本机 UserDefaults 的 JSON 里，不写容器里的其它文件。
@MainActor
final class LumoNetworkDNSService: ObservableObject {
    static let shared = LumoNetworkDNSService()

    struct Backup: Codable, Equatable {
        let existed: Bool
        let content: String
        let savedAt: Date
    }

    enum ShellFailure: Error {
        case engine(String)

        var message: String {
            switch self {
            case .engine(let text): return text
            }
        }
    }

    @Published private(set) var isWorking = false
    @Published private(set) var workingTarget: LumoNetworkDNSTarget?
    @Published private(set) var currentText: String?
    @Published private(set) var currentState: LumoDNSFileState = .unknown
    @Published private(set) var backups: [LumoNetworkDNSTarget: Backup] = [:]
    @Published private(set) var lastError: String?
    @Published private(set) var lastMessage = "尚未读取容器里的 /etc/resolv.conf。"

    private let defaults: UserDefaults

    private static func backupKey(_ target: LumoNetworkDNSTarget) -> String {
        "lumo.network.dns.backup.\(target.rawValue)"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loaded: [LumoNetworkDNSTarget: Backup] = [:]
        for target in LumoNetworkDNSTarget.allCases {
            if let data = defaults.data(forKey: Self.backupKey(target)),
               let backup = try? JSONDecoder().decode(Backup.self, from: data) {
                loaded[target] = backup
            }
        }
        backups = loaded
    }

    func hasBackup(for target: LumoNetworkDNSTarget) -> Bool {
        backups[target] != nil
    }

    func backupDate(for target: LumoNetworkDNSTarget) -> Date? {
        backups[target]?.savedAt
    }

    // MARK: 读取

    /// 读取所选容器的 /etc/resolv.conf。iSH 首次调用会先挂载并自检 Alpine 根文件系统。
    func refresh(target: LumoNetworkDNSTarget) async {
        guard !isWorking else {
            lastError = "已有一个 DNS 操作在进行，请稍候。"
            return
        }
        begin(target)
        defer { end() }
        switch await runShell(LumoDNSConfScript.readCommand(), target: target) {
        case .failure(let failure):
            currentText = nil
            currentState = .unknown
            lastError = failure.message
            lastMessage = "读取失败：\(failure.message)"
        case .success(let text):
            let parsed = LumoDNSConfScript.parse(text)
            guard parsed.rc == 0, let state = parsed.state, state == "present" || state == "missing" else {
                currentText = nil
                currentState = .unknown
                let detail = describe(parsed)
                lastError = "读取 /etc/resolv.conf 失败：\(detail)"
                lastMessage = "读取失败：\(detail)"
                return
            }
            if state == "present" {
                currentState = .present
                currentText = parsed.content
                lastMessage = "已读取 \(target.shortTitle) 容器的 /etc/resolv.conf（\(parsed.content.split(separator: "\n", omittingEmptySubsequences: true).count) 行）。"
            } else {
                currentState = .missing
                currentText = ""
                lastMessage = "\(target.shortTitle) 容器里目前没有 /etc/resolv.conf。写入时会记录这一点，撤销时删除新建的文件。"
            }
            lastError = nil
        }
    }

    // MARK: 写入（调用前必须已经过界面确认）

    /// 写入 nameservers；会先把当前内容保存为备份（已有备份则保留第一次的），写后回读校验。
    func apply(servers: [String], target: LumoNetworkDNSTarget) async -> Bool {
        guard !isWorking else {
            lastError = "已有一个 DNS 操作在进行，请稍候。"
            return false
        }
        begin(target)
        defer { end() }
        guard let command = LumoDNSConfScript.writeServersCommand(servers) else {
            lastError = "DNS 输入未通过校验（只允许 IPv4 / IPv6 字面量），已取消写入。"
            return false
        }
        // 1) 读当前内容，作为备份（失败就不写，避免无法撤销）。
        switch await runShell(LumoDNSConfScript.readCommand(), target: target) {
        case .failure(let failure):
            lastError = "无法读取当前 /etc/resolv.conf，已取消写入：\(failure.message)"
            return false
        case .success(let text):
            let parsed = LumoDNSConfScript.parse(text)
            guard parsed.rc == 0, let state = parsed.state, state == "present" || state == "missing" else {
                lastError = "无法读取当前 /etc/resolv.conf，已取消写入：\(describe(parsed))"
                return false
            }
            currentState = state == "present" ? .present : .missing
            currentText = parsed.content
            if backups[target] == nil {
                storeBackup(Backup(existed: state == "present", content: parsed.content, savedAt: Date()), for: target)
            }
        }
        // 2) 写入。
        switch await runShell(command, target: target) {
        case .failure(let failure):
            lastError = "写入失败：\(failure.message)"
            return false
        case .success(let text):
            let parsed = LumoDNSConfScript.parse(text)
            guard parsed.rc == 0 else {
                let code = parsed.rc.map(String.init) ?? "未知"
                let detail = parsed.message.isEmpty ? "容器没有给出错误信息" : parsed.message
                lastError = "写入 /etc/resolv.conf 失败（退出码 \(code)）：\(detail)"
                return false
            }
        }
        // 3) 回读确认。
        switch await runShell(LumoDNSConfScript.readCommand(), target: target) {
        case .failure(let failure):
            currentState = .unknown
            currentText = nil
            lastMessage = "写入命令已成功，但回读 /etc/resolv.conf 失败：\(failure.message)。请点「读取当前配置」检查。"
            lastError = nil
            return true
        case .success(let text):
            let parsed = LumoDNSConfScript.parse(text)
            guard parsed.rc == 0, parsed.state == "present" else {
                lastMessage = "写入命令已成功，但回读结果异常（\(describe(parsed))），请点「读取当前配置」检查。"
                lastError = nil
                return true
            }
            currentState = .present
            currentText = parsed.content
            let actual = parsed.content
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let expected = [LumoDNSConfScript.headerLine] + LumoDNSConfScript.serverLines(servers)
            if actual == expected {
                lastMessage = "已写入 /etc/resolv.conf（\(servers.count) 个 DNS 服务器：\(servers.joined(separator: "，"))）。可随时点「撤销写入」恢复写入前的内容。"
            } else {
                lastMessage = "写入命令已成功，但回读内容与预期不一致，请检查当前内容后再决定是否保留。"
            }
            lastError = nil
            return true
        }
    }

    // MARK: 撤销

    /// 把第一次写入前的内容写回去（或删掉写入前不存在的文件），并清除备份。
    func revert(target: LumoNetworkDNSTarget) async -> Bool {
        guard !isWorking else {
            lastError = "已有一个 DNS 操作在进行，请稍候。"
            return false
        }
        begin(target)
        defer { end() }
        guard let backup = backups[target] else {
            lastError = "没有可撤销的备份：Lumo 还没有在这个目标上写入过 /etc/resolv.conf，或者已经撤销过。"
            return false
        }
        let command = backup.existed ? LumoDNSConfScript.writeExactCommand(backup.content) : LumoDNSConfScript.removeCommand()
        switch await runShell(command, target: target) {
        case .failure(let failure):
            lastError = "撤销失败：\(failure.message)"
            return false
        case .success(let text):
            let parsed = LumoDNSConfScript.parse(text)
            guard parsed.rc == 0 else {
                let code = parsed.rc.map(String.init) ?? "未知"
                let detail = parsed.message.isEmpty ? "容器没有给出错误信息" : parsed.message
                lastError = "撤销失败（退出码 \(code)）：\(detail)"
                return false
            }
            removeBackup(for: target)
            if backup.existed {
                currentState = .present
                currentText = backup.content
                lastMessage = "已恢复为写入前的 /etc/resolv.conf 内容，并清除了本机备份。"
            } else {
                currentState = .missing
                currentText = ""
                lastMessage = "写入前容器里没有 /etc/resolv.conf；已删除本次创建的文件并清除本机备份。"
            }
            lastError = nil
            return true
        }
    }

    // MARK: 引擎调用

    private func begin(_ target: LumoNetworkDNSTarget) {
        isWorking = true
        workingTarget = target
        lastError = nil
    }

    private func end() {
        isWorking = false
        workingTarget = nil
    }

    /// 只调用现有引擎的公开接口；不读不写宿主文件。
    private func runShell(_ command: String, target: LumoNetworkDNSTarget) async -> Result<String, ShellFailure> {
        switch target {
        case .ish:
            let text = await AlpineSession.shared.run(command, interactive: false, timeout: 60)
            if text.hasPrefix("error:") {
                return .failure(.engine("iSH 引擎：\(Self.oneLine(text))"))
            }
            return .success(text)
        case .guestKit:
            guard GuestKitSession.shared.phase.isReady else {
                return .failure(.engine("GuestKit 容器尚未就绪。请先在 GuestKit 终端启动引擎，等它就绪后再回来读取或写入 DNS。"))
            }
            let text = await GuestKitSession.shared.executeCommand(command, timeout: 60)
            if text.hasPrefix("error:") {
                return .failure(.engine("GuestKit 引擎：\(Self.oneLine(text))"))
            }
            return .success(text)
        }
    }

    private static func oneLine(_ text: String) -> String {
        let cleaned = text
            .replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = cleaned.components(separatedBy: "\n").prefix(4).joined(separator: " ")
        return lines.count > 220 ? String(lines.prefix(220)) + "…" : lines
    }

    private func describe(_ parsed: LumoDNSConfScript.Parsed) -> String {
        if let rc = parsed.rc, rc != 0 {
            return parsed.message.isEmpty ? "退出码 \(rc)" : "退出码 \(rc)：\(parsed.message)"
        }
        if parsed.rc == nil {
            return "引擎输出里没有结果标记（命令可能被中断或输出被截断）"
        }
        return parsed.message.isEmpty ? "返回内容无法识别" : parsed.message
    }

    // MARK: 备份存取（本机 UserDefaults，不写容器文件）

    private func storeBackup(_ backup: Backup, for target: LumoNetworkDNSTarget) {
        if let data = try? JSONEncoder().encode(backup) {
            defaults.set(data, forKey: Self.backupKey(target))
            backups[target] = backup
        }
    }

    private func removeBackup(for target: LumoNetworkDNSTarget) {
        defaults.removeObject(forKey: Self.backupKey(target))
        backups.removeValue(forKey: target)
    }
}

// MARK: - 页面说明（真实支持限度）

enum LumoNetworkDNSNotes {
    static let summary = "只修改当前 Linux 容器里的 /etc/resolv.conf：用户确认后才写，写前保存备份、可撤销；不修改 iOS 系统 DNS，也不改真实设备的任何文件。"

    static let limits: [String] = [
        "只改容器：写入的是所选容器（iSH 的 Alpine 根文件系统或 GuestKit 根镜像）里的 /etc/resolv.conf；需要引擎在运行。iOS 系统 DNS、Safari 与其它 App 完全不受影响。",
        "是否生效取决于容器内的程序：读取 /etc/resolv.conf 的解析器（musl、curl 等）会使用新的 nameserver；已缓存结果的进程要重启才会重读；Lumo 不会替你测试 DNS 能否连通或解析。",
        "只接受 IPv4 / IPv6 字面量：不接受主机名、端口、%zone、网段；最多 3 个（Linux 解析器只用前 3 个）。地址经 inet_pton 校验并用 inet_ntop 规范化。",
        "GuestKit：受管启动时 /etc/resolv.conf 常是指向客户机内 /run/host/resolv.conf 的符号链接，写入会跟随链接；只在本次虚拟机运行期间有效，重启虚拟机或重新导入根镜像后可能恢复默认。",
        "iSH：Alpine 容器首次读取会先挂载并自检根文件系统，可能要多等几秒；如果引擎报告会话异常，请重启 App 后再试。Alpine 根镜像重新安装后 resolv.conf 会回到镜像自带内容。",
        "撤销：本机偏好里保存第一次写入前的内容；点「撤销写入」会把它写回（写入前不存在则删除新建文件）并清除备份。备份不跨设备同步，卸载 App 后不保留。"
    ]
}
