import Foundation

// MARK: - 内置自检（console 的 `selftest` 命令）
//
// 在临时目录里创建独立解释器，把常用命令和拒绝路径挨个跑一遍，
// 最后删掉临时目录并恢复 cwd。用户/模型在设备上直接输入 `selftest` 就能确认
// 当前安装的控制台是不是可靠版本，不需要 Xcode 测试目标。

@MainActor
extension ConsoleInterpreter {
    func selfTest() async -> String {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lumo-check-" + UUID().uuidString)
        do { try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false) }
        catch { return "error: 无法建立测试目录：\(error.localizedDescription)" }
        defer { try? FileManager.default.removeItem(at: tmp) }
        return await ConsoleInterpreter(root: tmp).isolatedChecks()
    }

    private func isolatedChecks() async -> String {
        let dirName = "test"
        let base = "/" + dirName
        var report: [String] = []
        var failed = 0

        func pass(_ name: String) { report.append("ok   \(name)") }
        func fail(_ name: String, _ detail: String) {
            failed += 1
            report.append("FAIL \(name)\n     \(detail)")
        }
        func expectEq(_ name: String, _ actual: String, _ expect: String) {
            let a = actual.trimmingCharacters(in: .whitespacesAndNewlines)
            if a == expect { pass(name) } else { fail(name, "期望 [\(expect)] 实际 [\(a)]") }
        }
        func expectHas(_ name: String, _ actual: String, _ needle: String) {
            if actual.contains(needle) { pass(name) } else {
                fail(name, "期望包含 [\(needle)] 实际 [\(actual)]")
            }
        }
        func expectError(_ name: String, _ actual: String) {
            if actual.hasPrefix("error:") { pass(name) } else {
                fail(name, "应返回 error: 实际 [\(actual)]")
            }
        }

        _ = await run("mkdir \(dirName)")
        let entered = await run("cd \(base)")
        if entered.isEmpty == false { return "selftest: 无法进入临时目录\n\(entered)" }

        expectEq("pwd", await run("pwd"), base)
        expectEq("mkdir a/b", await run("mkdir a/b"), "")
        expectEq("touch", await run("touch a/b/x.txt"), "")
        expectEq("ls a/b", await run("ls a/b"), "x.txt")
        expectEq("echo > 覆盖写", await run("echo hello > a/b/y.txt"), "")
        expectEq("cat", await run("cat a/b/y.txt"), "hello")
        expectEq("echo >> 追加", await run("echo second >> a/b/y.txt"), "")
        expectEq("head -n 1", await run("head -n 1 a/b/y.txt"), "hello")
        expectEq("tail -n 1", await run("tail -n 1 a/b/y.txt"), "second")
        expectEq("grep", await run("grep second a/b/y.txt"), "second")
        expectEq("管道 grep", await run("cat a/b/y.txt | grep hello"), "hello")
        expectEq("wc -l", await run("wc -l a/b/y.txt"), "2 a/b/y.txt")
        expectHas("find -name", await run("find . -name *.txt"), "a/b/x.txt")
        expectHas("which ls", await run("which ls"), "ls: builtin")
        expectHas("date", await run("date"), "20")
        _ = await run("export MSG=hi")
        expectEq("变量引用", await run("echo $MSG"), "hi")

        // 拒绝路径：越界、复合 shell、未知命令、破坏性操作
        expectError("拒绝 ../ 逃逸", await run("cat ../../../etc/passwd"))
        expectError("拒绝绝对路径逃逸", await run("cat /etc/passwd"))
        expectError("拒绝 ;", await run("pwd; ls"))
        expectError("拒绝 &&", await run("pwd && ls"))
        expectError("拒绝 $()", await run("echo $(pwd)"))
        expectError("拒绝反引号", await run("echo `pwd`"))
        expectError("拒绝输入重定向", await run("cat < a/b/y.txt"))
        expectError("拒绝未知命令", await run("npm install"))
        expectError("rm 目录需 -r", await run("rm a"))
        expectError("cp 覆盖保护", await run("cp a/b/y.txt a/b/x.txt"))
        expectEq("cp -f 允许覆盖", await run("cp -f a/b/y.txt a/b/x.txt"), "")
        expectEq("覆盖后内容", await run("cat a/b/x.txt"), "hello\nsecond")

        let head = failed == 0
            ? "selftest: 全部通过（\(report.count) 项）"
            : "selftest: 失败 \(failed) 项 / 共 \(report.count) 项"
        return head + "\n" + report.joined(separator: "\n")
    }
}
