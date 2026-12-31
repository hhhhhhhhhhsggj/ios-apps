//
//  CommandCheck.swift
//  MinisKit · GuestKit 自检（不依赖 SwiptermKit / UIKit / SwiftUI）
//
//  覆盖 Core/GuestKitSession.swift 里自写的「一次性命令」层：
//    GuestKitCommandDirectory  工作目录校验 + POSIX 单引号引用
//    GuestKitCommandScript     cd 守卫 + 子 shell + 退出码 marker 的脚本模板
//    GuestKitCommandOutputBuffer  开头 32 KiB + 结尾 64 KiB 环形缓冲（定长、纯 memcpy）
//    GuestKitCommandScanner    只扫尾部 2 KiB 的 marker 行 → 截断后仍能读到退出码
//    GuestKitUTF8 / GuestKitCommandText  边界处理 + 结果文本（退出码 / 截断提示 / 已得输出）
//  以及普通构建（无引擎）空壳 GuestKitSession 的属性是否齐全（JIT 面板要读的
//  jitStatus / preparingJIT / commandRunning）。
//
//  真实引擎的启动 / 登录 / PTY 只能在设备上验证，这里不假装覆盖；脚本模板本身由
//  Tests/GuestKit/command_script_check.mjs 在真实 /bin/sh 里跑一遍。
//
//  跑法（macOS，不需要 Xcode 工程）：
//
//    xcrun --sdk macosx swiftc -parse-as-library \
//      MinisKit/Core/GuestKitSession.swift Tests/GuestKit/CommandCheck.swift \
//      -o /tmp/lumo-guestkit-cmd && /tmp/lumo-guestkit-cmd --bench
//

import Foundation

