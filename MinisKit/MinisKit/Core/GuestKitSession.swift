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
//  边界（与任务约定一致）：
//    · 只用公开接口：LinuxRuntime / LinuxConfiguration(boot) / waitReady / makeTerminal /
//      login / LinuxTerminal / LinuxProcess / LinuxRootImage.isInstalled。
//    · 非 JIT：从不调用 prepareJIT，启动前还把全局开关按到 false；引擎默认就走解释器。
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
            return "已接入真实引擎（公开接口、非 JIT）。"
        case .flagMissing:
            return "已找到 SwiptermKit 包，但未定义 LUMO_GUESTKIT 编译旗标，真实引擎代码不参与编译。"
        case .packageMissing:
            return "未找到 SwiptermKit 包，真实引擎代码不参与编译。"
        }
    }
}

// MARK: - 启动参数（含资源上限）

/// 启动参数。所有数值都有硬上限，不随设备内存自动放大。
struct GuestKitConfiguration: Sendable {
    enum InitMode: Sendable {
        /// 不运行镜像自带 init，由客户机代理直接开登录会话（对任意导入镜像最稳，默认）。
        case managed
        /// 运行镜像里的 /sbin/init（镜像本身是可正常开机的系统时才用）。
        case system
    }

    static let rootRelativePath = "GuestKit/root"
    /// 与上游引擎一致的内存下限（引擎默认值的最小值也是 256 MiB）。
    static let memoryRange: ClosedRange<UInt64> = 256...2048
    static let cpuRange: ClosedRange<Int> = 1...4
    static let columnRange: ClosedRange<Int> = 2...400
    static let rowRange: ClosedRange<Int> = 2...200

    var initMode: InitMode = .managed
    /// 客户机 /etc/passwd 里的账户；不存在会得到明确的 ENOENT 提示。
    var userName: String = "root"
    var hostname: String = "guestkit"
    /// 指定镜像里已安装的内核 release；nil 表示让引擎挑最合适的一个。
    var kernelRelease: String?
    var memoryMiB: UInt64 = 512
    var cpuCount: Int = 2
    var readyTimeout: Duration = .seconds(180)
    var loginTimeout: Duration = .seconds(30)

    /// 传给引擎的内存字节数（钳到 256–2048 MiB）。
    var memoryBytes: UInt64 {
        min(max(memoryMiB, Self.memoryRange.lowerBound), Self.memoryRange.upperBound) << 20
    }

    /// 传给引擎的 vCPU 数（钳到 1–4）。
    var cpus: Int {
        min(max(cpuCount, Self.cpuRange.lowerBound), Self.cpuRange.upperBound)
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

    /// 目录形态自检（纯文件检查，不启动引擎）。
    /// 目录内两个文件名是上游引擎公开的根目录格式约定；是否真正可启动始终以
    /// LinuxRootImage.isInstalled(at:) 为准。
    static func diagnose(_ root: URL) -> String {
        let fileManager = FileManager.default
        var notes: [String] = []
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return "目录不存在"
        }
        let metadata = root.appendingPathComponent("swipterm.json")
        if let data = try? Data(contentsOf: metadata),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let version = (object["version"] as? NSNumber)?.intValue ?? -1
            if version != 2 {
                notes.append("元数据 version=\(version)（需要 2）")
            }
        } else {
            notes.append("缺少可读的元数据 swipterm.json")
        }
        let disk = root.appendingPathComponent("root.ext4")
        if let attributes = try? fileManager.attributesOfItem(atPath: disk.path),
           let size = attributes[.size] as? NSNumber {
            if size.int64Value <= 0 {
                notes.append("root.ext4 是空文件")
            }
        } else {
            notes.append("缺少 root.ext4")
        }
        return notes.isEmpty ? "目录结构完整" : notes.joined(separator: "；")
    }
}

// MARK: - 会话状态（两种构建共用）

enum GuestKitPhase: Equatable {
    case idle
    case preparing
    /// 正在启动 / 正在关机，附带当前步骤。
    case booting(String)
    /// 引擎已就绪，登录会话已打开，附带启动的内核 release。
    case ready(kernel: String)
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
    let maxScrollbackLines = 400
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

// MARK: - 会话（真实引擎版）

#if canImport(SwiptermKit) && LUMO_GUESTKIT

/// 真实会话：只调用 SwiptermKit 的公开 API。
/// 生命周期：start() → 定位根目录 → boot → waitReady(.login) → 建终端 → login → 双向收发；
/// shutdown() 关闭终端并让引擎走完自己的关机流程（放后台线程，不卡主线程）。
@MainActor final class GuestKitSession: ObservableObject {
    static let shared = GuestKitSession()

