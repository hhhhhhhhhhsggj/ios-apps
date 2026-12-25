//
//  VTCheck.swift
//  MinisKit · GuestKit 自检（不依赖 SwiptermKit / UIKit / SwiftUI）
//
//  只覆盖 Core/GuestKitSession.swift 里自写的终端屏幕模型 GuestKitVT（ANSI 解析、颜色、宽字符、
//  滚动区域、备用屏幕、应答、尺寸变化）。真实引擎的启动/登录只能在设备上验证，这里不假装覆盖。
//
//  跑法（macOS，不需要 Xcode 工程）：
//
//    xcrun --sdk macosx swiftc -parse-as-library \
//      MinisKit/Core/GuestKitSession.swift Tests/GuestKit/VTCheck.swift \
//      -o /tmp/lumo-guestkit-vt && /tmp/lumo-guestkit-vt
//

import Foundation

@main struct GuestKitVTCheck {
    static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            print("  ok   \(message)")
        } else {
            failures += 1
            print("FAIL   \(message)")
        }
    }

    static func feed(_ vt: GuestKitVT, _ text: String) {
        vt.feed(Data(text.utf8))
    }

    static func rows(_ vt: GuestKitVT) -> [String] {
        vt.plainText().split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    static func main() {
        print("== 0. 编译期状态")
        expect(GuestKitEngineInfo.availability != .engineLinked, "独立编译时没有 SwiptermKit：走缺依赖分支，真实引擎代码不参与编译")

        print("== 1. 打印与光标")
        do {
            let vt = GuestKitVT(columns: 10, rows: 3)
            feed(vt, "hello")
            expect(rows(vt).first == "hello", "普通 ASCII 打印")
            expect(vt.cursorRow == 0 && vt.cursorColumn == 5, "打印后光标在 (1,6)")
            feed(vt, "\r\nworld")
            expect(vt.cursorRow == 1 && vt.cursorColumn == 5, "CR LF 到第二行末尾")
            expect(rows(vt).starts(with: ["hello", "world"]), "两行内容正确")
        }

        print("== 2. 延迟换行")
        do {
            let vt = GuestKitVT(columns: 10, rows: 3)
            feed(vt, "0123456789")
            expect(vt.cursorRow == 0 && vt.cursorColumn == 9, "第 10 个字符后停在末列等待换行")
            feed(vt, "A")
            expect(vt.cursorRow == 1 && vt.cursorColumn == 1, "第 11 个字符换到第二行第一列")
            expect(rows(vt).starts(with: ["0123456789", "A"]), "两行内容正确")
        }

        print("== 3. 滚出到回看缓冲")
        do {
            let vt = GuestKitVT(columns: 20, rows: 2)
            for index in 1...5 { feed(vt, "line\(index)\r\n") }
            expect(vt.scrollback.count == 4, "两行屏幕滚出 4 行")
            expect(vt.plainText(includeScrollback: true).hasPrefix("line1\nline2\nline3\nline4"), "回看缓冲顺序正确")
        }

        print("== 4. 光标定位与擦除")
        do {
            let vt = GuestKitVT(columns: 12, rows: 4)
            feed(vt, "\u{1B}[2;3HX")
            expect(vt.cursorRow == 1 && vt.cursorColumn == 3, "CSI 2;3H 后光标在 (2,3)，打印后进到 (2,4)")
            expect(rows(vt)[1] == "  X", "第 2 行第 3 列写入 X")
            feed(vt, "\u{1B}[2K")
            expect(rows(vt)[1].isEmpty, "CSI 2K 擦除整行")
            feed(vt, "\u{1B}[1;1Habcdef\u{1B}[1;3H\u{1B}[K")
            expect(rows(vt)[0] == "ab", "CSI K 擦掉光标之后的字符")
            feed(vt, "\u{1B}[2J")
            expect(rows(vt).allSatisfy { $0.isEmpty }, "CSI 2J 清屏")
        }

        print("== 5. SGR：16 色 / 256 色 / 真彩色")
        do {
            let vt = GuestKitVT(columns: 16, rows: 2)
            feed(vt, "\u{1B}[1;31;44mR\u{1B}[0mN")
            let red = vt.grid[0][0]
            expect(red.scalar == "R", "第一个字符是 R")
            expect(red.attributes.bold && red.attributes.foreground == .palette(1) && red.attributes.background == .palette(4), "SGR 1;31;44 落到单元格")
            expect(vt.grid[0][1].attributes == GuestKitAttributes(), "SGR 0 复位属性")
            feed(vt, "\u{1B}[38;2;10;20;30mT")
            expect(vt.grid[0][2].attributes.foreground == .rgb(10, 20, 30), "真彩色前景 38;2;r;g;b")
            feed(vt, "\u{1B}[48;5;196mU")
            expect(vt.grid[0][3].attributes.background == .palette(196), "256 色背景 48;5;n")
            feed(vt, "\u{1B}[7mV")
            expect(vt.grid[0][4].attributes.reversed, "反显 7")
            feed(vt, "\u{1B}[27;39;49mW")
            expect(vt.grid[0][5].attributes == GuestKitAttributes(), "27/39/49 复位反显与前景背景")
            feed(vt, "\u{1B}[91;104mZ")
            expect(vt.grid[0][6].attributes.foreground == .palette(9) && vt.grid[0][6].attributes.background == .palette(12), "亮色 90–97 / 100–107 映射到 8–15")
        }

        print("== 6. 宽字符")
        do {
            let vt = GuestKitVT(columns: 8, rows: 2)
            feed(vt, "中文")
            expect(vt.grid[0][0].scalar == "中" && vt.grid[0][1].isContinuation, "宽字符占两格并带续格")
            expect(vt.grid[0][2].scalar == "文" && vt.grid[0][3].isContinuation, "第二个宽字符占两格")
            expect(vt.cursorColumn == 4, "两个宽字符后光标在第 4 列")
            expect(rows(vt)[0] == "中文", "纯文本重建不重复宽字符")

            let wrap = GuestKitVT(columns: 8, rows: 2)
            feed(wrap, "一二三四五")
            expect(wrap.grid[1][0].scalar == "五", "宽字符在末列放不下时整字换行")
            expect(guestKitScalarWidth("中") == 2 && guestKitScalarWidth("A") == 1, "宽度表：中文 2、ASCII 1")
        }

        print("== 7. 插入 / 删除字符与行")
        do {
            let vt = GuestKitVT(columns: 8, rows: 2)
            feed(vt, "abcdef")
            feed(vt, "\u{1B}[1;3H\u{1B}[2P")
            expect(rows(vt)[0] == "abef", "CSI 2P 删除两个字符")
            feed(vt, "\u{1B}[1;2H\u{1B}[2@")
            expect(rows(vt)[0] == "a  bef", "CSI 2@ 插入两格")
            feed(vt, "\u{1B}[1;1H\u{1B}[L")
            expect(rows(vt)[0].isEmpty && rows(vt)[1] == "a  bef", "CSI L 在光标行插入空行")
            feed(vt, "\u{1B}[M")
            expect(rows(vt)[0] == "a  bef", "CSI M 删除光标行")
        }

        print("== 8. 滚动区域")
        do {
            let vt = GuestKitVT(columns: 6, rows: 4)
            feed(vt, "1\r\n2\r\n3\r\n4")
            feed(vt, "\u{1B}[2;3r")
            expect(vt.cursorRow == 0 && vt.cursorColumn == 0, "设置滚动区域后光标回家")
            feed(vt, "\u{1B}[3;1H\r\nX")
            expect(vt.grid[0][0].scalar == "1" && vt.grid[3][0].scalar == "4", "区域外的行不动")
            expect(vt.grid[1][0].scalar == "3", "区域顶行被上移")
            expect(vt.grid[2][0].scalar == "X", "新内容落在区域底行")
            expect(vt.scrollback.isEmpty, "区域滚动不进回看缓冲")
        }

        print("== 9. 备用屏幕")
        do {
            let vt = GuestKitVT(columns: 10, rows: 3)
            feed(vt, "main")
            feed(vt, "\u{1B}[?1049h")
            expect(rows(vt).allSatisfy { $0.isEmpty }, "进入备用屏幕后是空屏")
            feed(vt, "alt")
            feed(vt, "\u{1B}[?1049l")
            expect(rows(vt)[0] == "main", "退出备用屏幕恢复主屏内容")
            expect(!vt.plainText().contains("alt"), "备用屏幕内容不残留在主屏")
        }

        print("== 10. 模式位与应答")
        do {
            let vt = GuestKitVT(columns: 20, rows: 5)
            var replies: [String] = []
            vt.onResponse = { data in replies.append(String(decoding: data, as: UTF8.self)) }
            expect(!vt.applicationCursorKeys && !vt.bracketedPaste && vt.cursorVisible && vt.autoWrap, "默认模式位")
            feed(vt, "\u{1B}[?1h\u{1B}[?2004h\u{1B}[?25l")
            expect(vt.applicationCursorKeys && vt.bracketedPaste && !vt.cursorVisible, "?1h / ?2004h / ?25l 生效")
            feed(vt, "\u{1B}[?1l")
            expect(!vt.applicationCursorKeys, "?1l 关掉应用光标键")
            feed(vt, "ab\u{1B}[6n")
            expect(replies.last == "\u{1B}[1;3R", "DSR 6n 应答光标位置")
            feed(vt, "\u{1B}[c")
            expect(replies.last == "\u{1B}[?1;2c", "DA 应答")
        }

        print("== 11. 控制字符")
        do {
            let vt = GuestKitVT(columns: 8, rows: 2)
            feed(vt, "abc\u{08}\u{08}X")
            expect(rows(vt)[0] == "aXc", "退格回退光标")
            let tab = GuestKitVT(columns: 16, rows: 2)
            feed(tab, "\tX")
            expect(tab.cursorColumn == 9, "TAB 到第 9 列后再写一个字符")
        }

        print("== 12. UTF-8 跨块与 OSC 标题")
        do {
            let vt = GuestKitVT(columns: 6, rows: 2)
            for byte in Array("héllo".utf8) { vt.feed(byte: byte) }
            let text = vt.grid[0].prefix(5).compactMap { $0.scalar }.reduce(into: "") { $0.unicodeScalars.append($1) }
            expect(text == "héllo", "多字节字符被拆成单字节喂入也能还原")
            feed(vt, "\u{1B}]2;build shell\u{07}")
            expect(vt.title == "build shell", "OSC 2 设置标题")
            feed(vt, "\u{1B}]0;ignored\u{1B}\\")
            expect(vt.title == "ignored", "OSC 以 ST 结束时同样生效")
            feed(vt, "\u{1B}P1$r\u{1B}\\Z")
            expect(rows(vt)[0].hasSuffix("Z"), "DCS 串被整段跳过，后续内容正常")
        }

        print("== 13. 复位")
        do {
            let vt = GuestKitVT(columns: 6, rows: 2)
            feed(vt, "\u{1B}[31mred\u{1B}[?25l\u{1B}c")
            expect(rows(vt).allSatisfy { $0.isEmpty }, "ESC c 清屏")
            expect(vt.cursorVisible && vt.autoWrap && vt.cursorRow == 0 && vt.cursorColumn == 0, "ESC c 复位模式与光标")
        }

        print("== 14. 尺寸变化")
        do {
            let vt = GuestKitVT(columns: 10, rows: 4)
            feed(vt, "1\r\n2\r\n3\r\n4")
            vt.resize(columns: 10, rows: 2)
            expect(vt.rows == 2 && vt.cursorRow == 1, "缩行后光标落在新底行")
            expect(vt.scrollback.count == 2, "缩行时顶部两行进入回看缓冲")
            expect(vt.scrollback.first?.first?.scalar == "1", "回看缓冲第一行是最早的一行")

            let narrow = GuestKitVT(columns: 10, rows: 2)
            feed(narrow, "abcdefgh")
            narrow.resize(columns: 4, rows: 2)
            expect(narrow.columns == 4 && narrow.grid[0].count == 4, "缩列会截断每行")
            expect(rows(narrow)[0] == "abcd", "截断保留左侧内容")
            expect(narrow.cursorColumn == 3, "光标钳到新的末列")

            let grow = GuestKitVT(columns: 4, rows: 2)
            feed(grow, "hi")
            grow.resize(columns: 6, rows: 4)
            expect(grow.rows == 4 && grow.columns == 6 && grow.grid.allSatisfy { $0.count == 6 }, "放大后每行补齐到新宽度")
            expect(rows(grow)[0] == "hi", "放大不丢内容")
        }

        print("== 15. 回看上限定长")
        do {
            let vt = GuestKitVT(columns: 4, rows: 2)
            for index in 0..<(vt.maxScrollbackLines + 50) { feed(vt, "\(index)\r\n") }
            expect(vt.scrollback.count == vt.maxScrollbackLines, "回看缓冲不超过 maxScrollbackLines")
        }

        print("== 16. 配置钳制（就绪等待 / 回看 / 后台阈值）")
        do {
            var config = GuestKitConfiguration()
            expect(GuestKitConfiguration().resourcePolicyNote.contains("没有覆盖参数"), "明确写出内存 / vCPU 没有覆盖参数（不再假装能钳制）")
            expect(GuestKitConfiguration().readyTimeoutSeconds == 180, "默认就绪等待 180 秒")
            config.readyTimeout = .seconds(1)
            expect(config.readyTimeoutSeconds == 5, "就绪等待下限钳到 5 秒")
            config.readyTimeout = .seconds(99_999)
            expect(config.readyTimeoutSeconds == 1800, "就绪等待上限钳到 1800 秒")
            expect(GuestKitEngineInfo.pinnedVersion == "0.2.2026122101", "钉住的上游版本是 0.2.2026122101")
            expect(GuestKitEngineInfo.pinnedRevision == "36655225094ced8b267d4398f4dcd95cec1d77e0", "钉住的 commit 与 audit.py 一致")
            expect(GuestKitEngineInfo.binaryRelease.hasPrefix("binary."), "记录了预编译资产 release")
            config.backgroundStopDelay = .seconds(1)
            expect(config.backgroundStopSeconds == 5, "后台自动关机阈值下限 5 秒")
            config.backgroundStopDelay = .seconds(99_999)
            expect(config.backgroundStopSeconds == 600, "后台自动关机阈值上限 600 秒")
            expect(GuestKitConfiguration().backgroundStopSeconds == 30, "默认后台阈值 30 秒")
            expect(GuestKitVT.scrollbackLimit == 400, "回看上限常量 400 行")
            expect(GuestKitConfiguration().initMode == .managed, "默认初始化方式为 managed")
            expect(GuestKitConfiguration().userName == "root", "默认登录账户 root")
        }

        print("== 17. 根目录形态自检（GuestKitRootLocator.diagnose）")
        do {
            let fm = FileManager.default
            let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("guestkit-vt-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: base, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: base) }

            expect(GuestKitRootLocator.diagnose(base.appendingPathComponent("nope", isDirectory: true)) == "目录不存在",
                   "目录不存在时直接说目录不存在")

            var root = base.appendingPathComponent("root-a", isDirectory: true)
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
            expect(GuestKitRootLocator.diagnose(root).contains("缺少可读的元数据 swipterm.json"), "空目录缺元数据")
            expect(GuestKitRootLocator.diagnose(root).contains("缺少 root.ext4"), "空目录缺 root.ext4")

            try? Data(#"{"version": 2}"#.utf8).write(to: root.appendingPathComponent("swipterm.json"))
            let disk = root.appendingPathComponent("root.ext4")
            try? Data(count: 1024).write(to: disk)
            let good = GuestKitRootLocator.diagnose(root)
            expect(good.hasPrefix("目录结构完整"), "swipterm.json(version 2) + root.ext4 判定结构完整")
            expect(good.contains("外部路径"), "临时目录被标注为沙盒外路径")

            try? Data(#"{"version": 1}"#.utf8).write(to: root.appendingPathComponent("swipterm.json"))
            expect(GuestKitRootLocator.diagnose(root).contains("version=1（需要 2）"), "元数据版本不对要点名")
            try? Data("not json".utf8).write(to: root.appendingPathComponent("swipterm.json"))
            expect(GuestKitRootLocator.diagnose(root).contains("不是 JSON 对象"), "元数据不是 JSON 要点名")

            try? Data(#"{"version": 2}"#.utf8).write(to: root.appendingPathComponent("swipterm.json"))
            try? Data(count: 0).write(to: disk)
            expect(GuestKitRootLocator.diagnose(root).contains("root.ext4 是空文件"), "空 root.ext4 要点名")
            try? fm.removeItem(at: disk)
            try? fm.createDirectory(at: disk, withIntermediateDirectories: true)
            expect(GuestKitRootLocator.diagnose(root).contains("root.ext4 是目录"), "root.ext4 是目录要点名")

            root = base.appendingPathComponent("root-b", isDirectory: true)
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
            let report = GuestKitRootLocator.report(candidates: [root], installed: { _ in false })
            expect(report.contains("引擎未认定"), "报告里写清引擎未认定")
            expect(report.contains(root.path), "报告里带候选目录路径")
            let report2 = GuestKitRootLocator.report(candidates: [root], installed: { _ in true })
            expect(report2.contains("引擎判定已安装"), "报告里写清引擎判定已安装")
        }

        print("== 18. 卸载范围保护")
        do {
            let defaultRoot = GuestKitRootLocator.defaultRoot
            expect(defaultRoot.path.hasSuffix("/GuestKit/root"), "默认根目录在 Application Support/GuestKit/root")
            expect(GuestKitRootLocator.canonicalRoots.count == 2, "只认两个沙盒固定目录")
            expect(GuestKitRootLocator.isInsideManagedDirectory(defaultRoot), "默认根目录属于本模块管理的目录")
            expect(GuestKitRootLocator.isInsideManagedDirectory(defaultRoot.deletingLastPathComponent()),
                   "GuestKit 目录本身也算管理范围")
            expect(!GuestKitRootLocator.isInsideManagedDirectory(URL(fileURLWithPath: "/tmp/elsewhere", isDirectory: true)),
                   "沙盒外路径不算管理范围（不会被卸载删除）")
            for url in GuestKitRootLocator.uninstallTargets() {
                expect(GuestKitRootLocator.isInsideManagedDirectory(url), "卸载候选只可能来自沙盒管理目录：\(url.lastPathComponent)")
            }
        }

        if failures > 0 {
            print("\n\(failures) 项失败")
            exit(1)
        }
        print("\n全部通过")
    }
}