@main struct GuestKitCommandCheck {
    static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            print("  ok   \(message)")
        } else {
            failures += 1
            print("FAIL   \(message)")
        }
    }

    static func makeMarker(_ suffix: String = "") -> String {
        "__LUMO_GUESTKIT_0123456789ABCDEF0123456789ABCDEF\(suffix)__"
    }

    /// 拼出 PTY 里会出现的字节流：命令输出 + 换行 + marker + 退出码 + 换行。
    static func stream(output: String, exitCode: Int, marker: String, crlf: Bool = false) -> Data {
        let newline = crlf ? "\r\n" : "\n"
        return Data((output + newline + marker + "\(exitCode)" + newline).utf8)
    }

    static func main() async {
        let marker = makeMarker()

        print("== 0. 工作目录校验（默认 /root，只接受绝对路径）")
        expect(GuestKitCommandDirectory.resolve("/root") == .ok("/root"), "默认 /root 原样通过")
        expect(GuestKitCommandDirectory.resolve("") == .ok("/root"), "空字符串回到 /root")
        expect(GuestKitCommandDirectory.resolve("  \n ") == .ok("/root"), "纯空白回到 /root")
        expect(GuestKitCommandDirectory.resolve("/root/") == .ok("/root"), "去掉末尾斜杠")
        expect(GuestKitCommandDirectory.resolve("//root///project//") == .ok("/root/project"), "折叠重复斜杠")
        expect(GuestKitCommandDirectory.resolve("/root/./project") == .ok("/root/project"), "去掉 . 组件")
        expect(GuestKitCommandDirectory.resolve("/") == .ok("/"), "根目录可用")
        expect(GuestKitCommandDirectory.resolve("/tmp/有 空格/it's") == .ok("/tmp/有 空格/it's"), "空格 / 中文 / 单引号原样保留")
        expect(isInvalid("relative/path"), "相对路径被拒绝")
        expect(isInvalid("~/project"), "~ 被拒绝")
        expect(isInvalid("/root/../etc"), ".. 组件被拒绝")
        expect(isInvalid("/tmp/a\nb"), "换行被拒绝")
        expect(isInvalid("/tmp/a\tb"), "制表符被拒绝")
        expect(isInvalid("/tmp/a\u{0}b"), "NUL 被拒绝")
        expect(isInvalid("/" + String(repeating: "a", count: 1100)), "超长路径被拒绝")

        print("== 1. shell 引用与一次性脚本")
        expect(GuestKitCommandDirectory.shellQuote("/root") == "'/root'", "普通路径加单引号")
        expect(GuestKitCommandDirectory.shellQuote("/tmp/it's") == "'/tmp/it'\\''s'", "单引号按 POSIX 规则转义")
        expect(GuestKitCommandDirectory.shellQuote("/tmp/$HOME;rm -rf /") == "'/tmp/$HOME;rm -rf /'", "$ 与 ; 在单引号里是字面量")

        let script = GuestKitCommandScript.build(command: "echo hi\nexit 3", workingDirectory: "/tmp/it's dir", marker: marker)
        expect(script.hasPrefix("set +e; cd '/tmp/it'\\''s dir' 2>/dev/null || {"), "开头用单引号 cd 到工作目录")
        expect(script.contains("printf '\\n%sDIRFAIL\\n' '\(marker)'"), "进不去目录时打印 DIRFAIL 标记")
        expect(script.contains("exit 126; }; (\n"), "目录失败以 126 退出并立刻开始子 shell")
        expect(script.contains("\n); __lumo_rc=$?; printf '\\n%s%s\\n' '\(marker)' \"$__lumo_rc\""), "子 shell 之后总是打印退出码 marker")
        expect(script.contains("echo hi\nexit 3"), "用户命令原样嵌在子 shell 里")
        expect(script.components(separatedBy: "echo hi").count == 2, "用户命令只出现一次（目录名不会被拼进命令）")
        let plainScript = GuestKitCommandScript.build(command: "pwd", workingDirectory: "/root", marker: marker)
        expect(plainScript.contains("cd '/root' 2>/dev/null"), "默认目录 /root 也走同一个 cd 守卫")

        print("== 2. 输出缓冲（定长：开头 32 KiB + 结尾 64 KiB 环形缓冲）")
        var small = GuestKitCommandOutputBuffer(headLimit: 8, tailCapacity: 4)
        small.append(Data("abc".utf8))
        expect(!small.isTruncated && small.omittedBytes == 0 && small.limit == 12, "未超上限不算截断")
        expect(small.head == Data("abc".utf8) && small.tail.isEmpty && small.totalBytes == 3, "小块全部进开头，结尾为空")
        small.append(Data("defgh".utf8))
        expect(small.head == Data("abcdefgh".utf8) && small.tail.isEmpty, "开头刚好收满 headLimit 时结尾仍为空")
        small.append(Data("ijklmnop".utf8))
        expect(small.head == Data("abcdefgh".utf8) && small.tail == Data("mnop".utf8), "单块超过结尾容量时只留最后 tailCapacity 字节")
        expect(small.totalBytes == 16 && small.omittedBytes == 4 && small.isTruncated, "总量 16 / 保留 12 / 省略 4")
        small.append(Data("qr".utf8))
        expect(small.tail == Data("opqr".utf8), "环形缓冲绕回后顺序仍正确（opqr）")
        expect(small.totalBytes == 18 && small.omittedBytes == 6, "继续追加不改变保留上限")

        // 随机块大小（含 0 字节块）对照参考实现逐字节校验 head / tail / 计数。
        var reference = Data()
        var buffer = GuestKitCommandOutputBuffer(headLimit: 5, tailCapacity: 7)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var counter = 0
        var matches = true
        for _ in 0..<400 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let size = Int((state >> 33) % 23)
            var chunk = Data(capacity: size)
            for _ in 0..<size {
                chunk.append(UInt8(counter % 251))
                counter += 1
            }
            buffer.append(chunk)
            reference.append(chunk)
            let rest = reference.count > 5 ? Data(reference.dropFirst(5)) : Data()
            let expectedTail = Data(rest.suffix(7))
            if buffer.head != Data(reference.prefix(5))
                || buffer.tail != expectedTail
                || buffer.totalBytes != reference.count
                || buffer.omittedBytes != max(0, rest.count - 7) {
                matches = false
                break
            }
        }
        expect(matches, "400 块随机大小（0–22 字节）与参考实现逐字节一致")

        var big = GuestKitCommandOutputBuffer()
        big.append(Data(repeating: 0x41, count: 100 * 1024))
        expect(big.head.count == 32 * 1024 && big.tail.count == 64 * 1024, "单块 100 KiB 也守住 32 KiB + 64 KiB 上限")
        expect(big.totalBytes == 100 * 1024 && big.omittedBytes == 4 * 1024, "省略字节数 = 总量 - 96 KiB")

        print("== 3. 退出码扫描（分块 / 截断 / 伪造 marker）")
        let sample = stream(output: "hello\nworld", exitCode: 7, marker: marker)
        var allSplits = true
        for cut in 0...sample.count {
            var scanner = GuestKitCommandScanner(marker: marker)
            var hit = scanner.feed(Data(sample.prefix(cut)))
            if hit == nil { hit = scanner.feed(Data(sample.dropFirst(cut))) }
            if hit != GuestKitCommandScanner.Hit(payload: .exitCode(7)) {
                allSplits = false
                break
            }
        }
        expect(allSplits, "任意切分点（\(sample.count + 1) 种）都能读到 exit_code=7")

        var partial = GuestKitCommandScanner(marker: marker)
        expect(partial.feed(Data(("out\n" + marker).utf8)) == nil, "只有 marker、还没有退出码时不误判")
        expect(partial.feed(Data("12".utf8)) == nil, "退出码后面还没换行时不误判")
        expect(partial.feed(Data("\n".utf8)) == GuestKitCommandScanner.Hit(payload: .exitCode(12)), "行尾到达后读到 exit_code=12")

        var crlf = GuestKitCommandScanner(marker: marker)
        let crlfSample = stream(output: "out", exitCode: 0, marker: marker, crlf: true)
        expect(crlf.feed(crlfSample) == GuestKitCommandScanner.Hit(payload: .exitCode(0)), "CRLF 行尾同样识别，exit_code=0")

        var spoof = GuestKitCommandScanner(marker: marker)
        let spoofed = stream(output: "echo \(marker)0\n", exitCode: 3, marker: marker)
        expect(spoof.feed(spoofed) == GuestKitCommandScanner.Hit(payload: .exitCode(3)), "正文里伪造的 marker 行不覆盖真实退出码")

        var trailing = GuestKitCommandScanner(marker: marker)
        let withLogout = Data(("\n" + marker + "5\nlogout\r\n").utf8)
        expect(trailing.feed(withLogout) == GuestKitCommandScanner.Hit(payload: .exitCode(5)), "marker 行后面还有别的行时仍能读到退出码")

        var directoryFailure = GuestKitCommandScanner(marker: marker)
        expect(directoryFailure.feed(Data(("\n" + marker + "DIRFAIL\n").utf8)) == GuestKitCommandScanner.Hit(payload: .directoryFailure), "DIRFAIL 识别为目录失败")

        var huge = GuestKitCommandOutputBuffer()
        var hugeScanner = GuestKitCommandScanner(marker: marker)
        let line = Data((String(repeating: "x", count: 998) + "\r\n").utf8)
        var produced = 0
        var hugeHit: GuestKitCommandScanner.Hit?
        for _ in 0..<3000 where hugeHit == nil {
            huge.append(line)
            produced += line.count
            hugeHit = hugeScanner.feed(line)
        }
        expect(hugeHit == nil, "约 3 MB 普通输出里没有 marker 时不误判")
        let tailBytes = Data(("\n" + marker + "42\r\n").utf8)
        huge.append(tailBytes)
        produced += tailBytes.count
        hugeHit = hugeScanner.feed(tailBytes)
        expect(hugeHit == GuestKitCommandScanner.Hit(payload: .exitCode(42)), "约 3 MB 输出之后仍能读到 exit_code=42")
        expect(huge.isTruncated && huge.totalBytes == produced, "总量记账正确（\(huge.totalBytes) 字节）")
        expect(huge.omittedBytes == produced - 96 * 1024, "省略字节数 = 总量 - 96 KiB")
        expect(hugeScanner.scanned == produced, "扫描器统计的字节数与总量一致")

        print("== 4. 结果文本（退出码 / 截断提示 / 行尾规范化）")
        let rendered = GuestKitCommandText.render(exitCode: 42, output: huge, marker:marker)
        expect(rendered.hasPrefix("exit_code=42\n[truncated] "), "截断结果首行是退出码、第二行是截断提示")
        expect(rendered.contains("…（中间省略"), "截断时正文中间有省略标记")
        expect(rendered.contains("xxxx"), "截断时仍保留正文片段")
        expect(rendered.utf8.count < 100 * 1024, "截断结果体积受上限约束（\(rendered.utf8.count) 字节）")
        expect(!rendered.contains(marker), "不向 AI 泄露内部退出标记")
        var real = GuestKitCommandOutputBuffer()
        real.append(stream(output:"  缩进  ",exitCode:0,marker:marker,crlf:true))
        expect(GuestKitCommandText.render(exitCode:0,output:real,marker:marker) == "exit_code=0\n  缩进  ", "保留缩进，移除包装换行和退出标记")

        var ok = GuestKitCommandOutputBuffer()
        ok.append(Data("hello\r\nworld\r\n".utf8))
        expect(GuestKitCommandText.render(exitCode: 0, output: ok) == "exit_code=0\nhello\nworld", "未截断结果：exit_code + 规范化行尾 + 去首尾空白")
        var blank = GuestKitCommandOutputBuffer()
        blank.append(Data("\r\n".utf8))
        expect(GuestKitCommandText.render(exitCode: 0, output: blank) == "exit_code=0\n", "空输出也给出退出码")
        var noisy = GuestKitCommandOutputBuffer()
        noisy.append(Data("a\u{0}b\r\n".utf8))
        expect(GuestKitCommandText.render(exitCode: 5, output: noisy) == "exit_code=5\nab", "NUL 字节被去掉，避免污染工具输出")
        var split = GuestKitCommandOutputBuffer(headLimit: 4, tailCapacity: 4)
        split.append(Data("abcdefgh".utf8))
        expect(GuestKitCommandText.render(exitCode: 1, output: split) == "exit_code=1\nabcdefgh", "未截断时开头 + 结尾能原样拼回")

        print("== 5. UTF-8 边界")
        let chinese = Data("你好".utf8)
        expect(GuestKitUTF8.droppingIncompleteTail(chinese) == chinese, "完整的汉字序列不丢字节")
        expect(GuestKitUTF8.droppingIncompleteTail(Data(chinese.prefix(5))) == Data(chinese.prefix(3)), "末尾缺 1 字节时丢掉整个不完整字符")
        expect(GuestKitUTF8.droppingIncompleteTail(Data(chinese.prefix(4))) == Data(chinese.prefix(3)), "末尾缺 2 字节时丢掉整个不完整字符")
        expect(GuestKitUTF8.droppingIncompleteTail(Data("ab".utf8)) == Data("ab".utf8), "纯 ASCII 不受影响")
        expect(GuestKitUTF8.droppingIncompleteTail(Data([0xE4, 0xBD])) == Data(), "整块都是半个字符时返回空")
        let afterPartial = Data([0xBD] + Array("尾".utf8))
        expect(GuestKitUTF8.droppingIncompleteHead(afterPartial) == Data("尾".utf8), "开头 1 个续字节被丢掉")
        expect(GuestKitUTF8.droppingIncompleteHead(Data([0xA0, 0xBD] + Array("尾".utf8))) == Data("尾".utf8), "开头 2 个续字节被丢掉")
        expect(GuestKitUTF8.droppingIncompleteHead(Data("尾".utf8)) == Data("尾".utf8), "开头就是完整字符时不丢字节")

        print("== 6. 失败时带回已捕获的输出")
        var timed = GuestKitCommandOutputBuffer()
        timed.append(Data("line1\nline2\n".utf8))
        let suffix = GuestKitCommandText.partialSuffix(timed, label: "超时前的输出")
        expect(suffix.contains("超时前的输出") && suffix.contains("line2"), "超时 / 取消会把已捕获输出附在 error: 后面")
        var longTail = GuestKitCommandOutputBuffer()
        longTail.append(Data(String(repeating: "日志", count: 4000).utf8))
        let clipped = GuestKitCommandText.partialSuffix(longTail, label: "x", limit: 64)
        expect(clipped.contains("日志"), "截取尾部时仍保留完整汉字")
        expect(!clipped.contains("\u{FFFD}"), "尾部截取不产生替换字符 U+FFFD")
        expect(GuestKitCommandText.partialSuffix(GuestKitCommandOutputBuffer(), label: "x").isEmpty, "没有输出时不附加空段落")

        print("== 7. 两种构建的会话接口一致")