    @Published private(set) var phase: GuestKitPhase = .idle
    @Published private(set) var shell: GuestKitShellState = .none
    /// 启动日志（纯文本，只保留末尾 32 KiB）。
    @Published private(set) var bootLog: String = ""
    @Published private(set) var kernelRelease: String?
    @Published private(set) var rootPath: String?
    /// 本次查找过的根目录候选，失败时界面会列出来。
    @Published private(set) var searchedRoots: [String] = []

    var configuration = GuestKitConfiguration()

    /// 终端输出回调（主线程调用），由界面接管。
    var onOutput: ((Data) -> Void)?

    private var runtime: LinuxRuntime?
    private var terminal: LinuxTerminal?
    private var process: LinuxProcess?
    private var bootTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?
    private var exitTask: Task<Void, Never>?
    private var pendingOutput = Data()
    private var terminalSize = (columns: UInt16(80), rows: UInt16(24))
    private var isPaused = false
    private var isStopping = false

    private static let bootLogLimit = 32 * 1024
    private static let pendingOutputLimit = 64 * 1024

    private init() {}

    // MARK: 对外操作

    /// 启动（或重新启动）引擎。已经就绪且 shell 在跑时什么也不做。
    func start() {
        if phase.isTransitioning { return }
        if runtime != nil, phase.isReady {
            if shell != .running { reopenShell() }
            return
        }
        bootTask?.cancel()
        phase = .preparing
        bootTask = Task { [weak self] in await self?.boot() }
    }

    /// 关机：关终端、停泵、让引擎收回客户机并停掉虚拟机。
    func shutdown() async {
        bootTask?.cancel()
        bootTask = nil
        await stopEngine(reason: "已关机。", finalPhase: .stopped("已关机。"))
    }

    /// 往客户机终端写输入字节（键盘、粘贴、按钮都走这里）。
    func send(_ data: Data) {
        guard let terminal, !data.isEmpty else { return }
        Task { await terminal.write(data) }
    }

    /// 界面尺寸变化时调用；会同步给客户机 PTY。
    func resize(columns: Int, rows: Int) {
        let clampedColumns = UInt16(min(max(columns, GuestKitConfiguration.columnRange.lowerBound), GuestKitConfiguration.columnRange.upperBound))
        let clampedRows = UInt16(min(max(rows, GuestKitConfiguration.rowRange.lowerBound), GuestKitConfiguration.rowRange.upperBound))
        guard clampedColumns != terminalSize.columns || clampedRows != terminalSize.rows else { return }
        terminalSize = (columns: clampedColumns, rows: clampedRows)
        terminal?.resize(LinuxTerminal.Size(columns: clampedColumns, rows: clampedRows))
    }

    /// App 退到后台时暂停 vCPU，回前台再恢复（不关机，不丢会话）。
    func setPaused(_ paused: Bool) {
        guard let runtime, isPaused != paused else { return }
        isPaused = paused
        if paused { runtime.suspend() } else { runtime.resume() }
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
        phase = .preparing
        shell = .none
        bootLog = ""
        kernelRelease = nil
        rootPath = nil
        pendingOutput = Data()

        let roots = GuestKitRootLocator.candidates()
        searchedRoots = roots.map(\.path)
        guard let root = roots.first(where: { LinuxRootImage.isInstalled(at: $0) }) else {
            let report = roots.map { "· \($0.path) — \(GuestKitRootLocator.diagnose($0))" }.joined(separator: "\n")
            phase = .failed("""
            没有找到已导入的根镜像目录。需要一个由上游引擎的公开接口（LinuxRootImageBuilder / LinuxRootImage.install / export）装好的根目录：\
            目录里有 swipterm.json（version = 2）和 root.ext4，并且 root.ext4 的 /boot 里装有小端、4K 页的 ARM64 内核。\
            引擎只能启动这种「根目录」，不能直接挂一个裸 ext4 文件或单独的 Image 文件。

            检查过的位置：
            \(report)
            """)
            return
        }
        rootPath = root.path
        appendLog("根镜像：\(root.path)\n")

        // 非 JIT：本 App 从不调用 prepareJIT；这里再把全局开关按到 false，确保只走解释器。
        LinuxRuntime.isJITEnabled = false

        let config = configuration
        let kernel: LinuxRuntime.Configuration.Kernel
        if let release = config.kernelRelease, !release.isEmpty {
            kernel = .release(release)
        } else {
            kernel = .installed
        }
        let initMode: LinuxRuntime.Configuration.InitMode = config.initMode == .system ? .system : .managed
        let runtimeConfiguration = LinuxRuntime.Configuration(
            root: root,
            initMode: initMode,
            kernel: kernel,
            hostname: config.hostname,
            hostCommandsDirectory: nil,          // 不向客户机暴露任何宿主命令目录
            memorySize: config.memoryBytes,      // 显式内存上限
            cpuCount: config.cpus,               // 显式 vCPU 上限
            extraKernelArguments: nil,
            consoleOutput: { data in
                let text = String(decoding: data, as: UTF8.self)
                Task { @MainActor [weak self] in self?.appendLog(text) }
            },
            panicHandler: { message in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    Task { await self.stopEngine(reason: "内核 panic：\(message)", finalPhase: .failed("内核 panic：\(message)")) }
                }
            },
            haltHandler: { reason in
                Task { @MainActor [weak self] in self?.guestHalted(reason) }
            }
        )
        appendLog("启动：\(config.initMode == .system ? "运行镜像自带 /sbin/init" : "不运行镜像 init，由客户机代理直接开登录会话")，内存上限 \(config.memoryBytes >> 20) MiB，vCPU 上限 \(config.cpus)\n")

