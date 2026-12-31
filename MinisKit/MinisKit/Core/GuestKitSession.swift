//
//  GuestKitSession.swift
//  MinisKit · GuestKit（可选私有源码入口）
//
//  本文件由 MinisKit 项目自行编写，随 MinisKit 按其自身许可证发布；不含、不复制
//  SwiptermKit / Swipterm 的任何源码，只通过公开 Swift API 调用 SwiptermKit。
//
//  SwiptermKit 许可：GPL-3.0-or-later，Copyright (C) 2026 nekohasekai <i@sekai.icu>，
//  并带附加命名约束：「no derivative work may use the name or imply association with this
//  application without prior consent」。因此这里的类名、旗标、目录名、界面文案都不沿用上游命名。
//
//  上游版本：包 `SwiptermKit`，仓库 https://github.com/swipt-automation/SwiptermKit，
//  本文件按**线上可下载的** release 标签 0.2.2026122101
//  （commit 36655225094ced8b267d4398f4dcd95cec1d77e0；预编译资产 release `binary.eaed9fe4e13d`）
//  的**公开 Swift 接口**逐条核对后编写（核对记录见 Tests/GuestKit/README.md 与 audit.py）：
//    LinuxRootImage.isInstalled(at:)、LinuxRootImage.installedKernels(at:)
//    LinuxRuntime.isJITEnabled、LinuxRuntime.Configuration(root:initMode:kernel:hostname:
//        forwarding:blocksDevicePairing:consoleOutput:haltHandler:clipboard:)
//    LinuxRuntime.boot(_:prepare:)（这个版本的 prepare 没有默认值，必须显式传）
//    LinuxRuntime.waitReady(timeout: TimeInterval)（这一版没有 Readiness / Duration 参数，
//        也没有 bootedKernel；内核只能读根镜像的 installedKernels(at:)）
//    LinuxRuntime.makeTerminal(size:)、login(user:on:environment:)、suspend()、resume()、shutdown()
//    LinuxTerminal.Size、write(_:)、read()、resize(_:)、close()
//    LinuxProcess.Termination、termination、send(_:)（这一版没有 toProcessGroup 参数）、
//        LinuxSignal(rawValue:)（这一版只公开 .kill，SIGINT 用 rawValue 2）
//    LinuxError(rawValue:)：这一版只公开 ENOENT/ESRCH/EBADF/EBUSY/ENODEV/ENOSPC/EPIPE/ENOTEMPTY,
//        其余 errno 用公开的 init(rawValue:) 自己构造（数值由 audit.py 逐条核对）
//    LinuxRuntime.KernelUnavailableError（reason 是 internal，只能读公开的 errorDescription）
//  以上签名均在上述 commit 的 Sources/SwiptermKit/*.swift 里逐个确认存在；未使用任何私有符号、
//  @_spi、C 接口直调。
//
//  为什么不是 0.2.2026112502（6adc43a）：它 Package.swift 里的
//  releases/download/binary.da2dd590ec7f/LibSwipterm.xcframework.zip 线上不存在（HTTP 404），
//  SwiftPM 解析必定失败；而 0.2.2026122101 的两个资产（LibSwipterm / LibSwiptermKernel）实测 HTTP 200。
//  代价讲清楚：memorySize / cpuCount / panicHandler / hostCommandsDirectory / extraKernelArguments /
//  Readiness / bootedKernel 在任何**有可下载资产**的版本里都不存在，因此本实现放弃这些旋钮
//  （内存与 vCPU 由上游按设备决定），不再声称能钳制它们。
//
//  边界（与任务约定一致）：
//    · 只用公开接口（清单见上）；默认解释执行，用户可手动请求运行时准备 JIT。
//    · 不调试、不配对、不注入、不管其它 App 或系统进程，不触碰现有 iSH 相关代码。
//    · 只启动「用户自己已导入本 App 沙盒的根目录」；不下载镜像、不写客户机文件系统。
//
//  真实引擎代码全部包在 `#if canImport(SwiptermKit) && LUMO_GUESTKIT` 里；其余构建
//  只提供同名空壳与缺依赖说明。
//
//  终端屏幕模型（GuestKitVT 及其类型）是本文件自写的纯 Swift 解析器，两种构建都编译，
//  不依赖 SwiptermKit / UIKit，方便 Tests/GuestKit 在 macOS 上直接自检。
//

import Combine
import Foundation

#if canImport(SwiptermKit) && LUMO_GUESTKIT
import SwiptermKit
import SwiptermKernel
#endif

// MARK: - 编译期可用性

/// 编译期状态：真实引擎到底在不在。
enum GuestKitAvailability: Equatable {
    /// 已链接 SwiptermKit 且定义了 LUMO_GUESTKIT：走真实引擎。
    case engineLinked
    /// 能 import SwiptermKit，但没有 LUMO_GUESTKIT 编译旗标：真实引擎代码不编译。
    case flagMissing
    /// 没有 SwiptermKit 模块：真实引擎代码不编译。
    case packageMissing
}

enum GuestKitEngineInfo {
    /// 本实现核对过的上游坐标（写进依赖说明与信息面板，方便你加对的版本）。
    static let packageURL = "https://github.com/swipt-automation/SwiptermKit"
    static let pinnedVersion = "0.2.2026122101"
    static let pinnedRevision = "36655225094ced8b267d4398f4dcd95cec1d77e0"
    /// 该标签 Package.swift 里的预编译资产 release（2026-12-25 实测两个资产均 HTTP 200）。
    static let binaryRelease = "binary.eaed9fe4e13d"
    static let binaryAssets = "LibSwipterm.xcframework.zip（checksum 47d99c8a…）+ LibSwiptermKernel.xcframework.zip（checksum 4a7b71a4…）"

    static var availability: GuestKitAvailability {
        #if canImport(SwiptermKit) && LUMO_GUESTKIT
        return .engineLinked
        #elseif canImport(SwiptermKit)
        return .flagMissing
        #else
        return .packageMissing
        #endif
    }

    static var requirementSummary: String {
        switch availability {
        case .engineLinked:
            return "已接入真实引擎（公开接口）。"
        case .flagMissing:
            return "已找到 SwiptermKit 包，但未定义 LUMO_GUESTKIT 编译旗标，真实引擎代码不参与编译。"
        case .packageMissing:
            return "未链接 SwiptermKit 包（普通 project.yml 构建设计如此），真实引擎代码不参与编译。"
        }
    }
}

// MARK: - 启动参数（含本 App 自己的上限）

/// 启动参数。只保留 0.2.2026122101 的公开接口真能传下去的东西；
/// 内存 / vCPU 该版本没有覆盖参数，见 `resourcePolicyNote`。
struct GuestKitConfiguration: Sendable {
    static let autoStartKey = "guestkit.autoStart"
    enum InitMode: Sendable {
        /// 不运行镜像自带 init，由客户机代理直接开登录会话（对任意导入镜像最稳，默认）。
        case managed
        /// 运行镜像里的 /sbin/init（镜像本身是可正常开机的系统时才用）。
        case system
    }

    static let rootRelativePath = "GuestKit/root"
    static let columnRange: ClosedRange<Int> = 2...400
    static let rowRange: ClosedRange<Int> = 2...200
    /// 登录被客户机暂时拒绝（EAGAIN）时的重试次数与间隔。
    static let loginAttempts = 20
    static let loginRetryDelay: Duration = .milliseconds(150)
    /// 退到后台后最多再等多久就自动关机释放内存。
    static let backgroundStopRange: ClosedRange<Int> = 5...600
    /// `waitReady(timeout: TimeInterval)` 的秒数范围。
    static let readyTimeoutRange: ClosedRange<Int> = 5...1800
    /// 内存与 vCPU 为什么没有旋钮：0.2.2026122101 的 Configuration 只有
    /// root / initMode / kernel / hostname / forwarding / blocksDevicePairing / consoleOutput /
    /// haltHandler / clipboard。引擎自己按设备算：内存 `default_ram_size()`（物理内存的一半、16 MiB
    /// 取整、下限 256 MiB，已知 Jetsam 额度时再减宿主预留），vCPU 取 `hw.activecpu`（上限 VMM_MAX_VCPUS）。
    static let resourcePolicyNote = "内存与 vCPU 由引擎按设备决定（0.2.2026122101 的公开接口没有覆盖参数）；本 App 能调的只有就绪等待时限与后台自动关机阈值。"

    var initMode: InitMode = .managed
    /// 客户机 /etc/passwd 里的账户；不存在会得到明确的 ENOENT 提示。
    var userName: String = "root"
    var hostname: String = "guestkit"
    /// 指定镜像里已安装的内核 release；nil 表示让引擎挑最合适的一个。
    var kernelRelease: String?
    /// 内置 Alpine 镜像默认使用随 GuestKit runtime 提供的原生 ARM64 内核，避免镜像内再塞一份大内核。
    var useNativeKernel = true
    var readyTimeout: Duration = .seconds(180)
    /// App 退到后台后先 `LinuxRuntime.suspend()`；超过这个时长仍在后台就自动关机释放内存。
    var backgroundStopDelay: Duration = .seconds(30)

    /// 后台自动关机阈值（钳到 5–600 秒），给界面显示用。
    var backgroundStopSeconds: Int {
        let seconds = Int(backgroundStopDelay.components.seconds)
        return min(max(seconds, Self.backgroundStopRange.lowerBound), Self.backgroundStopRange.upperBound)
    }

    /// `waitReady(timeout:)` 的实参（秒，钳到 5–1800 秒）。
    var readyTimeoutSeconds: TimeInterval {
        let seconds = Int(readyTimeout.components.seconds)
        return TimeInterval(min(max(seconds, Self.readyTimeoutRange.lowerBound), Self.readyTimeoutRange.upperBound))
    }
}

// MARK: - 根目录定位