#if canImport(SwiptermKit) && LUMO_GUESTKIT
        print("  skip 真实引擎构建：空壳属性检查不适用")
#else
        let session = await MainActor.run { GuestKitSession.shared }
        let (running, preparing, status, engineRunning, phaseReady) = await MainActor.run { () -> (Bool, Bool, String, Bool, Bool) in
            let shared = GuestKitSession.shared
            shared.requestJIT(true)
            return (shared.commandRunning, shared.preparingJIT, shared.jitStatus, shared.isEngineRunning, shared.phase.isReady)
        }
        expect(!running, "空壳 commandRunning 恒为 false（JIT 面板要读）")
        expect(!preparing, "空壳 preparingJIT 恒为 false（JIT 面板要读）")
        expect(!engineRunning && !phaseReady, "空壳不占虚拟机，也不会有 .ready")
        expect(status.contains("没有链接"), "空壳 jitStatus 说明未链接引擎：\(status)")
        let stubResult = await session.executeCommand("echo hi")
        expect(stubResult.hasPrefix("error:"), "空壳 executeCommand 返回 error: 前缀：\(stubResult)")
        let stubWithDirectory = await session.executeCommand("echo hi", timeout: 5, workingDirectory: "/tmp")
        expect(stubWithDirectory.hasPrefix("error:"), "空壳接受 workingDirectory 形参（签名与真实版一致）")