        do {
            let booted = try await LinuxRuntime.boot(runtimeConfiguration)
            guard !Task.isCancelled else {
                await Task.detached(priority: .utility) { booted.shutdown() }.value
                phase = .stopped("已取消启动。")
                return
            }
            runtime = booted
            kernelRelease = booted.bootedKernel.release
            appendLog("内核：\(booted.bootedKernel.release)\n")
            if let fallback = booted.bootedKernel.fallbackReason, !fallback.isEmpty {
                appendLog("内核回退原因：\(fallback.replacingOccurrences(of: "\n", with: "；"))\n")
            }
            phase = .booting("等待客户机就绪")
            if isPaused { booted.suspend() }
            try await booted.waitReady(.login, timeout: config.readyTimeout)
            guard !Task.isCancelled else {
                await stopEngine(reason: "已取消启动。", finalPhase: .stopped("已取消启动。"))
                return
            }
            try await openShell()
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
        let environment = [
            "TERM": "xterm-256color",
            "COLORTERM": "truecolor",
            "LANG": "C.UTF-8",
            "LANGUAGE": "",
            "TZ": TimeZone.current.identifier,
        ]
        var started: LinuxProcess?
        var lastError: (any Error)?
        for attempt in 0..<20 {
            do {
                started = try await runtime.login(user: configuration.userName, on: terminal, environment: environment)
                lastError = nil
                break
            } catch let error as LinuxError where error == .EAGAIN {
                lastError = error
                if attempt < 19 { try? await Task.sleep(for: .milliseconds(150)) }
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
        phase = .ready(kernel: runtime.bootedKernel.release)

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
        pumpTask?.cancel()
        pumpTask = nil
        exitTask?.cancel()
        exitTask = nil
        terminal?.close()
        terminal = nil
        process = nil
        shell = .none
        isPaused = false
        let running = runtime
        runtime = nil
        if let running {
            phase = .booting("正在关机…")
            await Task.detached(priority: .utility) { running.shutdown() }.value
        }
        phase = finalPhase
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
            if error.reasons.isEmpty {
                return "根镜像里没有安装内核。请把 4K 页的 ARM64 内核装进 root.ext4 的 /boot（或 /usr/lib/modules 对应位置）。"
            }
            return "没有可启动的内核：\n" + error.reasons.joined(separator: "\n")
        }
        if let error = error as? LinuxError {
            if error == .ENOENT {
                return "根镜像不完整（缺 swipterm.json 或 root.ext4），或指定的内核 / 账户不存在。"
            }
            if error == .EBUSY {
                return "这个根镜像正被另一个运行中的会话占用；同一个根目录只能同时启动一次。"
            }
            if error == .EACCES || error == .EPERM {
                return "没有读取根镜像的权限。"
            }
            if error == .ENOMEM {
                return "内存不足，虚拟机拿不到所需内存；请调低内存上限后重试。"
            }
            if error == .ENOEXEC {
                return "镜像里的内核无法启动：需要小端、4K 页的 ARM64 内核镜像。"
            }
            if error == .EINVAL {
                return "启动参数无效（例如指定的内核版本不存在）。"
            }
            if error == .ESRCH {
                return "客户机 init 已退出，机器已停止。"
            }
            if error == .ETIMEDOUT {
                return "等待客户机就绪超时；镜像可能卡在启动阶段。"
            }
            if error == .EAGAIN {
                return "客户机还没允许登录；稍后再试。"
            }
            return "引擎错误：\(error.errorDescription ?? "Linux 错误")（errno \(error.rawValue)）"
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
    @Published private(set) var kernelRelease: String?
    @Published private(set) var rootPath: String?
    @Published private(set) var searchedRoots: [String] = []

    var configuration = GuestKitConfiguration()
    var onOutput: ((Data) -> Void)?

    private init() {}

    func start() {}
    func shutdown() async {}
    func send(_ data: Data) {}
    func resize(columns: Int, rows: Int) {}
    func setPaused(_ paused: Bool) {}
    func reopenShell() {}

    func attachOutput(_ sink: @escaping (Data) -> Void) {
        onOutput = sink
    }

    func detachOutput() {
        onOutput = nil
    }
}

#endif