/// 用户导入的根目录在哪。只认本 App 沙盒内的路径，不扫描其它 App 的容器，不做越权访问。
enum GuestKitRootLocator {
    static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Documents", isDirectory: true)
    }

    /// 首选位置：Application Support/GuestKit/root。
    static var defaultRoot: URL {
        applicationSupport.appendingPathComponent(GuestKitConfiguration.rootRelativePath, isDirectory: true)
    }

    /// 首次启动优先把 IPA 内置根镜像复制到可写沙盒；用户选择的自有镜像仍可覆盖。
    /// bundle 中的 ext4 不能直接启动，因为上游会尝试 O_RDWR 并锁定根目录。
    @discardableResult
    static func installBundledRootIfNeeded() -> String? {
        #if canImport(SwiptermKit) && LUMO_GUESTKIT
        let fm = FileManager.default
        if LinuxRootImage.isInstalled(at: defaultRoot) { return nil }
        guard let resources = Bundle.main.resourceURL else {
            return "无法读取 App 资源目录，未能安装 GuestKit 镜像。"
        }
        let bundled = resources.appendingPathComponent("GuestKit/root", isDirectory: true)
        var bundledIsDirectory: ObjCBool = false
        guard fm.fileExists(atPath: bundled.path, isDirectory: &bundledIsDirectory), bundledIsDirectory.boolValue else {
            return "IPA 没有包含 GuestKit/root 内置镜像资源。"
        }
        let parent = defaultRoot.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".root-bundle-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            try fm.copyItem(at: bundled, to: staging)
            guard LinuxRootImage.isInstalled(at: staging) else {
                try? fm.removeItem(at: staging)
                return "内置 GuestKit 镜像未通过 SwiptermKit 校验。"
            }
            if fm.fileExists(atPath: defaultRoot.path) { try fm.removeItem(at: defaultRoot) }
            try fm.moveItem(at: staging, to: defaultRoot)
            UserDefaults.standard.set(defaultRoot.path, forKey: "guestkit.rootPath")
            return nil
        } catch {
            try? fm.removeItem(at: staging)
            return "安装内置 Linux 镜像失败：\(error.localizedDescription)"
        }
        #else
        return "当前构建未链接 GuestKit Linux 引擎。"
        #endif
    }

    /// 依次尝试：环境变量 LUMO_GUESTKIT_ROOT → UserDefaults "guestkit.rootPath" →
    /// Application Support/GuestKit/root → Documents/GuestKit/root。
    static func candidates() -> [URL] {
        var list: [URL] = []
        if let override = ProcessInfo.processInfo.environment["LUMO_GUESTKIT_ROOT"], !override.isEmpty {
            list.append(URL(fileURLWithPath: override, isDirectory: true))
        }
        if let saved = UserDefaults.standard.string(forKey: "guestkit.rootPath"), !saved.isEmpty {
            list.append(URL(fileURLWithPath: saved, isDirectory: true))
        }
        list.append(defaultRoot)
        list.append(documents.appendingPathComponent(GuestKitConfiguration.rootRelativePath, isDirectory: true))
        var seen = Set<String>()
        return list.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// 本 App 沙盒里由本模块自己管理的两个固定根目录（可以安全删除的只有它们）。
    static var canonicalRoots: [URL] {
        [defaultRoot, documents.appendingPathComponent(GuestKitConfiguration.rootRelativePath, isDirectory: true)]
    }

    /// 卸载时允许删除的目录：固定两个沙盒位置里**已经存在**的那些。
    /// 环境变量 `LUMO_GUESTKIT_ROOT` 与 `UserDefaults` 里的自定义路径一律不删（可能是用户自己的目录）。
    static func uninstallTargets() -> [URL] {
        canonicalRoots.filter { url in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    /// 路径是否落在本 App 沙盒的 GuestKit 目录里（只做字符串前缀判断，用于界面提示与卸载保护）。
    static func isInsideManagedDirectory(_ url: URL) -> Bool {
        let target = url.standardizedFileURL.path
        let managed = applicationSupport.appendingPathComponent("GuestKit", isDirectory: true).standardizedFileURL.path
        let managedDocuments = documents.appendingPathComponent("GuestKit", isDirectory: true).standardizedFileURL.path
        return target == managed || target.hasPrefix(managed + "/")
            || target == managedDocuments || target.hasPrefix(managedDocuments + "/")
    }

    /// 目录形态自检（纯文件检查，不启动引擎，不依赖引擎）。
    /// 目录内两个文件名是上游引擎公开的根目录格式约定；是否真正可启动始终以
    /// LinuxRootImage.isInstalled(at:) 为准（引擎侧还会再查一次）。
    static func diagnose(_ root: URL) -> String {
        let fileManager = FileManager.default
        var problems: [String] = []
        var facts: [String] = []
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return "目录不存在"
        }
        let metadata = root.appendingPathComponent("swipterm.json")
        if let data = try? Data(contentsOf: metadata) {
            if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                let version = (object["version"] as? NSNumber)?.intValue ?? -1
                if version != 2 {
                    problems.append("元数据 version=\(version)（需要 2）")
                }
            } else {
                problems.append("swipterm.json 不是 JSON 对象")
            }
        } else {
            problems.append("缺少可读的元数据 swipterm.json")
        }
        let disk = root.appendingPathComponent("root.ext4")
        var diskIsDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: disk.path, isDirectory: &diskIsDirectory) {
            if diskIsDirectory.boolValue {
                problems.append("root.ext4 是目录，应为稀疏磁盘文件")
            } else if let attributes = try? fileManager.attributesOfItem(atPath: disk.path),
                      let size = attributes[.size] as? NSNumber {
                if size.int64Value <= 0 {
                    problems.append("root.ext4 是空文件")
                } else {
                    facts.append("root.ext4 占用 \(size.int64Value >> 20) MiB")
                }
            } else {
                problems.append("root.ext4 无法读取属性")
            }
        } else {
            problems.append("缺少 root.ext4")
        }
        if !isInsideManagedDirectory(root) {
            facts.append("外部路径（不在本 App 沙盒的 GuestKit 目录内，仅只读使用、不会被卸载删除）")
        }
        if problems.isEmpty {
            return (["目录结构完整"] + facts).joined(separator: "；")
        }
        return (problems + facts).joined(separator: "；")
    }

    /// 给信息面板 / 启动日志用的一张文本体检表：候选目录逐条列出形态结论。
    static func report(candidates roots: [URL], installed: (URL) -> Bool) -> String {
        var lines: [String] = []
        for root in roots {
            let state = installed(root) ? "引擎判定已安装" : "引擎未认定（isInstalled = false）"
            lines.append("· \(root.path)\n    \(state)；\(diagnose(root))")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 会话状态（两种构建共用）

enum GuestKitPhase: Equatable {
    case idle
    case preparing
    /// 正在启动 / 正在关机，附带当前步骤。
    case booting(String)
    /// 引擎已就绪，登录会话已打开。
    /// 0.2.2026122101 没有 bootedKernel，内核信息只能看 `GuestKitSession.installedKernels`。
    case ready
    case stopped(String)
    case failed(String)
    case unavailable(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var isTransitioning: Bool {
        switch self {
        case .preparing, .booting: return true
        default: return false
        }
    }
}

enum GuestKitShellState: Equatable {
    case none
    case running
    /// 登录 shell 退出或输出流结束的原因（已本地化）。
    case exited(String)
}

// MARK: - 终端屏幕模型（自写 VT 解析器，两种构建都编译）

struct GuestKitColor: Equatable {
    enum Kind: Equatable {
        case `default`
        case palette(UInt8)
        case rgb(UInt8, UInt8, UInt8)
    }

    var kind: Kind = .default

    static let `default` = GuestKitColor()
    static func palette(_ index: UInt8) -> GuestKitColor { GuestKitColor(kind: .palette(index)) }
    static func rgb(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> GuestKitColor {
        GuestKitColor(kind: .rgb(red, green, blue))
    }
}

struct GuestKitAttributes: Equatable {
    var foreground: GuestKitColor = .default
    var background: GuestKitColor = .default
    var bold = false
    var dim = false
    var italic = false
    var underline = false
    var reversed = false
}

struct GuestKitCell: Equatable {
    /// 空白格为 nil；宽字符的后半格 `isContinuation` 为 true。
    var scalar: Unicode.Scalar?
    var isContinuation = false
    var attributes = GuestKitAttributes()

    /// 既没有字形也没有非默认属性的空白格（绘制时可整段裁掉）。
    var isBlank: Bool {
        scalar == nil && !isContinuation && attributes == GuestKitAttributes()
    }
}

/// 字符显示宽度：CJK / 全角 / 常见表情按 2 列算，其余 1 列。
func guestKitScalarWidth(_ scalar: Unicode.Scalar) -> Int {
    switch scalar.value {
    case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
         0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60,
         0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD:
        return 2
    default:
        return 1
    }
}

/// 极简但真实的 VT 解析器：UTF-8 增量解码、C0 控制、ESC / CSI / OSC / DCS 跳过、
/// SGR（16 色 / 256 色 / 真彩色）、光标与擦除、滚动区域、插入删除、备用屏幕、
/// 自动换行（延迟换行）、DSR / DA 应答。
///
/// 明确不做（界面已告知）：鼠标上报（1000/1002/1003/1006 只记录不回应）、
/// 制表位自定义、DECSCUSR 光标形状、字符集切换（G0/G1 只吃掉指示符）。
final class GuestKitVT {
    private enum ParserState {
        case ground, escape, csi, osc, oscEscape, skipString, skipStringEscape, charset
    }

    private(set) var columns: Int
    private(set) var rows: Int
    /// 当前屏幕：rows 行，每行 columns 格。
    private(set) var grid: [[GuestKitCell]]
    /// 顶部滚出去的行（上限 `maxScrollbackLines`）。
    private(set) var scrollback: [[GuestKitCell]] = []
    private(set) var cursorRow = 0
    private(set) var cursorColumn = 0
    private(set) var cursorVisible = true
    private(set) var applicationCursorKeys = false
    private(set) var bracketedPaste = false
    private(set) var autoWrap = true
    private(set) var title = ""

    /// 解析出的应答字节（DSR / DA），由会话回写给客户机。
    var onResponse: ((Data) -> Void)?

    /// 回看缓冲上限（行）。加上 rows 就是全部内存行的上限。
    static let scrollbackLimit = 400
    let maxScrollbackLines = GuestKitVT.scrollbackLimit
    private let maxColumns = GuestKitConfiguration.columnRange.upperBound
    private let maxRows = GuestKitConfiguration.rowRange.upperBound

    private var attributes = GuestKitAttributes()
    private var savedCursor: (row: Int, column: Int, attributes: GuestKitAttributes)?
    private var scrollTop = 0
    private var scrollBottom: Int
    private var wrapPending = false
    private var parserState: ParserState = .ground
    private var csiParameters: [Int] = []
    private var csiPrivateMarker: UInt8?
    private var csiIntermediate: UInt8?
    private var oscBuffer: [UInt8] = []
    private var pendingUTF8: [UInt8] = []
    /// 备用屏幕（?1047 / ?1049）保存的主屏。
    private var mainGrid: [[GuestKitCell]]?
    private var mainCursor: (row: Int, column: Int)?

    init(columns: Int = 80, rows: Int = 24) {
        let width = min(max(columns, GuestKitConfiguration.columnRange.lowerBound), GuestKitConfiguration.columnRange.upperBound)
        let height = min(max(rows, GuestKitConfiguration.rowRange.lowerBound), GuestKitConfiguration.rowRange.upperBound)
        self.columns = width
        self.rows = height
        self.grid = Self.blankGrid(columns: width, rows: height, attributes: GuestKitAttributes())
        self.scrollBottom = height - 1
    }

    // MARK: 供界面 / 测试读取

    /// 回看行 + 当前屏幕的总行数。
    var totalLines: Int { scrollback.count + rows }

    /// 按全局行号取一行（0 是回看缓冲最上面一行）。
    func line(at index: Int) -> [GuestKitCell]? {
        if index < 0 { return nil }
        if index < scrollback.count { return scrollback[index] }
        let row = index - scrollback.count
        return row < grid.count ? grid[row] : nil
    }

    /// 纯文本快照（去掉行尾空白），自检和「复制全部」用。
    func plainText(includeScrollback: Bool = false) -> String {
        let source = includeScrollback ? scrollback + grid : grid
        return source.map { line in
            var text = ""
            for cell in line {
                if cell.isContinuation { continue }
                if let scalar = cell.scalar { text.unicodeScalars.append(scalar) } else { text.append(" ") }
            }
            while text.hasSuffix(" ") { text.removeLast() }
            return text
        }.joined(separator: "\n")
    }

    // MARK: 尺寸

    func resize(columns newColumns: Int, rows newRows: Int) {
        let width = min(max(newColumns, GuestKitConfiguration.columnRange.lowerBound), maxColumns)
        let height = min(max(newRows, GuestKitConfiguration.rowRange.lowerBound), maxRows)
        guard width != columns || height != rows else { return }

        func fit(_ line: [GuestKitCell]) -> [GuestKitCell] {
            if line.count == width { return line }
            if line.count > width { return Array(line.prefix(width)) }
            return line + Array(repeating: GuestKitCell(attributes: GuestKitAttributes()), count: width - line.count)
        }

        var resized = grid.map(fit)
        var row = cursorRow
        var column = cursorColumn
        if resized.count > height {
            // 光标会掉到屏幕外：把顶部多出来的行推进回看缓冲
            var removeFromTop = 0
            if row >= height { removeFromTop = row - height + 1 }
            if removeFromTop > 0 {
                for line in resized.prefix(removeFromTop) { pushScrollback(line) }
                resized.removeFirst(removeFromTop)
                row -= removeFromTop
            }
            resized = Array(resized.prefix(height))
        } else if resized.count < height {
            resized += Array(repeating: Self.blankLine(columns: width, attributes: GuestKitAttributes()), count: height - resized.count)
        }
        if let saved = mainGrid {
            var fitted = saved.map(fit)
            if fitted.count > height { fitted = Array(fitted.prefix(height)) }
            if fitted.count < height {
                fitted += Array(repeating: Self.blankLine(columns: width, attributes: GuestKitAttributes()), count: height - fitted.count)
            }
            mainGrid = fitted
        }

        columns = width
        rows = height
        grid = resized
        scrollTop = 0
        scrollBottom = height - 1
        cursorRow = min(max(row, 0), height - 1)
        cursorColumn = min(max(column, 0), width - 1)
        wrapPending = false
    }

    // MARK: 输入字节

    func feed(_ data: Data) {
        for byte in data { feed(byte: byte) }
    }

    func feed(byte: UInt8) {
        if parserState == .ground {
            if byte >= 0x80 {
                pendingUTF8.append(byte)
                if let scalar = decodePendingUTF8() { printScalar(scalar) }
                return
            }
            if !pendingUTF8.isEmpty { pendingUTF8.removeAll(keepingCapacity: true) }
        }
        feedASCII(byte)
    }

    private func decodePendingUTF8() -> Unicode.Scalar? {
        guard let first = pendingUTF8.first else { return nil }
        let needed: Int
        switch first {
        case 0xC2...0xDF: needed = 2
        case 0xE0...0xEF: needed = 3
        case 0xF0...0xF4: needed = 4
        default:
            pendingUTF8.removeFirst()
            return Unicode.Scalar(0xFFFD)
        }
        guard pendingUTF8.count >= needed else { return nil }
        let sequence = Array(pendingUTF8.prefix(needed))
        pendingUTF8.removeFirst(needed)
        let decoded = String(decoding: sequence, as: UTF8.self)
        return decoded.unicodeScalars.first ?? Unicode.Scalar(0xFFFD)
    }

    private func feedASCII(_ byte: UInt8) {
        switch parserState {
        case .ground:
            if byte == 0x1B {
                parserState = .escape
                return
            }
            if byte < 0x20 || byte == 0x7F {
                control(byte)
                return
            }
            printScalar(Unicode.Scalar(byte))
        case .escape:
            escape(byte)
        case .csi:
            csi(byte)
        case .osc:
            if byte == 0x07 {
                finishOSC()
                parserState = .ground
            } else if byte == 0x1B {
                parserState = .oscEscape
            } else if oscBuffer.count < 4096 {
                oscBuffer.append(byte)
            }
        case .oscEscape:
            if byte == 0x5C { finishOSC() }
            parserState = .ground
        case .skipString:
            if byte == 0x1B { parserState = .skipStringEscape }
        case .skipStringEscape:
            parserState = byte == 0x5C ? .ground : .skipString
        case .charset:
            parserState = .ground
        }
    }

    private func control(_ byte: UInt8) {
        switch byte {
        case 0x07:
            break
        case 0x08:
            if cursorColumn > 0 { cursorColumn -= 1 }
            wrapPending = false
        case 0x09:
            let next = min(columns - 1, (cursorColumn / 8 + 1) * 8)
            cursorColumn = max(next, cursorColumn)
            wrapPending = false
        case 0x0A, 0x0B, 0x0C:
            lineFeed()
        case 0x0D:
            cursorColumn = 0
            wrapPending = false
        default:
            break
        }
    }

    private func escape(_ byte: UInt8) {
        switch byte {
        case 0x5B: // '[' CSI
            csiParameters.removeAll(keepingCapacity: true)
            csiPrivateMarker = nil
            csiIntermediate = nil
            parserState = .csi
        case 0x5D: // ']' OSC
            oscBuffer.removeAll(keepingCapacity: true)
            parserState = .osc
        case 0x50, 0x58, 0x5E, 0x5F: // P X ^ _ 字符串，跳到 ST
            parserState = .skipString
        case 0x28, 0x29, 0x2A, 0x2B, 0x23, 0x25, 0x20: // 字符集 / 中间字节：吃掉下一个字节
            parserState = .charset
        case 0x44: // 'D' 索引
            lineFeed()
            parserState = .ground
        case 0x45: // 'E' 下一行
            cursorColumn = 0
            wrapPending = false
            lineFeed()
            parserState = .ground
        case 0x4D: // 'M' 反向索引
            reverseIndex()
            parserState = .ground
        case 0x37: // '7' 保存光标
            saveCursor()
            parserState = .ground
        case 0x38: // '8' 恢复光标
            restoreCursor()
            parserState = .ground
        case 0x63: // 'c' 复位
            resetScreen()
            parserState = .ground
        default:
            parserState = .ground
        }
    }

    private func csi(_ byte: UInt8) {
        if byte >= 0x40 && byte <= 0x7E {
            parserState = .ground
            csiDispatch(byte)
            return
        }
        if byte >= 0x20 && byte <= 0x2F {
            csiIntermediate = byte
            return
        }
        if byte == 0x3B || byte == 0x3A { // ';' ':' 子参数一律用空槽分隔
            csiParameters.append(-1)
            return
        }
        if byte >= 0x30 && byte <= 0x39 {
            let digit = Int(byte - 0x30)
            if let last = csiParameters.last, last >= 0 {
                csiParameters[csiParameters.count - 1] = min(last * 10 + digit, 99999)
            } else {
                csiParameters.append(digit)
            }
            return
        }
        if byte >= 0x3C && byte <= 0x3F {
            if csiPrivateMarker == nil && csiParameters.isEmpty { csiPrivateMarker = byte }
            return
        }
        // 其它字节忽略
    }

    private func parameter(_ index: Int, default defaultValue: Int) -> Int {
        guard index < csiParameters.count else { return defaultValue }
        let value = csiParameters[index]
        return value < 0 ? defaultValue : value
    }

    private func csiDispatch(_ final: UInt8) {
        // 带中间字节的私有序列（如 DECSCUSR、DECRQM）不支持，整体忽略
        if csiIntermediate != nil { return }
        if let marker = csiPrivateMarker {
            switch final {
            case 0x68: setPrivateMode(isQuestion: marker == 0x3F, enabled: true) // h
            case 0x6C: setPrivateMode(isQuestion: marker == 0x3F, enabled: false) // l
            default: break
            }
            return
        }
        let count = max(1, parameter(0, default: 1))
        switch final {
        case 0x40: // '@' 插入空白格
            insertCharacters(count)
        case 0x41: // 'A'
            cursorUp(count)
        case 0x42: // 'B'
            cursorDown(count)
        case 0x43: // 'C'
            cursorForward(count)
        case 0x44: // 'D'
            cursorBackward(count)
        case 0x45: // 'E'
            cursorDown(count)
            cursorColumn = 0
        case 0x46: // 'F'
            cursorUp(count)
            cursorColumn = 0
        case 0x47, 0x60: // 'G' '`'
            cursorColumn = clamp(parameter(0, default: 1) - 1, 0, columns - 1)
            wrapPending = false
        case 0x48, 0x66: // 'H' 'f'
            moveCursor(row: parameter(0, default: 1) - 1, column: parameter(1, default: 1) - 1)
        case 0x49: // 'I'
            for _ in 0..<count {
                cursorColumn = min(columns - 1, (cursorColumn / 8 + 1) * 8)
            }
            wrapPending = false
        case 0x4A: // 'J'
            eraseDisplay(parameter(0, default: 0))
        case 0x4B: // 'K'
            eraseLine(parameter(0, default: 0))
        case 0x4C: // 'L'
            insertLines(count)
        case 0x4D: // 'M'
            deleteLines(count)
        case 0x50: // 'P'
            deleteCharacters(count)
        case 0x53: // 'S'
            scrollUp(count)
        case 0x54: // 'T'
            scrollDown(count)
        case 0x58: // 'X'
            eraseCharacters(count)
        case 0x5A: // 'Z'
            cursorBackward(count)
        case 0x61: // 'a'
            cursorForward(count)
        case 0x63: // 'c' 设备属性
            if parameter(0, default: 0) == 0 { respond("\u{1B}[?1;2c") }
        case 0x64: // 'd'
            moveCursor(row: parameter(0, default: 1) - 1, column: cursorColumn)
        case 0x65: // 'e'
            cursorDown(count)
        case 0x68: // 'h'
            break
        case 0x6C: // 'l'
            break
        case 0x6D: // 'm'
            selectGraphicRendition()
        case 0x6E: // 'n' DSR
            if parameter(0, default: 0) == 6 {
                respond("\u{1B}[\(cursorRow + 1);\(cursorColumn + 1)R")
            }
        case 0x72: // 'r' 滚动区域
            let top = max(1, parameter(0, default: 1))
            let bottom = min(rows, parameter(1, default: rows))
            if bottom - top >= 1 {
                scrollTop = top - 1
                scrollBottom = bottom - 1
            }
            moveCursor(row: 0, column: 0)
        case 0x73: // 's'
            saveCursor()
        case 0x75: // 'u'
            restoreCursor()
        default:
            break
        }
    }

    private func setPrivateMode(isQuestion: Bool, enabled: Bool) {
        guard isQuestion else { return }
        for value in csiParameters where value >= 0 {
            switch value {
            case 1: applicationCursorKeys = enabled
            case 7: autoWrap = enabled
            case 25: cursorVisible = enabled
            case 47, 1047: setAlternateScreen(enabled, saveCursorState: false)
            case 1048: if enabled { saveCursor() } else { restoreCursor() }
            case 1049: setAlternateScreen(enabled, saveCursorState: true)
            case 2004: bracketedPaste = enabled
            default: break
            }
        }
    }

    private func respond(_ text: String) {
        onResponse?(Data(text.utf8))
    }

    // MARK: 打印与滚动

    private func printScalar(_ scalar: Unicode.Scalar) {
        let width = guestKitScalarWidth(scalar)
        if wrapPending {
            wrapPending = false
            cursorColumn = 0
            lineFeed()
        }
        if width == 2 && cursorColumn >= columns - 1 {
            grid[cursorRow][cursorColumn] = GuestKitCell(attributes: eraseAttributes())
            cursorColumn = 0
            lineFeed()
        }
        grid[cursorRow][cursorColumn] = GuestKitCell(scalar: scalar, attributes: attributes)
        if width == 2 && cursorColumn + 1 < columns {
            grid[cursorRow][cursorColumn + 1] = GuestKitCell(scalar: nil, isContinuation: true, attributes: attributes)
        }
        if cursorColumn + width >= columns {
            cursorColumn = columns - 1
            if width == 2 { cursorColumn = columns - 1 }
            if autoWrap { wrapPending = true }
        } else {
            cursorColumn += width
        }
    }

    private func lineFeed() {
        wrapPending = false
        if cursorRow == scrollBottom {
            scrollUp(1)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    private func reverseIndex() {
        wrapPending = false
        if cursorRow == scrollTop {
            scrollDown(1)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
    }

    private func scrollUp(_ count: Int) {
        let top = scrollTop
        let bottom = scrollBottom
        guard bottom > top else { return }
        let lines = min(max(count, 1), bottom - top + 1)
        for _ in 0..<lines {
            let removed = grid.remove(at: top)
            if top == 0 && mainGrid == nil { pushScrollback(removed) }
            grid.insert(Self.blankLine(columns: columns, attributes: eraseAttributes()), at: bottom)
        }
    }

    private func scrollDown(_ count: Int) {
        let top = scrollTop
        let bottom = scrollBottom
        guard bottom > top else { return }
        let lines = min(max(count, 1), bottom - top + 1)
        for _ in 0..<lines {
            grid.remove(at: bottom)
            grid.insert(Self.blankLine(columns: columns, attributes: eraseAttributes()), at: top)
        }
    }

    private func pushScrollback(_ line: [GuestKitCell]) {
        scrollback.append(line)
        if scrollback.count > maxScrollbackLines {
            scrollback.removeFirst(scrollback.count - maxScrollbackLines)
        }
    }

    // MARK: 光标

    private func clamp(_ value: Int, _ lower: Int, _ upper: Int) -> Int {
        min(max(value, lower), upper)
    }

    private func moveCursor(row: Int, column: Int) {
        cursorRow = clamp(row, 0, rows - 1)
        cursorColumn = clamp(column, 0, columns - 1)
        wrapPending = false
    }

    private func cursorUp(_ count: Int) {
        cursorRow = clamp(cursorRow - count, 0, rows - 1)
        wrapPending = false
    }

    private func cursorDown(_ count: Int) {
        cursorRow = clamp(cursorRow + count, 0, rows - 1)
        wrapPending = false
    }

    private func cursorForward(_ count: Int) {
        cursorColumn = clamp(cursorColumn + count, 0, columns - 1)
        wrapPending = false
    }

    private func cursorBackward(_ count: Int) {
        cursorColumn = clamp(cursorColumn - count, 0, columns - 1)
        wrapPending = false
    }

    private func saveCursor() {
        savedCursor = (cursorRow, cursorColumn, attributes)
    }

    private func restoreCursor() {
        guard let saved = savedCursor else { return }
        cursorRow = clamp(saved.row, 0, rows - 1)
        cursorColumn = clamp(saved.column, 0, columns - 1)
        attributes = saved.attributes
        wrapPending = false
    }

    // MARK: 擦除 / 插入 / 删除

    private func eraseAttributes() -> GuestKitAttributes {
        var result = GuestKitAttributes()
        result.background = attributes.reversed ? attributes.foreground : attributes.background
        return result
    }

    private func eraseDisplay(_ mode: Int) {
        let blank = GuestKitCell(attributes: eraseAttributes())
        switch mode {
        case 0:
            for column in cursorColumn..<columns { grid[cursorRow][column] = blank }
            for row in (cursorRow + 1)..<rows {
                grid[row] = Array(repeating: blank, count: columns)
            }
        case 1:
            for row in 0..<cursorRow {
                grid[row] = Array(repeating: blank, count: columns)
            }
            for column in 0...min(cursorColumn, columns - 1) { grid[cursorRow][column] = blank }
        default:
            for row in 0..<rows {
                grid[row] = Array(repeating: blank, count: columns)
            }
            if mode == 3 { scrollback.removeAll(keepingCapacity: true) }
        }
        wrapPending = false
    }

    private func eraseLine(_ mode: Int) {
        let blank = GuestKitCell(attributes: eraseAttributes())
        switch mode {
        case 0:
            for column in cursorColumn..<columns { grid[cursorRow][column] = blank }
        case 1:
            for column in 0...min(cursorColumn, columns - 1) { grid[cursorRow][column] = blank }
        default:
            grid[cursorRow] = Array(repeating: blank, count: columns)
        }
        wrapPending = false
    }

    private func eraseCharacters(_ count: Int) {
        let blank = GuestKitCell(attributes: eraseAttributes())
        let end = min(columns, cursorColumn + max(count, 1))
        for column in cursorColumn..<end { grid[cursorRow][column] = blank }
        wrapPending = false
    }

    private func insertCharacters(_ count: Int) {
        let blank = GuestKitCell(attributes: eraseAttributes())
        let amount = min(max(count, 1), columns - cursorColumn)
        var line = grid[cursorRow]
        line.insert(contentsOf: Array(repeating: blank, count: amount), at: cursorColumn)
        grid[cursorRow] = Array(line.prefix(columns))
        wrapPending = false
    }

    private func deleteCharacters(_ count: Int) {
        let blank = GuestKitCell(attributes: eraseAttributes())
        let amount = min(max(count, 1), columns - cursorColumn)
        var line = grid[cursorRow]
        line.removeSubrange(cursorColumn..<(cursorColumn + amount))
        line.append(contentsOf: Array(repeating: blank, count: amount))
        grid[cursorRow] = Array(line.prefix(columns))
        wrapPending = false
    }

    private func insertLines(_ count: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom else { return }
        let blank = Self.blankLine(columns: columns, attributes: eraseAttributes())
        let amount = min(max(count, 1), scrollBottom - cursorRow + 1)
        for _ in 0..<amount {
            grid.remove(at: scrollBottom)
            grid.insert(blank, at: cursorRow)
        }
        cursorColumn = 0
        wrapPending = false
    }

    private func deleteLines(_ count: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom else { return }
        let blank = Self.blankLine(columns: columns, attributes: eraseAttributes())
        let amount = min(max(count, 1), scrollBottom - cursorRow + 1)
        for _ in 0..<amount {
            grid.remove(at: cursorRow)
            grid.insert(blank, at: scrollBottom)
        }
        cursorColumn = 0
        wrapPending = false
    }

    // MARK: 备用屏幕 / 复位 / 标题

    private func setAlternateScreen(_ enabled: Bool, saveCursorState: Bool) {
        if enabled {
            guard mainGrid == nil else { return }
            if saveCursorState { saveCursor() }
            mainGrid = grid
            mainCursor = (cursorRow, cursorColumn)
            grid = Self.blankGrid(columns: columns, rows: rows, attributes: GuestKitAttributes())
            scrollTop = 0
            scrollBottom = rows - 1
            cursorRow = 0
            cursorColumn = 0
            wrapPending = false
        } else {
            guard let saved = mainGrid else { return }
            grid = saved
            mainGrid = nil
            scrollTop = 0
            scrollBottom = rows - 1
            if saveCursorState {
                restoreCursor()
            } else if let cursor = mainCursor {
                cursorRow = clamp(cursor.row, 0, rows - 1)
                cursorColumn = clamp(cursor.column, 0, columns - 1)
            }
            mainCursor = nil
            wrapPending = false
        }
    }

    private func resetScreen() {
        attributes = GuestKitAttributes()
        scrollTop = 0
        scrollBottom = rows - 1
        cursorRow = 0
        cursorColumn = 0
        wrapPending = false
        cursorVisible = true
        applicationCursorKeys = false
        bracketedPaste = false
        autoWrap = true
        savedCursor = nil
        mainGrid = nil
        mainCursor = nil
        grid = Self.blankGrid(columns: columns, rows: rows, attributes: GuestKitAttributes())
    }

    private func finishOSC() {
        let text = String(decoding: oscBuffer, as: UTF8.self)
        oscBuffer.removeAll(keepingCapacity: true)
        let parts = text.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        guard let command = parts.first, command == "0" || command == "2" else { return }
        let value = parts.count > 1 ? String(parts[1]) : ""
        title = String(value.prefix(120))
    }

    // MARK: SGR

    private func selectGraphicRendition() {
        guard !csiParameters.isEmpty else {
            attributes = GuestKitAttributes()
            return
        }
        var index = 0
        while index < csiParameters.count {
            let raw = csiParameters[index]
            let code = raw < 0 ? 0 : raw
            switch code {
            case 0:
                attributes = GuestKitAttributes()
            case 1:
                attributes.bold = true
            case 2:
                attributes.dim = true
            case 3:
                attributes.italic = true
            case 4:
                attributes.underline = true
            case 7:
                attributes.reversed = true
            case 8:
                // 隐藏：简化为暗淡，不实现真隐藏
                attributes.dim = true
            case 21, 22:
                attributes.bold = false
                attributes.dim = false
            case 23:
                attributes.italic = false
            case 24:
                attributes.underline = false
            case 25, 27:
                attributes.reversed = false
            case 30...37:
                attributes.foreground = .palette(UInt8(code - 30))
            case 39:
                attributes.foreground = .default
            case 40...47:
                attributes.background = .palette(UInt8(code - 40))
            case 49:
                attributes.background = .default
            case 90...97:
                attributes.foreground = .palette(UInt8(code - 90 + 8))
            case 100...107:
                attributes.background = .palette(UInt8(code - 100 + 8))
            case 38, 48:
                let isForeground = code == 38
                if index + 1 < csiParameters.count {
                    let mode = csiParameters[index + 1]
                    if mode == 5, index + 2 < csiParameters.count {
                        let value = UInt8(clamping: max(0, csiParameters[index + 2]))
                        let color = GuestKitColor.palette(value)
                        if isForeground { attributes.foreground = color } else { attributes.background = color }
                        index += 2
                    } else if mode == 2, index + 4 < csiParameters.count {
                        let red = UInt8(clamping: max(0, csiParameters[index + 2]))
                        let green = UInt8(clamping: max(0, csiParameters[index + 3]))
                        let blue = UInt8(clamping: max(0, csiParameters[index + 4]))
                        let color = GuestKitColor.rgb(red, green, blue)
                        if isForeground { attributes.foreground = color } else { attributes.background = color }
                        index += 4
                    }
                }
            default:
                break
            }
            index += 1
        }
    }

    // MARK: 工具

    private static func blankLine(columns: Int, attributes: GuestKitAttributes) -> [GuestKitCell] {
        Array(repeating: GuestKitCell(attributes: attributes), count: columns)
    }

    private static func blankGrid(columns: Int, rows: Int, attributes: GuestKitAttributes) -> [[GuestKitCell]] {
        Array(repeating: blankLine(columns: columns, attributes: attributes), count: rows)
    }
}

// MARK: - 一次性命令：输出缓冲 / 退出码扫描 / 脚本构造（纯 Swift，两种构建都编译）

/// `Tests/GuestKit/CommandCheck.swift` 单独覆盖这里的全部逻辑；不依赖 SwiptermKit / UIKit。

/// 命令工作目录的校验与 shell 引用。
///
/// 只接受绝对路径：既避免 `cd` 把 `-foo` 这样的名字当成选项，也避免 AI 传 `~` 或相对路径时
/// 落到意料之外的目录（例如登录 shell 的默认目录）。目录本身原样交给
/// `runtime.login(user:on:workingDirectory:command:environment:)`；脚本里只用单引号引用，
/// **绝不拼进用户命令字符串**，所以目录名里有空格、引号、`$`、`;` 都不会改变执行语义。
enum GuestKitCommandDirectory {
    static let fallback = "/root"
    static let maxBytes = 1024

    enum Resolution: Equatable {
        case ok(String)
        case invalid(String)
    }

    /// 规范化：去首尾空白、折叠重复斜杠、去掉 `.` 组件、去掉末尾斜杠；空字符串回到 `/root`。
    static func resolve(_ raw: String) -> Resolution {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .ok(fallback) }
        let bytes = Array(trimmed.utf8)
        if bytes.count > maxBytes {
            return .invalid("工作目录过长（\(bytes.count) 字节，上限 \(maxBytes) 字节）")
        }
        if bytes.contains(0) { return .invalid("工作目录含 NUL 字符，无法使用") }
        for value in bytes where value < 0x20 || value == 0x7F {
            return .invalid("工作目录含控制字符（换行、制表符等），无法使用")
        }
        guard bytes.first == UInt8(ascii: "/") else {
            return .invalid("工作目录必须是绝对路径（以 / 开头，不支持 ~ 或相对路径）：\(trimmed)")
        }
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if components.contains("..") {
            return .invalid("工作目录不能含 .. 组件：\(trimmed)")
        }
        let cleaned = components.filter { $0 != "." }
        if cleaned.isEmpty { return .ok("/") }
        return .ok("/" + cleaned.joined(separator: "/"))
    }

    /// POSIX 单引号引用：`'` 写成 `'\''`；其余字符（含 `$`、反斜杠、空格、通配符、`;`）在单引号里都是字面量。
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// 交给 `runtime.login(user:on:workingDirectory:command:environment:)` 的一次性脚本。
///
/// 结构（与旧实现一致，只在最前面多了工作目录守卫）：
/// ```
/// set +e; cd '<dir>' 2>/dev/null || { printf '\n%sDIRFAIL\n' '<marker>'; exit 126; }; (
/// <用户命令>
/// ); __lumo_rc=$?; printf '\n%s%s\n' '<marker>' "$__lumo_rc"
/// ```
/// · 用户命令放在子 shell 里：它自己 `exit` 只结束子 shell，退出码照样能被打印出来。
/// · `set +e` 保证命令失败不会让脚本提前结束。
/// · 工作目录进不去时打印 `<marker>DIRFAIL`，由调用方翻译成统一的 `error:` 提示。
enum GuestKitCommandScript {
    static let directoryFailureToken = "DIRFAIL"
    static let directoryFailureExitCode = 126

    static func build(command: String, workingDirectory: String, marker: String) -> String {
        let quotedDirectory = GuestKitCommandDirectory.shellQuote(workingDirectory)
        let quotedMarker = GuestKitCommandDirectory.shellQuote(marker)
        let directoryGuard = "printf '\\n%s\(directoryFailureToken)\\n' \(quotedMarker)"
        return "set +e; cd \(quotedDirectory) 2>/dev/null || { \(directoryGuard); exit \(directoryFailureExitCode); }; (\n\(command)\n); __lumo_rc=$?; printf '\\n%s%s\\n' \(quotedMarker) \"$__lumo_rc\""
    }
}

/// 一次性命令的输出缓冲：上限固定（开头 32 KiB + 结尾 64 KiB 环形缓冲）。
///
/// 旧实现的字节循环每收到一块就 `output.append`，超过 128 KiB 时再 `Data(suffix: 64 KiB)` 重新分配拷贝一次，
/// 每次换行还要把窗口转成 `String`；而且它要求整块输出**刚好以 marker + 退出码结尾**（后面再有任何输出，
/// `Int(...)` 就解析失败 → 读不到退出码）。这里：
/// · 追加是纯 memcpy：开头只收满 32 KiB，其余进 64 KiB 环形缓冲，满了覆盖写入，不再搬移整块、不再反复分配；
/// · 总字节数单独记账，`omittedBytes` 直接用减法，截断提示不需要重新扫描输出。
struct GuestKitCommandOutputBuffer {
    static let defaultHeadLimit = 32 * 1024
    static let defaultTailCapacity = 64 * 1024

    let headLimit: Int
    let tailCapacity: Int
    private(set) var totalBytes = 0
    private(set) var head = Data()
    private var ring: [UInt8] = []
    private var ringStart = 0
    private var ringCount = 0

    init(headLimit: Int = GuestKitCommandOutputBuffer.defaultHeadLimit,
         tailCapacity: Int = GuestKitCommandOutputBuffer.defaultTailCapacity) {
        self.headLimit = max(0, headLimit)
        self.tailCapacity = max(0, tailCapacity)
    }

    /// 保留上限（字节）。
    var limit: Int { headLimit + tailCapacity }
    /// 实际保留的字节数。
    var keptBytes: Int { head.count + ringCount }
    /// 被省略的中间字节数（> 0 表示真的截断了）。
    var omittedBytes: Int { max(0, totalBytes - keptBytes) }
    var isTruncated: Bool { totalBytes > keptBytes }

    /// 结尾缓冲的快照（最多 `tailCapacity` 字节，按时间顺序）。
    var tail: Data {
        guard ringCount > 0, ring.count == tailCapacity, tailCapacity > 0 else { return Data() }
        var data = Data()
        data.reserveCapacity(ringCount)
        let firstPart = min(ringCount, tailCapacity - ringStart)
        data.append(contentsOf: ring[ringStart..<(ringStart + firstPart)])
        if ringCount > firstPart {
            data.append(contentsOf: ring[0..<(ringCount - firstPart)])
        }
        return data
    }

    mutating func append(_ chunk: Data) {
        let count = chunk.count
        guard count > 0 else { return }
        totalBytes += count
        chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            if head.count < headLimit {
                let take = min(headLimit - head.count, count)
                head.append(base, count: take)
                offset = take
            }
            if tailCapacity > 0, count > offset {
                appendTail(base.advanced(by: offset), count: count - offset)
            }
        }
    }

    private mutating func appendTail(_ pointer: UnsafePointer<UInt8>, count: Int) {
        guard tailCapacity > 0, count > 0 else { return }
        if ring.count != tailCapacity {
            ring = [UInt8](repeating: 0, count: tailCapacity)
            ringStart = 0
            ringCount = 0
        }
        var source = pointer
        var remaining = count
        if remaining >= tailCapacity {
            // 单块就超过结尾上限：只有最后 tailCapacity 字节有意义。
            source = source.advanced(by: remaining - tailCapacity)
            remaining = tailCapacity
            ringStart = 0
            ringCount = 0
        }
        var writeIndex = (ringStart + ringCount) % tailCapacity
        if ringCount + remaining > tailCapacity {
            let drop = ringCount + remaining - tailCapacity
            ringStart = (ringStart + drop) % tailCapacity
            ringCount -= drop
            writeIndex = (ringStart + ringCount) % tailCapacity
        }
        let firstPart = min(remaining, tailCapacity - writeIndex)
        ring.withUnsafeMutableBufferPointer { buffer in
            guard let destination = buffer.baseAddress else { return }
            if firstPart > 0 {
                _ = memcpy(destination.advanced(by: writeIndex), source, firstPart)
            }
            if remaining > firstPart {
                _ = memcpy(destination, source.advanced(by: firstPart), remaining - firstPart)
            }
        }
        ringCount += remaining
    }
}

/// 退出码标记扫描器。
///
/// 只看流末尾最多 `scanLimit` 字节：`<marker><退出码>\n` 只有几十字节，所以**不管前面输出了多少、
/// 有没有被截断**，退出码都能读到；每块的扫描代价也是常数（与总输出无关）。
struct GuestKitCommandScanner {
    struct Hit: Equatable {
        enum Payload: Equatable {
            case exitCode(Int)
            case directoryFailure
        }

        let payload: Payload
    }

    static let scanLimit = 2048
    private let marker: [UInt8]
    private(set) var scanned = 0
    private var tail: [UInt8] = []

    init(marker: String) {
        self.marker = Array(marker.utf8)
    }

    /// 喂一块新输出；marker 行完整（含行尾）时返回解析结果，否则返回 nil 继续等下一块。
    mutating func feed(_ chunk: Data) -> Hit? {
        guard !chunk.isEmpty else { return nil }
        scanned += chunk.count
        // Only bytes near this chunk boundary can complete an unfinished marker.
        // A long-lived tiny-output stream should not rescan the last 2 KiB on every byte.
        let overlap = min(Self.scanLimit, marker.count + 20)
        let limit = min(Self.scanLimit, chunk.count + overlap)
        if chunk.count >= limit {
            tail = Array(chunk.suffix(limit))
        } else {
            chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                tail.append(contentsOf: UnsafeBufferPointer(start: base, count: chunk.count))
            }
            if tail.count > limit { tail.removeFirst(tail.count - limit) }
        }
        return detect()
    }

    private func detect() -> Hit? {
        guard !marker.isEmpty, tail.count >= marker.count + 2 else { return nil }
        // 没有行尾就不可能已经收到完整的 marker 行，先做一次常数级的快速排除。
        guard tail.contains(0x0A) || tail.contains(0x0D) else { return nil }
        var index = tail.count - marker.count - 1
        while index >= 0 {
            if (index == 0 || tail[index - 1] == 10 || tail[index - 1] == 13),
               tail[index] == marker[0], matches(at: index), let hit = payload(at: index + marker.count) {
                return hit
            }
            index -= 1
        }
        return nil
    }

    private func matches(at index: Int) -> Bool {
        for offset in 0..<marker.count where tail[index + offset] != marker[offset] {
            return false
        }
        return true
    }

    private func payload(at start: Int) -> Hit? {
        guard start < tail.count else { return nil }
        var end = start
        while end < tail.count, tail[end] != 0x0A, tail[end] != 0x0D, end - start <= 16 { end += 1 }
        guard end < tail.count, end > start, end - start <= 16 else { return nil }
        let text = String(decoding: tail[start..<end], as: UTF8.self)
        if text == GuestKitCommandScript.directoryFailureToken { return Hit(payload: .directoryFailure) }
        guard text.utf8.allSatisfy({ (48...57).contains($0) }), let code = Int(text), code >= 0, code <= 255 else { return nil }
        return Hit(payload: .exitCode(code))
    }
}

/// 截断 / 拼接输出时的 UTF-8 边界处理：只丢掉不完整的多字节序列边界字节，
/// 正文里的非法字节仍交给 `String(decoding:as:)` 做 U+FFFD 替换（不会抛错）。
enum GuestKitUTF8 {
    private static func isContinuation(_ byte: UInt8) -> Bool { byte & 0xC0 == 0x80 }

    /// 去掉末尾不完整的多字节序列（最多 3 字节）。
    static func droppingIncompleteTail(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return data }
        var index = bytes.count - 1
        var continuation = 0
        while index >= 0, continuation < 3, isContinuation(bytes[index]) {
            index -= 1
            continuation += 1
        }
        guard index >= 0 else { return Data() }
        let lead = bytes[index]
        let expected: Int
        if lead < 0x80 {
            expected = 1
        } else if lead >= 0xC2, lead <= 0xDF {
            expected = 2
        } else if lead >= 0xE0, lead <= 0xEF {
            expected = 3
        } else if lead >= 0xF0, lead <= 0xF4 {
            expected = 4
        } else {
            return data
        }
        if bytes.count - index >= expected { return data }
        return Data(bytes[0..<index])
    }

    /// 去掉开头不完整的多字节序列（最多 3 个续字节）：接在别处之后的尾部片段用。
    static func droppingIncompleteHead(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var index = 0
        var skipped = 0
        while index < bytes.count, skipped < 3, isContinuation(bytes[index]) {
            index += 1
            skipped += 1
        }
        if index == 0 { return data }
        if index >= bytes.count { return Data() }
        return Data(bytes[index...])
    }
}

/// 把退出码 + 输出整理成给 AI 的文本：
/// 首行永远是 `exit_code=<n>`；截断时第二行是 `[truncated] …` 提示，正文中间用 `…（中间省略 n 字节）…` 连接；
/// 行尾统一成 `\n`，避免 `\r\n` 浪费 token。
enum GuestKitCommandText {
    static let partialLimit = 2048

    static func normalize(_ text: String) -> String {
        guard text.utf8.contains(13) || text.utf8.contains(0) else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\0", with: "")
    }

    static func truncatedNotice(_ output: GuestKitCommandOutputBuffer) -> String {
        "[truncated] 输出原始 \(output.totalBytes) 字节，超过 \(output.limit) 字节上限：保留开头 \(output.head.count) + 结尾 \(output.tail.count) 字节，省略 \(output.omittedBytes) 字节；需要完整输出请重定向到文件后分段读取。"
    }

    static func render(exitCode: Int, output: GuestKitCommandOutputBuffer, marker: String? = nil) -> String {
        var text = "exit_code=\(exitCode)\n"
        let body: String
        if output.isTruncated {
            text += truncatedNotice(output) + "\n"
            let headText = normalize(String(decoding: GuestKitUTF8.droppingIncompleteTail(output.head), as: UTF8.self))
            let tailText = normalize(String(decoding: GuestKitUTF8.droppingIncompleteHead(output.tail), as: UTF8.self))
            body = headText + "\n…（中间省略 \(output.omittedBytes) 字节）…\n" + tailText
        } else {
            var raw = output.head
            raw.append(output.tail)
            body = normalize(String(decoding: raw, as: UTF8.self))
        }
        // Keep user indentation and trailing spaces. Drop only the wrapper's
        // newline, marker and any login-shell logout lines following the marker.
        if let marker, let line = body.range(of: "\n" + marker,options:.backwards) {
            let content = String(body[..<line.lowerBound])
            return text + content
        }
        return text + body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 超时 / 取消 / 断流时附在 `error:` 行后面的已得输出（只看结尾，最多 `limit` 字节）。
    static func partialSuffix(_ output: GuestKitCommandOutputBuffer, label: String, limit: Int = partialLimit) -> String {
        var raw = output.tail.isEmpty ? output.head : output.tail
        guard !raw.isEmpty else { return "" }
        if raw.count > limit { raw = Data(raw.suffix(limit)) }
        let text = normalize(String(decoding: GuestKitUTF8.droppingIncompleteHead(raw), as: UTF8.self))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        return "\n\(label)（末尾 \(raw.count) 字节）：\n\(text)"
    }
}

// MARK: - 会话（真实引擎版）

#if canImport(SwiptermKit) && LUMO_GUESTKIT

/// 真实会话：只调用 SwiptermKit 的公开 API。
/// 0.2.2026122101 只公开了少数 LinuxError 静态量（ENOENT/ESRCH/EBADF/EBUSY/ENODEV/ENOSPC/EPIPE/ENOTEMPTY）。
/// 其余 errno 用它公开的 `init(rawValue:)` 按数值构造，数值在 Tests/GuestKit/audit.py 里逐条核对。
private enum GuestKitErrno {
    static let EPERM = LinuxError(rawValue: 1)
    static let ENOENT = LinuxError(rawValue: 2)
    static let ESRCH = LinuxError(rawValue: 3)
    static let ENOEXEC = LinuxError(rawValue: 8)
    static let EAGAIN = LinuxError(rawValue: 11)
    static let ENOMEM = LinuxError(rawValue: 12)
    static let EACCES = LinuxError(rawValue: 13)
    static let EBUSY = LinuxError(rawValue: 16)
    static let EINVAL = LinuxError(rawValue: 22)
    static let ENOSYS = LinuxError(rawValue: 38)
    static let ETIMEDOUT = LinuxError(rawValue: 110)
}

/// 同一版 LinuxSignal 只公开 `.kill`；SIGINT 用公开的 `init(rawValue:)` 构造。
private enum GuestKitSignal {
    static let interrupt = LinuxSignal(rawValue: 2)
}

/// 一次 AI 命令的运行状态。只在主线程读写（超时任务也是 @MainActor），所以不需要锁；
/// 标记成 @unchecked Sendable 只是为了让 `Task {}` 闭包能捕获它而不产生并发告警。
private final class GuestKitCommandRun: @unchecked Sendable {
    let marker: String
    let terminal: LinuxTerminal
    var closed = false
    var timedOut = false
    var killed = false
    var finished = false
    var aborted: String?

    init(marker: String, terminal: LinuxTerminal) {
        self.marker = marker
        self.terminal = terminal
    }
}

/// 终端只关一次：超时任务、引擎关机和正常收尾都可能走到关闭路径。
private func closeCommandTerminal(_ run: GuestKitCommandRun) {
    guard !run.closed else { return }
    run.closed = true
    run.terminal.close()
}

/// 生命周期：start() → 定位根目录 → boot → waitReady(timeout:) → 建终端 → login → 双向收发；
/// shutdown() 关闭终端并让引擎走完自己的关机流程（放后台线程，不卡主线程）。
@MainActor final class GuestKitSession: ObservableObject {
    static let shared = GuestKitSession()

    @Published private(set) var phase: GuestKitPhase = .idle
    @Published private(set) var shell: GuestKitShellState = .none
    /// 启动日志（纯文本，只保留末尾 32 KiB）。
    @Published private(set) var bootLog: String = ""
    /// 根镜像里已安装的内核（`LinuxRootImage.installedKernels(at:)`）；不是「正在运行的内核」。
    @Published private(set) var installedKernels: [String] = []
    @Published private(set) var rootPath: String?
    /// 本次查找过的根目录候选，失败时界面会列出来。
    @Published private(set) var searchedRoots: [String] = []
    /// 是否处于后台暂停状态（vCPU 已 suspend）。
    @Published private(set) var isSuspendedInBackground = false

    var configuration = GuestKitConfiguration()

    /// 终端输出回调（主线程调用），由界面接管。
    var onOutput: ((Data) -> Void)?

    @Published private(set) var jitStatus = "解释执行"
    @Published private(set) var preparingJIT = false
    private let controlQueue = DispatchQueue(label: "lumo.guest.control", qos: .userInitiated)

    // 准备工作只由用户明确触发，不在自动启动或模型调用中触发外部授权。
    func requestJIT(_ enable: Bool) {
        guard !preparingJIT, !phase.isTransitioning, !isStopping, !commandRunning else { return }
        if !enable {
            LinuxRuntime.isJITEnabled = false
            jitStatus = "解释执行"
            return
        }
        preparingJIT = true
        jitStatus = "正在检查本次进程的 JIT 授权…"
        Task {
            let reason = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    if !LinuxRuntime.isJITPrepared { try LinuxRuntime.prepareJIT() }
                    return nil
                } catch { return error.localizedDescription }
            }.value
            let ready = reason == nil && LinuxRuntime.isJITPrepared
            LinuxRuntime.isJITEnabled = ready
            self.jitStatus = ready && LinuxRuntime.isJITEnabled ? "JIT 已就绪并启用" : "仍为解释执行 · \(reason ?? "未获得当前进程授权")"
            self.preparingJIT = false
            self.appendLog("\n\(self.jitStatus)\n")
        }
    }

    private var runtime: LinuxRuntime?
    private var terminal: LinuxTerminal?
    private var process: LinuxProcess?
    private var bootTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?
    private var exitTask: Task<Void, Never>?
    private var backgroundStopTask: Task<Void, Never>?
    private var pendingOutput = Data()
    /// 正在执行的 AI 命令（一次只允许一个；独立 PTY，不占交互终端）。
    @Published private(set) var commandRunning = false
    private var commandRun: GuestKitCommandRun?
    /// 启动等待者（phase 变化 / 截止时间 / 取消都会叫醒）。
    private var phaseWaiters: [UUID: CheckedContinuation<GuestKitPhase, Never>] = [:]
    private var terminalSize = (columns: UInt16(80), rows: UInt16(24))
    private var isPaused = false
    private var isStopping = false

    private static let bootLogLimit = 32 * 1024
    private static let pendingOutputLimit = 64 * 1024

    private init() {}

    /// 引擎是否占着一台已启动的虚拟机（界面用来决定要不要显示「卸载」）。
    var isEngineRunning: Bool { runtime != nil }

    // MARK: 对外操作

    /// 从「文件」选择的目录导入为 App 管理的 GuestKit/root。
    /// 只接受包含 swipterm.json(version=2) 和 root.ext4 的完整根目录，拒绝裸镜像文件。
    func importRoot(from source: URL) async -> String {
        guard !phase.isTransitioning, runtime == nil else { return "引擎正在运行或启动，请先关机后再导入。" }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return "选择的不是目录。请选择包含 swipterm.json 和 root.ext4 的 GuestKit 根目录。"
        }
        let diagnosis = GuestKitRootLocator.diagnose(source)
        guard diagnosis.hasPrefix("目录结构完整") else {
            return "目录不是可用的 GuestKit 根镜像：\(diagnosis)"
        }
        let destination = GuestKitRootLocator.defaultRoot
        if FileManager.default.fileExists(atPath: destination.path) {
            return "App 内已有根镜像，请先在「引擎信息」中卸载后再导入。"
        }
        let parent = destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".root-import-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: staging)
            try FileManager.default.moveItem(at: staging, to: destination)
            UserDefaults.standard.set(destination.path, forKey: "guestkit.rootPath")
            return "根镜像已导入：\(destination.lastPathComponent)。现在可以启动 Linux 引擎。"
        } catch {
            try? FileManager.default.removeItem(at: staging)
            return "导入失败：\(error.localizedDescription)"
        }
    }

    /// 启动（或重新启动）引擎。已经就绪且 shell 在跑时什么也不做。
    func start() {
        if phase.isTransitioning || preparingJIT || isStopping { return }
        if runtime != nil, phase.isReady {
            if shell != .running { reopenShell() }
            return
        }
        bootTask?.cancel()
        setPhase(.preparing)
        bootTask = Task { [weak self] in await self?.boot() }
    }

    /// AI 专用命令：独立短命 PTY + 一次性登录进程。不读交互 shell 的字节流（Agent 与终端 UI 不抢 `read()`），
    /// 也不留常驻 shell：每条命令结束即回收，宿主只保留那一台已经就绪的虚拟机。
    ///
    /// 返回文本约定（工具层 / AI 共用）：
    /// · 正常结束：首行 `exit_code=<n>`，随后是命令输出；输出超上限时第二行是 `[truncated] …` 截断提示。
    /// · 一切失败（参数非法、未就绪、超时、取消、断流、工作目录进不去）都以 `error:` 开头。
    /// · 超时 / 取消 / 引擎关机都会先 SIGINT、宽限后再 SIGKILL，并把已拿到的输出带回 `error:` 文本后面。
    /// · `workingDirectory` 只走 `runtime.login` 的 `workingDirectory:` 形参与脚本里单引号引用的 `cd`，
    ///   **不拼进用户命令字符串**；默认 `/root`。
    func executeCommand(_ command: String, timeout: TimeInterval = 60, workingDirectory: String = "/root") async -> String {
        if Task.isCancelled { return "error: GuestKit 命令已取消" }
        if !phase.isReady {
            if preparingJIT { return "error: JIT 正在准备，请稍后重试。" }
            if isStopping { return "error: GuestKit 正在关机，请稍后再试。" }
            // 由 AI 明确调用时只做一次有界启动等待；已经在启动（界面或其它调用触发的）就一起等这一次，
            // 不重复开机，也不取消别人发起的启动。
            if !phase.isTransitioning { start() }
            let deadline = Date().addingTimeInterval(configuration.readyTimeoutSeconds)
            while !phase.isReady {
                if Task.isCancelled { return "error: 等待 GuestKit 启动时操作已取消" }
                if isStopping || !phase.isTransitioning { break }
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { break }
                _ = await waitForPhaseEvent(timeout: remaining)
            }
        }
        guard phase.isReady else {
            if Task.isCancelled { return "error: 等待 GuestKit 启动时操作已取消" }
            switch phase {
            case .failed(let message):
                return "error: GuestKit 启动失败：\(Self.firstLine(message))；请打开 GuestKit 终端查看启动日志。"
            case .stopped(let message):
                return "error: GuestKit 已停止：\(Self.firstLine(message))；请重新启动后再试。"
            default:
                return "error: GuestKit 启动没有在 \(Int(configuration.readyTimeoutSeconds)) 秒内就绪，请打开 GuestKit 终端查看启动日志。"
            }
        }
        guard let runtime else { return "error: GuestKit Linux 引擎状态异常" }
        if preparingJIT { return "error: JIT 正在准备，请稍后重试。" }
        if isStopping { return "error: GuestKit 正在关机，请稍后再试。" }
        if isPaused || isSuspendedInBackground {
            return "error: GuestKit 在后台已暂停（vCPU 已冻结），回到前台并恢复后再执行命令。"
        }
        guard !Task.isCancelled else { return "error: 操作已取消" }
        if commandRunning { return "error: 已有一个 GuestKit 命令正在执行；请等待其结束。" }
        let clean = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 4096, !clean.utf8.contains(0) else {
            return "error: 命令为空、超过 4096 字节或含非法字符"
        }
        let directory: String
        switch GuestKitCommandDirectory.resolve(workingDirectory) {
        case .ok(let resolved): directory = resolved
        case .invalid(let reason): return "error: \(reason)"
        }
        let safeTimeout = timeout.isFinite ? max(1, min(timeout, 300)) : 60
        let marker = "__LUMO_GUESTKIT_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))__"
        let size = LinuxTerminal.Size(columns: 160, rows: 48)
        let commandTerminal: LinuxTerminal
        do { commandTerminal = try runtime.makeTerminal(size: size) }
        catch { return "error: 无法创建 GuestKit 命令 PTY：\(Self.describe(error))" }
        let run = GuestKitCommandRun(marker: marker, terminal: commandTerminal)
        commandRun = run
        commandRunning = true
        var timeoutTask: Task<Void, Never>?
        defer {
            timeoutTask?.cancel()
            run.finished = true
            if commandRun === run {
                commandRun = nil
                commandRunning = false
            }
            closeCommandTerminal(run)
        }
        let script = GuestKitCommandScript.build(command: clean, workingDirectory: directory, marker: marker)
        let process: LinuxProcess
        do {
            process = try await loginForCommand(runtime: runtime,
                                                terminal: commandTerminal,
                                                workingDirectory: directory,
                                                command: script)
        } catch {
            if Task.isCancelled { return "error: 启动 GuestKit 命令时操作已取消" }
            return "error: 无法在 \(directory) 启动一次性 GuestKit 命令：\(Self.describe(error))"
        }
        timeoutTask = Task { @MainActor [weak self] in
            var wait = safeTimeout
            while wait > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) } catch { return }
                guard let self, self.commandRun === run, !run.finished else { return }
                // 后台冻结（vCPU 已 suspend）期间不计超时：回到前台恢复后再给 1 秒宽限，避免把冻结算成命令慢。
                if self.isPaused || self.isSuspendedInBackground {
                    wait = 1
                    continue
                }
                break
            }
            guard let self, self.commandRun === run, !run.finished else { return }
            run.timedOut = true
            try? process.send(GuestKitSignal.interrupt)
            do { try await Task.sleep(nanoseconds: 400_000_000) } catch { closeCommandTerminal(run); return }
            guard !run.finished else { return }
            run.killed = true
            try? process.send(LinuxSignal.kill)
            closeCommandTerminal(run)   // 把 read() 从挂起里放出来
        }
        // 字节循环：只做「追加到定长缓冲」+「尾部 2 KiB 扫 marker」，不重编码整块输出；
        // 因此输出几十 MB 之后退出码仍然可靠，扫描代价与总输出无关。
        var output = GuestKitCommandOutputBuffer()
        var scanner = GuestKitCommandScanner(marker: marker)
        var hit: GuestKitCommandScanner.Hit?
        while !Task.isCancelled {
            guard let chunk = await commandTerminal.read() else { break }
            if !chunk.isEmpty {
                output.append(chunk)
                if let found = scanner.feed(chunk) {
                    hit = found
                    break
                }
            }
            if run.aborted != nil || run.killed { break }
        }
        run.finished = true
        timeoutTask?.cancel()
        return await finishCommand(process: process,
                                   run: run,
                                   hit: hit,
                                   output: output,
                                   directory: directory,
                                   safeTimeout: safeTimeout)
    }

    /// 收尾：把「取消 / 引擎关机 / 超时 / 正常退出码 / 断流」翻译成统一格式的文本。
    private func finishCommand(process: LinuxProcess,
                               run: GuestKitCommandRun,
                               hit: GuestKitCommandScanner.Hit?,
                               output: GuestKitCommandOutputBuffer,
                               directory: String,
                               safeTimeout: TimeInterval) async -> String {
        if Task.isCancelled {
            try? process.send(GuestKitSignal.interrupt)
            try? process.send(LinuxSignal.kill)
            return "error: GuestKit 命令已取消，已发送中断与强制终止" + GuestKitCommandText.partialSuffix(output, label: "取消前的输出")
        }
        if let aborted = run.aborted, hit == nil {
            try? process.send(LinuxSignal.kill)
            return "error: \(aborted)" + GuestKitCommandText.partialSuffix(output, label: "中断前的输出")
        }
        if run.timedOut {
            var message = "error: GuestKit 命令超时（\(Int(safeTimeout)) 秒），已尝试中断。请先核对文件和进程状态，不要直接重放。"
            if let hit, case .exitCode(let code) = hit.payload { message += "（命令最终退出码 \(code)）" }
            return message + GuestKitCommandText.partialSuffix(output, label: "超时前的输出")
        }
        if let hit {
            switch hit.payload {
            case .exitCode(let code):
                let result = GuestKitCommandText.render(exitCode: code, output: output, marker:run.marker)
                return code == 0 ? result : "error: " + result
            case .directoryFailure:
                return "error: 工作目录不存在或不可进入：\(directory)；请确认路径后重试（默认 /root）。"
            }
        }
        // Upstream termination waits on an uncancellable continuation. Do not
        // join it on EOF: even a cancelled task group would wait for that child.
        try? process.send(LinuxSignal.kill)
        let message = "error: GuestKit 输出提前结束，未取得退出码；请先核对结果，不要重放有副作用的命令"
        return message + GuestKitCommandText.partialSuffix(output, label: "已捕获的输出")
    }

    /// 一次性登录：客户机刚就绪时可能还拒绝登录（EAGAIN），和交互终端一样按固定间隔重试；其它错误直接抛。
    private func loginForCommand(runtime: LinuxRuntime,
                                 terminal: LinuxTerminal,
                                 workingDirectory: String,
                                 command: String) async throws -> LinuxProcess {
        let environment = ["TERM": "dumb", "LANG": "C.UTF-8", "TZ": TimeZone.current.identifier]
        let attempts = GuestKitConfiguration.loginAttempts
        var lastError: (any Error)?
        for attempt in 0..<attempts {
            if Task.isCancelled { throw CancellationError() }
            do {
                return try await runtime.login(user: configuration.userName,
                                               on: terminal,
                                               workingDirectory: workingDirectory,
                                               command: command,
                                               environment: environment)
            } catch let error as LinuxError where error == GuestKitErrno.EAGAIN {
                lastError = error
                if attempt < attempts - 1 { try await Task.sleep(for: GuestKitConfiguration.loginRetryDelay) }
            } catch { throw error }
        }
        throw lastError ?? LinuxError.ESRCH
    }

    // MARK: 阶段事件（启动等待 / 取消）

    /// 记录一次 phase 变化并叫醒等待者。启动等待是事件驱动的，不再每 200 ms 醒一次轮询。
    private func setPhase(_ newPhase: GuestKitPhase) {
        phase = newPhase
        resumePhaseWaiters()
    }

    /// 等下一次 phase 变化，最多等到 `timeout` 秒；被取消时立刻返回。
    /// 每条路径（phase 变化 / 截止时间 / 取消）都会 resume 对应的 continuation，不会留下悬挂等待。
    private func waitForPhaseEvent(timeout: TimeInterval) async -> GuestKitPhase {
        let current = phase
        if current.isReady || !current.isTransitioning || isStopping { return current }
        let id = UUID()
        let deadlineTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(max(0.02, timeout) * 1_000_000_000)) } catch { return }
            self?.expirePhaseWaiter(id)
        }
        defer { deadlineTask.cancel() }
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<GuestKitPhase, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: current)
                } else {
                    phaseWaiters[id] = continuation
                }
            }
        }, onCancel: { [weak self] in
            // 取消通知可能在任意线程上来：回主线程再叫醒。
            Task { @MainActor in self?.expirePhaseWaiter(id) }
        })
    }

    private func expirePhaseWaiter(_ id: UUID) {
        guard let continuation = phaseWaiters.removeValue(forKey: id) else { return }
        continuation.resume(returning: phase)
    }

    private func resumePhaseWaiters() {
        guard !phaseWaiters.isEmpty else { return }
        let waiting = phaseWaiters
        phaseWaiters.removeAll()
        for (_, continuation) in waiting { continuation.resume(returning: phase) }
    }

    /// 关机：关终端、停泵、让引擎收回客户机并停掉虚拟机。
    func shutdown() async {
        bootTask?.cancel()
        bootTask = nil
        cancelBackgroundStop()
        await stopEngine(reason: "已关机。", finalPhase: .stopped("已关机。"))
    }

    /// 往客户机终端写输入字节（键盘、粘贴、按钮都走这里）。
    func send(_ data: Data) {
        guard let terminal, shell == .running, !data.isEmpty else { return }
        Task { await terminal.write(data) }
    }

    /// Ctrl-C / Ctrl-Z 之类的中断键。
    ///
    /// 正常路径和真终端一样：往客户机 PTY 写 `0x03`，由客户机行规程把它变成前台进程组的 SIGINT，
    /// 这样 `readline`、`vim`、`less` 等自己接管按键的程序也能收到。只有在终端已经关掉、但登录进程
    /// 还在的情况下，才退一步用 `LinuxProcess.send(_:)` 直接给客户机里那个登录进程发 SIGINT。
    /// 注意：0.2.2026122101 的 `send` 没有 `toProcessGroup` 参数，`LinuxSignal` 也只公开 `.kill`，
    /// 所以这里用公开的 `LinuxSignal(rawValue: 2)`（SIGINT = 2）只发给登录进程本身。
    func interrupt() {
        if let terminal, shell == .running {
            Task { await terminal.write(Data([0x03])) }
            return
        }
        if let process {
            do {
                try process.send(GuestKitSignal.interrupt)
            } catch {
                appendLog("发送 SIGINT 失败：\(Self.describe(error))\n")
            }
        }
    }

    /// 界面尺寸变化时调用；会同步给客户机 PTY。
    func resize(columns: Int, rows: Int) {
        let clampedColumns = UInt16(min(max(columns, GuestKitConfiguration.columnRange.lowerBound), GuestKitConfiguration.columnRange.upperBound))
        let clampedRows = UInt16(min(max(rows, GuestKitConfiguration.rowRange.lowerBound), GuestKitConfiguration.rowRange.upperBound))
        guard clampedColumns != terminalSize.columns || clampedRows != terminalSize.rows else { return }
        terminalSize = (columns: clampedColumns, rows: clampedRows)
        terminal?.resize(LinuxTerminal.Size(columns: clampedColumns, rows: clampedRows))
    }

    /// 前台 / 后台切换。
    ///
    /// 退到后台：先 `suspend()` 冻住 vCPU（不关机、不丢会话），并起一个定时器；如果超过
    /// `configuration.backgroundStopDelay` 还在后台，就真正关机把内存还给系统。
    /// 回到前台：取消定时器，还活着就 `resume()`。
    /// 系统内存压力时主动回收 GuestKit 可回收页；不中止客户机，失败/异常稍后自动恢复。
    func reclaimMemoryForPressure() {
        guard let runtime, phase.isReady else { return }
        controlQueue.async { runtime.reclaimMemory() }
    }

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        cancelBackgroundStop()
        guard let runtime else { return }
        isSuspendedInBackground = paused
        if paused { scheduleBackgroundStop() }
        controlQueue.async {
            if paused { runtime.suspend() } else { runtime.resume() }
        }
    }

    /// 起一个后台自动关机定时器；`cancelBackgroundStop()` 或回前台会取消它。
    private func scheduleBackgroundStop() {
        backgroundStopTask?.cancel()
        let seconds = configuration.backgroundStopSeconds
        backgroundStopTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
            } catch {
                return   // 回前台 / 关机 / 重新启动时被取消
            }
            guard !Task.isCancelled, let self, self.isPaused, self.runtime != nil, !self.isStopping else { return }
            self.appendLog("\n在后台停留超过 \(seconds) 秒，自动关机释放内存。\n")
            await self.stopEngine(
                reason: "后台自动关机。",
                finalPhase: .stopped("退到后台超过 \(seconds) 秒，已关机释放内存。")
            )
        }
    }

    private func cancelBackgroundStop() {
        backgroundStopTask?.cancel()
        backgroundStopTask = nil
    }

    /// 卸载根镜像并释放引擎：先关机（引擎要求根目录没被运行的机器占用才允许改），
    /// 再删掉本 App 沙盒里的 GuestKit 根目录，最后清空本会话的状态与日志。
    ///
    /// 只删除 `GuestKitRootLocator.canonicalRoots` 里存在的两个沙盒目录；环境变量或
    /// UserDefaults 指向的外部路径一律不删。返回 nil 表示成功，否则是给界面显示的失败原因。
    func uninstallRoot() async -> String? {
        if phase.isTransitioning { return "引擎正在启动或关机，请等它停下来再卸载。" }
        if runtime != nil || bootTask != nil {
            await stopEngine(reason: "卸载根镜像前先关机。", finalPhase: .stopped("已关机。"))
        }
        let targets = GuestKitRootLocator.uninstallTargets()
        guard !targets.isEmpty else {
            return "本 App 沙盒里没有找到 GuestKit 根目录（\(GuestKitRootLocator.defaultRoot.path)）。"
        }
        var removed: [String] = []
        for url in targets {
            do {
                try FileManager.default.removeItem(at: url)
                removed.append(url.path)
            } catch {
                let message = "删除 \(url.path) 失败：\(error.localizedDescription)"
                appendLog(message + "\n")
                return removed.isEmpty ? message : "已删除部分目录后失败：\(message)"
            }
        }
        if let saved = UserDefaults.standard.string(forKey: "guestkit.rootPath"), !saved.isEmpty {
            let stillExists = FileManager.default.fileExists(atPath: saved)
            if !stillExists { UserDefaults.standard.removeObject(forKey: "guestkit.rootPath") }
        }
        bootLog = ""
        installedKernels = []
        rootPath = nil
        searchedRoots = []
        pendingOutput = Data()
        setPhase(.idle)
        return nil
    }

    /// 登录 shell 退出后，在同一台机器上再开一个登录会话。
    func reopenShell() {
        guard phase.isReady, shell != .running, runtime != nil else { return }
        shell = .none
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.openShell()
            } catch {
                self.appendLog("无法重新打开登录会话：\(Self.describe(error))\n")
                self.shell = .exited(Self.describe(error))
            }
        }
    }

    /// 界面接管输出（补上接管前挂起的输出，最多 64 KiB）。
    func attachOutput(_ sink: @escaping (Data) -> Void) {
        onOutput = sink
        if !pendingOutput.isEmpty {
            let data = pendingOutput
            pendingOutput = Data()
            sink(data)
        }
    }

    func detachOutput() {
        onOutput = nil
    }

    // MARK: 启动

    private func boot() async {
        guard runtime == nil else { return }
        isStopping = false
        setPhase(.preparing)
        shell = .none
        bootLog = ""
        installedKernels = []
        rootPath = nil
        isSuspendedInBackground = false
        pendingOutput = Data()

        if let error = GuestKitRootLocator.installBundledRootIfNeeded() {
            appendLog("内置镜像：\(error)\n")
        }
        let roots = GuestKitRootLocator.candidates()
        searchedRoots = roots.map(\.path)
        let installed = { (url: URL) in LinuxRootImage.isInstalled(at: url) }
        appendLog("""
        == GuestKit 启动诊断 ==
        引擎：\(GuestKitEngineInfo.requirementSummary)
        上游包：\(GuestKitEngineInfo.packageURL) @ \(GuestKitEngineInfo.pinnedVersion)（\(GuestKitEngineInfo.pinnedRevision)）
        执行模式：\(jitStatus)
        资源：\(GuestKitConfiguration.resourcePolicyNote)
        本 App 自己的上限：回看 \(GuestKitVT.scrollbackLimit) 行、启动日志 32 KiB、挂起输出 64 KiB、就绪等待 \(configuration.readyTimeoutSeconds) 秒
        后台策略：退到后台先 suspend，超过 \(configuration.backgroundStopSeconds) 秒自动关机
        初始化方式：\(configuration.initMode == .system ? "运行镜像 /sbin/init（system）" : "不运行镜像 init，由客户机代理直接开登录会话（managed）")
        登录账户：\(configuration.userName)；主机名：\(configuration.hostname)
        根目录候选：
        \(GuestKitRootLocator.report(candidates: roots, installed: installed))
        """)
        appendLog("\n")
        guard let root = roots.first(where: installed) else {
            let report = GuestKitRootLocator.report(candidates: roots, installed: installed)
            setPhase(.failed("""
            没有找到可启动的 GuestKit 根镜像目录。App 首次启动会自动安装内置 Alpine 根镜像；也可以导入一个包含 swipterm.json（version = 2）和 root.ext4 的完整目录。\
            内置镜像使用引擎原生 ARM64 内核，通常不需要 root.ext4 的 /boot 内再放内核；自有镜像可使用已安装内核路线。\
            引擎只能启动这种「根目录」，不能直接挂一个裸 ext4 文件或单独的 Image 文件。

            检查过的位置：
            \(report)
            """))
            return
        }
        rootPath = root.path
        appendLog("根镜像：\(root.path)（\(GuestKitRootLocator.diagnose(root))）\n")

        if !LinuxRuntime.isJITPrepared || !UserDefaults.standard.bool(forKey: "guestkit.preferJIT") {
            LinuxRuntime.isJITEnabled = false
        }
        let config = configuration
        let kernel: LinuxRuntime.Configuration.Kernel
        if config.useNativeKernel {
            kernel = .native(.swipterm)
        } else if let release = config.kernelRelease, !release.isEmpty {
            kernel = .release(release)
        } else {
            kernel = .installed
        }
        let initMode: LinuxRuntime.Configuration.InitMode = config.initMode == .system ? .system : .managed
        // 0.2.2026122101 的 Configuration 形参（顺序/默认值按该标签的 LinuxRuntime.swift）：
        //   root / initMode / kernel / hostname / forwarding / blocksDevicePairing /
        //   consoleOutput / haltHandler / clipboard
        // 这一版唯一能收紧的开关就是 forwarding 与 blocksDevicePairing，两个都显式写成「关」。
        // 内存 / vCPU / 宿主命令目录 / 内核额外参数 / panic 回调这一版都没有，不假装传了。
        let runtimeConfiguration = LinuxRuntime.Configuration(
            root: root,
            initMode: initMode,
            kernel: kernel,
            hostname: config.hostname,
            forwarding: [:],                     // 不转发任何端口
            blocksDevicePairing: true,           // 禁止设备配对
            consoleOutput: { data in
                let text = String(decoding: data, as: UTF8.self)
                Task { @MainActor [weak self] in self?.appendLog(text) }
            },
            haltHandler: { reason in
                Task { @MainActor [weak self] in self?.guestHalted(reason) }
            }
        )
        appendLog("启动：\(config.initMode == .system ? "运行镜像自带 /sbin/init" : "不运行镜像 init，由客户机代理直接开登录会话")；端口转发：无；设备配对：禁止\n")

        do {
            // prepare 在这一版没有默认值，必须显式传；我们不做任何启动前注入。
            let booted = try await LinuxRuntime.boot(runtimeConfiguration, prepare: { _ in })
            guard !Task.isCancelled else {
                await Task.detached(priority: .utility) { booted.shutdown() }.value
                setPhase(.stopped("已取消启动。"))
                return
            }
            runtime = booted
            // 0.2.2026122101 没有 bootedKernel，公开接口也不返回「最终启动了哪个内核」。
            // 只列出根镜像里装了什么，别把列表冒充成正在跑的内核。
            let kernels = (try? LinuxRootImage.installedKernels(at: root)) ?? []
            installedKernels = kernels
            appendLog("根镜像里已安装的内核：\(kernels.isEmpty ? "（列表为空或无法读取）" : kernels.joined(separator: "、"))\n")
            setPhase(.booting("等待客户机就绪"))
            if isPaused {
                // 启动期间 App 已经退到后台：照样冻住 vCPU，并补上后台自动关机定时器。
                controlQueue.async { booted.suspend() }
                isSuspendedInBackground = true
                scheduleBackgroundStop()
            }
            try await booted.waitReady(timeout: config.readyTimeoutSeconds)
            guard !Task.isCancelled else {
                await stopEngine(reason: "已取消启动。", finalPhase: .stopped("已取消启动。"))
                return
            }
            setPhase(.booting("打开登录会话"))
            try await openShell()
            appendLog("登录会话已打开（\(config.userName)@\(config.hostname)，\(terminalSize.columns)×\(terminalSize.rows)）。\n")
        } catch is CancellationError {
            await stopEngine(reason: "已取消启动。", finalPhase: .stopped("已取消启动。"))
        } catch {
            let message = Self.describe(error)
            appendLog("启动失败：\(message)\n")
            await stopEngine(reason: "", finalPhase: .failed(message))
        }
    }

    private func openShell() async throws {
        guard let runtime else { throw LinuxError.ESRCH }
        let size = LinuxTerminal.Size(columns: terminalSize.columns, rows: terminalSize.rows)
        let terminal = try runtime.makeTerminal(size: size)
        // 上游文档：登录会话只从 environment 里保留 TERM / COLORTERM / LANG / LANGUAGE / LC_* / TZ / BROWSER，
        // 其余（HOME、PATH 等）由客户机自己的 /etc/profile 决定。
        let environment = [
            "TERM": "xterm-256color",
            "COLORTERM": "truecolor",
            "LANG": "C.UTF-8",
            "TZ": TimeZone.current.identifier,
        ]
        var started: LinuxProcess?
        var lastError: (any Error)?
        let attempts = GuestKitConfiguration.loginAttempts
        for attempt in 0..<attempts {
            do {
                started = try await runtime.login(user: configuration.userName, on: terminal, environment: environment)
                lastError = nil
                break
            } catch let error as LinuxError where error == GuestKitErrno.EAGAIN {
                // 客户机还没允许登录（/etc/passwd 还没就绪一类），按固定间隔重试。
                lastError = error
                if attempt < attempts - 1 { try? await Task.sleep(for: GuestKitConfiguration.loginRetryDelay) }
            } catch {
                lastError = error
                break
            }
        }
        guard let started else {
            terminal.close()
            throw lastError ?? LinuxError.ESRCH
        }
        self.terminal = terminal
        self.process = started
        shell = .running
        phase = .ready
        resumePhaseWaiters()

        let initial = pendingOutput
        if !initial.isEmpty, let sink = onOutput {
            pendingOutput = Data()
            sink(initial)
        }

        pumpTask?.cancel()
        pumpTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let data = await terminal.read() else { break }
                guard let self else { break }
                self.deliver(data)
            }
            self?.shellStreamEnded()
        }
        exitTask?.cancel()
        exitTask = Task { [weak self] in
            let termination = await started.termination
            guard let self, self.process === started else { return }
            self.shellExited(termination)
        }
    }

    // MARK: 输出 / 输入回调

    private func deliver(_ data: Data) {
        guard !data.isEmpty else { return }
        if let sink = onOutput {
            sink(data)
        } else {
            pendingOutput.append(data)
            if pendingOutput.count > Self.pendingOutputLimit {
                pendingOutput = Data(pendingOutput.suffix(Self.pendingOutputLimit / 2))
            }
        }
    }

    private func shellExited(_ termination: LinuxProcess.Termination) {
        finishShell(Self.describe(termination))
    }

    private func shellStreamEnded() {
        guard shell == .running else { return }
        finishShell("终端输出已结束。")
    }

    private func finishShell(_ description: String) {
        pumpTask?.cancel()
        pumpTask = nil
        exitTask?.cancel()
        exitTask = nil
        terminal?.close()
        terminal = nil
        process = nil
        shell = .exited(description)
    }

    // MARK: 引擎事件

    private func guestHalted(_ reason: LinuxRuntime.HaltReason) {
        guard runtime != nil, !phase.isTransitioning || phase.isReady else { return }
        let message: String
        switch reason {
        case .powerOff:
            message = "客户机已关机。"
        case .reboot:
            message = "客户机请求重启；本次会话已停止，请重新启动。"
        case .exited(let termination):
            message = termination.map { "客户机 init 已退出（\(Self.describe($0))）。" } ?? "客户机 init 已退出。"
        }
        Task { [weak self] in
            await self?.stopEngine(reason: message, finalPhase: .stopped(message))
        }
    }

    /// 停终端、停泵、停引擎。关机流程在后台线程等待，不占用主线程。
    /// 重入（例如客户机停机与启动失败同时发生）时只让第一次调用决定最终状态。
    private func stopEngine(reason: String, finalPhase: GuestKitPhase) async {
        guard !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        cancelBackgroundStop()
        // 正在跑的 AI 命令走的是独立 PTY：先打标记并关掉它的终端，让 executeCommand 立刻带着原因返回，
        // 而不是等引擎 shutdown 期间读到半截输出。
        if let active = commandRun {
            active.aborted = "GuestKit 引擎已关机（\(reason.isEmpty ? "会话停止" : Self.firstLine(reason))），正在执行的命令被中断"
            closeCommandTerminal(active)
        }
        pumpTask?.cancel()
        pumpTask = nil
        exitTask?.cancel()
        exitTask = nil
        terminal?.close()
        terminal = nil
        process = nil
        shell = .none
        isPaused = false
        isSuspendedInBackground = false
        let running = runtime
        runtime = nil
        if let running {
            setPhase(.booting("正在关机…"))
            // 上游 shutdown() 会阻塞等到虚拟机真的停下来，所以放到后台线程。
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                controlQueue.async { running.shutdown(); done.resume() }
            }
        }
        setPhase(finalPhase)
        if !reason.isEmpty { appendLog("\n\(reason)\n") }
    }

    // MARK: 诊断文本

    private func appendLog(_ text: String) {
        guard !text.isEmpty else { return }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        bootLog += normalized
        if bootLog.utf8.count > Self.bootLogLimit {
            let tail = Data(bootLog.utf8).suffix(Self.bootLogLimit / 2)
            bootLog = "…\n" + String(decoding: tail, as: UTF8.self)
        }
    }

    /// 只取第一行、截到 160 字符：把 phase 里的长文案塞进一行 error 里时用。
    static func firstLine(_ text: String, limit: Int = 160) -> String {
        let line = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    static func describe(_ termination: LinuxProcess.Termination) -> String {
        switch termination {
        case .exited(let code):
            return "退出码 \(code)"
        case .signaled(let signal):
            return "被信号 \(signal.rawValue) 终止"
        }
    }

    static func describe(_ error: any Error) -> String {
        if let error = error as? LinuxRuntime.KernelUnavailableError {
            // 0.2.2026122101 的 KernelUnavailableError 只公开 errorDescription（reason 是 internal），
            // 未装内核时上游文案是 "No kernel is installed in the root."。
            let text = error.errorDescription ?? ""
            if text.lowercased().contains("no kernel is installed") {
                return "根镜像没有可用内核：内置镜像使用 Swipterm 原生内核；自有镜像请在 root.ext4 中安装受支持的 ARM64 内核。"
            }
            return "没有可启动的内核：" + (text.isEmpty ? "上游没有给出原因。" : text)
        }
        if let error = error as? LinuxError {
            switch error.rawValue {
            case GuestKitErrno.ENOENT.rawValue:
                return "根镜像不完整（缺 swipterm.json 或 root.ext4），或指定的内核 / 账户不存在。"
            case GuestKitErrno.EBUSY.rawValue:
                return "这个根镜像正被另一个运行中的会话占用；同一个根目录只能同时启动一次。"
            case GuestKitErrno.EACCES.rawValue, GuestKitErrno.EPERM.rawValue:
                return "没有读取根镜像的权限。"
            case GuestKitErrno.ENOMEM.rawValue:
                return "内存不足，虚拟机拿不到所需内存；这个版本不能调低内存上限，只能先释放设备内存再试。"
            case GuestKitErrno.ENOEXEC.rawValue:
                return "镜像里的内核无法启动：需要小端、4K 页的 ARM64 内核镜像。"
            case GuestKitErrno.EINVAL.rawValue:
                return "启动参数无效（例如指定的内核版本不存在）。"
            case GuestKitErrno.ESRCH.rawValue:
                return "客户机 init 已退出，机器已停止。"
            case GuestKitErrno.ETIMEDOUT.rawValue:
                return "等待客户机就绪超时；镜像可能卡在启动阶段。"
            case GuestKitErrno.EAGAIN.rawValue:
                return "客户机还没允许登录；稍后再试。"
            case GuestKitErrno.ENOSYS.rawValue:
                return "镜像里的客户机代理不支持「就绪通知」能力，无法确认登录环境何时可用。"
            case 125:
                // ECANCELED：关机时等待就绪会被取消；LinuxError 里没有这个名字（连 internal 都没有）。
                return "虚拟机正在关机，等待就绪的操作被取消了。"
            default:
                return "引擎错误：\(error.errorDescription ?? "Linux 错误")（errno \(error.rawValue)）"
            }
        }
        if error is CancellationError { return "操作已取消。" }
        return error.localizedDescription
    }
}