#endif

        if CommandLine.arguments.contains("--bench") {
            benchmark()
        }

        print(failures == 0 ? "\n全部通过" : "\n\(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }

    static func isInvalid(_ raw: String) -> Bool {
        if case .invalid = GuestKitCommandDirectory.resolve(raw) { return true }
        return false
    }

    /// 可复现基准：64 MiB 输出（64 KiB 一块，块尾带 CRLF）分别喂给
    /// 「新：定长缓冲 + 尾部 2 KiB 扫描」和「旧：append + 超 128 KiB 拷 64 KiB + 每块转 String」。
    static func benchmark() {
        print("\n== 基准：64 MiB 输出 / 64 KiB 一块")
        let chunkSize = 64 * 1024
        let chunkCount = 1024   // 64 MiB
        let marker = makeMarker()
        var chunk = Data(repeating: 0x78, count: chunkSize - 2)
        chunk.append(0x0D)
        chunk.append(0x0A)
        let markerTail = Data(("\n" + marker + "0\r\n").utf8)
        let megabytes = Double(chunkCount * chunkSize) / (1024 * 1024)

        var newSeconds = 0.0
        var newHit: GuestKitCommandScanner.Hit?
        do {
            let started = Date()
            var buffer = GuestKitCommandOutputBuffer()
            var scanner = GuestKitCommandScanner(marker: marker)
            for _ in 0..<chunkCount {
                buffer.append(chunk)
                if let hit = scanner.feed(chunk) { newHit = hit }
            }
            buffer.append(markerTail)
            if let hit = scanner.feed(markerTail) { newHit = hit }
            newSeconds = Date().timeIntervalSince(started)
            _ = buffer.omittedBytes
        }

        var oldSeconds = 0.0
        var oldHit = false
        do {
            let started = Date()
            var output = Data()
            for index in 0..<chunkCount {
                output.append(index == chunkCount - 1 ? markerTail : chunk)
                if output.count > 128 * 1024 { output = Data(output.suffix(64 * 1024)) }
                guard output.last == 10 || output.last == 13 else { continue }
                let text = String(decoding: output.suffix(128), as: UTF8.self)
                if text.contains(marker) { oldHit = true }
            }
            oldSeconds = Date().timeIntervalSince(started)
        }

        print("  new  \(String(format: "%.3f", newSeconds)) s  \(String(format: "%.0f", megabytes / max(newSeconds, 0.000_001))) MiB/s  (\(String(describing: newHit)))")
        print("  old  \(String(format: "%.3f", oldSeconds)) s  \(String(format: "%.0f", megabytes / max(oldSeconds, 0.000_001))) MiB/s  (hit=\(oldHit))")
        print("  speedup \(String(format: "%.2f", oldSeconds / max(newSeconds, 0.000_001)))x")
        expect(newHit == GuestKitCommandScanner.Hit(payload: .exitCode(0)), "64 MiB 之后仍读到 exit_code=0")
    }
}