#else

/// 没有真实引擎时的同名空壳：界面不会用它，但保留入口，调用方在两种构建下能写同一套代码。
@MainActor final class GuestKitSession: ObservableObject {
    static let shared = GuestKitSession()

    @Published private(set) var phase: GuestKitPhase = .unavailable(GuestKitEngineInfo.requirementSummary)
    @Published private(set) var shell: GuestKitShellState = .none
    @Published private(set) var bootLog: String = ""
    /// 根镜像里已安装的内核（`LinuxRootImage.installedKernels(at:)`）；不是「正在运行的内核」。
    @Published private(set) var installedKernels: [String] = []
    @Published private(set) var rootPath: String?
    @Published private(set) var searchedRoots: [String] = []
    @Published private(set) var isSuspendedInBackground = false

    /// JIT 面板（Views/GuestKitTerminal.swift 的 GuestJITOptions）必须能读到这几个属性，
    /// 否则普通构建（没有 SwiptermKit）会编译不过。
    @Published private(set) var jitStatus = "未链接 GuestKit 引擎，JIT 不可用"
    @Published private(set) var preparingJIT = false

    var configuration = GuestKitConfiguration()
    var onOutput: ((Data) -> Void)?

    private init() {}

    /// 没有引擎时永远不占虚拟机，也不会有命令在跑。
    var isEngineRunning: Bool { false }
    var commandRunning: Bool { false }

    func requestJIT(_ enable: Bool) {
        jitStatus = enable
            ? "当前构建没有链接 GuestKit Linux 引擎，JIT 无法启用。"
            : "未链接 GuestKit 引擎，JIT 不可用"
    }
    func start() {}
    func shutdown() async {}
    /// 与真实引擎版保持同一签名（新增的 workingDirectory 也必须有默认值）。
    func executeCommand(_ command: String, timeout: TimeInterval = 60, workingDirectory: String = "/root") async -> String {
        "error: 当前构建没有链接 GuestKit Linux 引擎"
    }
    func importRoot(from source: URL) async -> String {
        "当前构建未链接 GuestKit Linux 引擎。"
    }
    func reclaimMemoryForPressure() {}
    func send(_ data: Data) {}
    func interrupt() {}
    func resize(columns: Int, rows: Int) {}
    func setPaused(_ paused: Bool) {}
    func reopenShell() {}

    /// 没有引擎就没有可卸载的镜像；不碰磁盘，直接说明原因。
    func uninstallRoot() async -> String? {
        "这个构建没有编译真实引擎，卸载入口不会删除任何文件。需要卸载请先在文件 App 里确认目录，再走系统存储管理。"
    }

    func attachOutput(_ sink: @escaping (Data) -> Void) {
        onOutput = sink
    }

    func detachOutput() {
        onOutput = nil
    }
}

#endif
