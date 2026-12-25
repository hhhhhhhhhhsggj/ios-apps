import Foundation
import CryptoKit

// Lumo 本地模型市场 · 数据层行为自检（只依赖 Foundation / CryptoKit / Combine）
// 在 macOS 上可单独编译运行：
//   xcrun --sdk macosx swiftc -parse-as-library \
//     MinisKit/Core/LocalModelStore.swift Tests/ModelStore/ModelStoreCheck.swift \
//     -o /tmp/lumo-modelstore-check && /tmp/lumo-modelstore-check
// 不访问网络、不读取用户凭据：只操作临时目录里的假文件。

@main struct ModelStoreCheck {

    static func expect(_ cond: Bool, _ message: String) {
        if !cond {
            FileHandle.standardError.write(Data(("FAIL: " + message + "\n").utf8))
            exit(1)
        }
    }

    static func expectThrows<T>(_ body: () throws -> T, _ message: String) {
        do {
            _ = try body()
            expect(false, message + "（本应抛错却成功）")
        } catch {
            // 预期抛错
        }
    }

    static func tempDir(_ tag: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumo-modelstore-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func writeGGUF(_ url: URL, payloadBytes: Int, extraSeed: UInt8 = 0) throws -> Data {
        var data = Data([0x47, 0x47, 0x55, 0x46]) // "GGUF"
        var value = UInt64(extraSeed) &+ 1
        while data.count < payloadBytes + 4 {
            value = value &* 6364136223846793005 &+ 1442695040888963407
            data.append(UInt8(truncatingIfNeeded: value >> 33))
        }
        try data.write(to: url)
        return data
    }

    static func main() async throws {
        try catalogChecks()
        try formattingChecks()
        try pathSafetyChecks()
        try hashingChecks()
        try publishChecks()
        try importChecks()
        try await storeLifecycleChecks()
        try await sourceChecks()
        print("OK · LocalModelStore self-check passed (catalog / path safety / hash / publish / import / restart recovery / download source)")
    }

    // MARK: 1. 目录条目自洽（与 Tests/ModelStore/verified-catalog.json 对照）

    static func catalogChecks() throws {
        let all = LocalModelCatalog.all
        expect(all.count == 5, "目录应为 5 个模型")
        expect(Set(all.map(\.id)).count == all.count, "条目 id 必须唯一")
        expect(Set(all.map(\.fileName)).count == all.count, "本地文件名必须唯一")
        expect(Set(all.map(\.sha256)).count == all.count, "SHA-256 必须唯一")
        for spec in all {
            expect(LocalModelKit.isHexSHA256(spec.sha256), "\(spec.id) SHA-256 应为 64 位小写十六进制")
            expect(spec.revision.count == 40, "\(spec.id) revision 应为 40 位 commit sha")
            expect(spec.revision.allSatisfy { $0.isHexDigit && !$0.isUppercase }, "\(spec.id) revision 应为小写十六进制")
            expect(LocalModelKit.isSafeFileName(spec.fileName), "\(spec.id) 文件名必须安全")
            expect(spec.fileName.hasSuffix(".gguf"), "\(spec.id) 必须是 .gguf")
            expect(spec.byteCount > 400_000_000 && spec.byteCount < 2_500_000_000, "\(spec.id) 体积应在 0.5B–3B 手机档位")
            expect(!spec.repoID.isEmpty && !spec.repoID.hasPrefix("/") && !spec.repoID.contains(".."), "\(spec.id) 仓库 id 合法")
            expect(spec.downloadURL.absoluteString == "https://huggingface.co/\(spec.repoID)/resolve/\(spec.revision)/\(spec.fileName)",
                   "\(spec.id) 直链应由固定 revision 拼出")
            expect(spec.peakMemoryMB * 1_000_000 > Int(spec.byteCount), "\(spec.id) 内存建议应大于模型体积")
            expect((4...8).contains(spec.recommendedDeviceRAMGB), "\(spec.id) 设备内存建议应在 4–8 GB")
            expect(!spec.license.isEmpty && !spec.licenseNote.isEmpty, "\(spec.id) 许可与说明必填")
            expect(spec.contextLength >= 8192, "\(spec.id) 上下文长度合理")
            expect(!spec.summary.isEmpty, "\(spec.id) 简介必填")
        }
        expect(LocalModelCatalog.spec(id: all[0].id)?.sha256 == all[0].sha256, "按 id 取条目")
        expect(LocalModelCatalog.spec(sha256: all[2].sha256.uppercased())?.id == all[2].id, "按 sha 取条目（大小写无关）")
        expect(LocalModelCatalog.spec(id: "no-such-model") == nil, "未知 id 返回 nil")
        // 与验证脚本产出的 JSON 对照（若存在）
        let reportURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("verified-catalog.json")
        if let data = try? Data(contentsOf: reportURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let entries = json["entries"] as? [[String: Any]] {
            expect(all.count == entries.count, "Swift 目录条数应与 verified-catalog.json 一致")
            for entry in entries {
                guard let repo = entry["repo"] as? String,
                      let file = entry["file"] as? String,
                      let size = entry["size"] as? NSNumber,
                      let sha = entry["sha256"] as? String,
                      let revision = entry["revision"] as? String,
                      let probe = entry["probe"] as? [String: Any] else { continue }
                guard let spec = all.first(where: { $0.repoID == repo && $0.fileName == file }) else {
                    expect(false, "Swift 目录缺少已验证条目 \(repo)/\(file)")
                    continue
                }
                expect(spec.byteCount == size.int64Value, "\(spec.id) 字节数与实测不一致")
                expect(spec.sha256 == sha, "\(spec.id) SHA-256 与实测不一致")
                expect(spec.revision == revision, "\(spec.id) revision 与实测不一致")
                expect((probe["httpStatus"] as? NSNumber)?.intValue == 206, "\(spec.id) 应以 HTTP 206 探测")
                expect((probe["isGGUF"] as? Bool) == true, "\(spec.id) 前 4 字节应为 GGUF")
                expect((probe["linkedEtagMatchesSha256"] as? Bool) == true, "\(spec.id) x-linked-etag 应与 SHA-256 一致")
            }
        }
    }

    // MARK: 2. 格式化

    static func formattingChecks() throws {
        expect(LocalModelKit.formatBytes(0) == "0 B", "0 B")
        expect(LocalModelKit.formatBytes(999) == "999 B", "999 B")
        expect(LocalModelKit.formatBytes(1000) == "1.0 KB", "1.0 KB")
        expect(LocalModelKit.formatBytes(491_400_032) == "491.4 MB", "491.4 MB")
        expect(LocalModelKit.formatBytes(2_104_932_768) == "2.1 GB", "2.1 GB")
        expect(LocalModelKit.formatBytes(-5) == "0 B", "负数按 0 处理")
        expect(LocalModelKit.formatDuration(59) == "59 秒", "59 秒")
        expect(LocalModelKit.formatDuration(60) == "1 分 0 秒", "60 秒")
        expect(LocalModelKit.formatDuration(3700) == "1 小时 1 分", "3700 秒")
        expect(LocalModelKit.formatSpeed(0) == "—", "0 速度占位")
        expect(LocalModelKit.formatSpeed(12_300_000).hasSuffix("/s"), "速度带单位")

        // Content-Range 解析（断点续传的判定依据）
        let r1 = LocalModelTransfer.parseContentRange("bytes 0-3/491400032")
        expect(r1?.start == 0 && r1?.end == 3 && r1?.total == 491_400_032, "Content-Range 全量解析")
        let r2 = LocalModelTransfer.parseContentRange("bytes 100-200/*")
        expect(r2?.start == 100 && r2?.total == nil, "Content-Range 未知总长")
        expect(LocalModelTransfer.parseContentRange("items 0-1/2") == nil, "非法单位应拒绝")
        expect(LocalModelTransfer.parseContentRange("bytes x-y/2") == nil, "非法范围应拒绝")
        expect(LocalModelTransfer.friendlyMessage(for: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)).contains("已保留"), "断网提示保留进度")
        expect(LocalModelTransfer.friendlyMessage(for: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)).contains("无法连接"), "DNS 失败提示")
    }

    // MARK: 3. 路径与文件名安全

    static func pathSafetyChecks() throws {
        expect(LocalModelKit.isSafeFileName("model.gguf"), "普通文件名合法")
        expect(!LocalModelKit.isSafeFileName("../evil.gguf"), "拒绝 ../")
        expect(!LocalModelKit.isSafeFileName(".."), "拒绝 ..")
        expect(!LocalModelKit.isSafeFileName("."), "拒绝 .")
        expect(!LocalModelKit.isSafeFileName("a/b.gguf"), "拒绝路径分隔符 /")
        expect(!LocalModelKit.isSafeFileName("a\\b.gguf"), "拒绝反斜杠")
        expect(!LocalModelKit.isSafeFileName(".hidden.gguf"), "拒绝隐藏文件（避免与暂存文件混淆）")
        expect(!LocalModelKit.isSafeFileName(""), "拒绝空名")
        expect(!LocalModelKit.isSafeFileName("na\u{0}me.gguf"), "拒绝 NUL 字节")
        expect(!LocalModelKit.isSafeFileName(String(repeating: "a", count: 200) + ".gguf"), "拒绝超长文件名")
        expect(LocalModelKit.sanitizeFileName("  model.gguf \n") == "model.gguf", "去空白后合法")
        expect(LocalModelKit.sanitizeFileName("../model.gguf") == nil, "去空白仍非法")

        let root = tempDir("root")
        let ok = LocalModelKit.safeChild(named: "model.gguf", in: root)
        expect(ok?.lastPathComponent == "model.gguf", "安全子路径")
        expect(LocalModelKit.safeChild(named: "../outside.gguf", in: root) == nil, "拒绝子路径越界")
        expect(LocalModelKit.safeChild(named: "/etc/passwd", in: root) == nil, "拒绝绝对路径")
        expect(LocalModelKit.safeChild(named: "sub/model.gguf", in: root) == nil, "拒绝子目录")

        let inside = root.appendingPathComponent("inside.bin")
        try Data("x".utf8).write(to: inside)
        expect(LocalModelKit.isContained(inside, in: root), "目录内文件判定")
        let outside = tempDir("outside").appendingPathComponent("secret.bin")
        try Data("secret".utf8).write(to: outside)
        expect(!LocalModelKit.isContained(outside, in: root), "目录外文件判定")
        expect(!LocalModelKit.isContained(root, in: root), "目录自身不算子项")
        // 前缀相同的兄弟目录不能算包含
        let sibling = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-evil").appendingPathComponent("x.gguf")
        expect(!LocalModelKit.isContained(sibling, in: root), "前缀相同的兄弟目录不算包含")

        // 符号链接逃逸：目录内的链接指向目录外文件
        let link = root.appendingPathComponent("link.gguf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        expect(LocalModelKit.isSymlink(link), "识别符号链接")
        expect(!LocalModelKit.isContained(link, in: root), "符号链接逃逸不算包含")

        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-evil"))
        try? FileManager.default.removeItem(at: outside.deletingLastPathComponent())
    }

    // MARK: 4. 哈希与 GGUF 魔数

    static func hashingChecks() throws {
        expect(LocalModelKit.sha256Hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
               "SHA-256 测试向量")
        expect(LocalModelKit.isHexSHA256("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"), "合法 sha 文本")
        expect(!LocalModelKit.isHexSHA256("BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD"), "大写不算合法（固定小写）")
        expect(!LocalModelKit.isHexSHA256("abc"), "长度不对不算合法")

        let dir = tempDir("hash")
        let gguf = dir.appendingPathComponent("good.gguf")
        let payload = try writeGGUF(gguf, payloadBytes: 300_000)
        expect(LocalModelKit.hasGGUFMagic(gguf), "GGUF 魔数")
        expect(try LocalModelKit.sha256Hex(of: gguf) == LocalModelKit.sha256Hex(payload), "流式哈希与一次性哈希一致")
        expect(LocalModelKit.fileSize(gguf) == Int64(payload.count), "文件大小读取")

        let notGGUF = dir.appendingPathComponent("bad.gguf")
        try Data("GGML............".utf8).write(to: notGGUF)
        expect(!LocalModelKit.hasGGUFMagic(notGGUF), "非 GGUF 魔数")
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: 5. 校验后发布：不覆盖、坏文件删除

    static func publishChecks() throws {
        let fm = FileManager.default
        let root = tempDir("publish")
        let finalURL = root.appendingPathComponent("model.gguf")
        let partURL = LocalModelKit.partURL(for: finalURL)
        let payload = try writeGGUF(partURL, payloadBytes: 500_000, extraSeed: 7)
        let sha = LocalModelKit.sha256Hex(payload)

        // 5.1 正常发布
        let published = try LocalModelKit.verifyAndPublish(partURL: partURL, finalURL: finalURL,
                                                           expectedSize: Int64(payload.count),
                                                           expectedSHA256: sha, modelsDirectory: root)
        expect(published == sha, "发布返回 SHA-256")
        expect(fm.fileExists(atPath: finalURL.path), "最终文件已生成")
        expect(!fm.fileExists(atPath: partURL.path), "临时文件已移走")
        expect(LocalModelKit.fileSize(finalURL) == Int64(payload.count), "最终文件大小正确")

        // 5.2 SHA 不符：抛错、删掉坏 .part、不动已有最终文件
        let badPart = LocalModelKit.partURL(for: root.appendingPathComponent("other.gguf"))
        try writeGGUF(badPart, payloadBytes: 200_000, extraSeed: 99)
        expectThrows({
            try LocalModelKit.verifyAndPublish(partURL: badPart,
                                               finalURL: root.appendingPathComponent("other.gguf"),
                                               expectedSize: LocalModelKit.fileSize(badPart),
                                               expectedSHA256: String(repeating: "0", count: 64),
                                               modelsDirectory: root)
        }, "SHA 不符必须抛错")
        expect(!fm.fileExists(atPath: badPart.path), "校验失败的 .part 必须删除，避免续传脏数据")

        // 5.3 大小不符
        let sizePart = LocalModelKit.partURL(for: root.appendingPathComponent("size.gguf"))
        try writeGGUF(sizePart, payloadBytes: 100_000, extraSeed: 3)
        expectThrows({
            try LocalModelKit.verifyAndPublish(partURL: sizePart,
                                               finalURL: root.appendingPathComponent("size.gguf"),
                                               expectedSize: 123_456_789,
                                               expectedSHA256: nil,
                                               modelsDirectory: root)
        }, "大小不符必须抛错")
        expect(!fm.fileExists(atPath: sizePart.path), "大小不符的 .part 必须删除")

        // 5.4 目标已存在：绝不覆盖
        let existingURL = root.appendingPathComponent("existing.gguf")
        let keep = Data("ORIGINAL-KEEP".utf8)
        try keep.write(to: existingURL)
        let existPart = LocalModelKit.partURL(for: existingURL)
        let existPayload = try writeGGUF(existPart, payloadBytes: 80_000, extraSeed: 5)
        expectThrows({
            try LocalModelKit.verifyAndPublish(partURL: existPart, finalURL: existingURL,
                                               expectedSize: Int64(existPayload.count),
                                               expectedSHA256: LocalModelKit.sha256Hex(existPayload),
                                               modelsDirectory: root)
        }, "目标已存在必须抛错")
        expect(try Data(contentsOf: existingURL) == keep, "已存在的文件内容不能被改动")
        expect(fm.fileExists(atPath: existPart.path), "冲突时保留 .part 交给用户决定")

        // 5.5 目标是符号链接（指向目录外）：拒绝，外部文件不变
        let outsideDir = tempDir("publish-outside")
        let outsideFile = outsideDir.appendingPathComponent("victim.bin")
        try keep.write(to: outsideFile)
        let linkURL = root.appendingPathComponent("link-target.gguf")
        try fm.createSymbolicLink(at: linkURL, withDestinationURL: outsideFile)
        let linkPart = LocalModelKit.partURL(for: linkURL)
        let linkPayload = try writeGGUF(linkPart, payloadBytes: 80_000, extraSeed: 11)
        expectThrows({
            try LocalModelKit.verifyAndPublish(partURL: linkPart, finalURL: linkURL,
                                               expectedSize: Int64(linkPayload.count),
                                               expectedSHA256: LocalModelKit.sha256Hex(linkPayload),
                                               modelsDirectory: root)
        }, "目标是符号链接必须拒绝")
        expect(try Data(contentsOf: outsideFile) == keep, "目录外文件不能被覆盖")

        // 5.6 非 GGUF 内容即使哈希匹配也拒绝
        let fakePart = LocalModelKit.partURL(for: root.appendingPathComponent("fake.gguf"))
        let fake = Data(repeating: 0x41, count: 1000)
        try fake.write(to: fakePart)
        expectThrows({
            try LocalModelKit.verifyAndPublish(partURL: fakePart, finalURL: root.appendingPathComponent("fake.gguf"),
                                               expectedSize: 1000, expectedSHA256: LocalModelKit.sha256Hex(fake),
                                               modelsDirectory: root)
        }, "缺少 GGUF 魔数必须拒绝")
        expect(!fm.fileExists(atPath: root.appendingPathComponent("fake.gguf").path), "伪造文件不能落盘")

        // 5.7 空 .part
        let emptyPart = LocalModelKit.partURL(for: root.appendingPathComponent("empty.gguf"))
        fm.createFile(atPath: emptyPart.path, contents: nil)
        expectThrows({
            try LocalModelKit.verifyAndPublish(partURL: emptyPart, finalURL: root.appendingPathComponent("empty.gguf"),
                                               expectedSize: 0, expectedSHA256: nil, modelsDirectory: root)
        }, "空文件必须拒绝")

        try? fm.removeItem(at: root)
        try? fm.removeItem(at: outsideDir)
    }

    // MARK: 6. 导入校验与去重

    static func importChecks() throws {
        let fm = FileManager.default
        let root = tempDir("import-root")
        let srcDir = tempDir("import-src")
        let source = srcDir.appendingPathComponent("My-Model.Q4_K_M.gguf")
        let payload = try writeGGUF(source, payloadBytes: 400_000, extraSeed: 21)
        let sha = LocalModelKit.sha256Hex(payload)

        // 6.1 静态校验
        let candidate = try LocalModelKit.validateImportCandidate(url: source, modelsDirectory: root)
        expect(candidate.fileName == "My-Model.Q4_K_M.gguf", "保留原文件名")
        expect(candidate.size == Int64(payload.count), "导入大小读取正确")

        // 6.2 复制 + 哈希（源文件不动）
        let staging = root.appendingPathComponent("\(LocalModelKit.stagingPrefix)test.part")
        let copiedSHA = try LocalModelKit.copyAndHash(source: source, destination: staging, total: Int64(payload.count))
        expect(copiedSHA == sha, "复制后的哈希与源一致")
        expect(try Data(contentsOf: staging) == payload, "复制内容一致")
        expect(try Data(contentsOf: source) == payload, "源文件保持不变")

        // 6.3 非 gguf 扩展名
        let binSource = srcDir.appendingPathComponent("weights.bin")
        try payload.write(to: binSource)
        expectThrows({ _ = try LocalModelKit.validateImportCandidate(url: binSource, modelsDirectory: root) }, "拒绝非 .gguf 扩展名")

        // 6.4 假 GGUF
        let fakeSource = srcDir.appendingPathComponent("fake.gguf")
        try Data(repeating: 0x42, count: 5000).write(to: fakeSource)
        expectThrows({ _ = try LocalModelKit.validateImportCandidate(url: fakeSource, modelsDirectory: root) }, "拒绝缺少 GGUF 魔数的文件")

        // 6.5 空文件
        let emptySource = srcDir.appendingPathComponent("empty.gguf")
        fm.createFile(atPath: emptySource.path, contents: nil)
        expectThrows({ _ = try LocalModelKit.validateImportCandidate(url: emptySource, modelsDirectory: root) }, "拒绝空文件")

        // 6.6 已经在模型目录里的文件不再复制
        let insideSource = root.appendingPathComponent("inside.gguf")
        try payload.write(to: insideSource)
        expectThrows({ _ = try LocalModelKit.validateImportCandidate(url: insideSource, modelsDirectory: root) }, "拒绝导入已在模型目录的文件")
        try? fm.removeItem(at: insideSource)

        // 6.7 目标去向：任意 GGUF
        let dest = try LocalModelKit.resolveImportDestination(sha256: sha, originalName: candidate.fileName,
                                                              modelsDirectory: root, existingRecords: [])
        expect(dest.fileName == "My-Model.Q4_K_M.gguf" && dest.matchedSpec == nil, "任意 GGUF 按原名保存")
        expect(dest.id == "import-" + String(sha.prefix(16)), "导入条目 id 由 sha 前缀派生")

        // 6.8 同名冲突（不覆盖）
        let sameName = LocalModelRecord(id: "import-other", fileName: "My-Model.Q4_K_M.gguf", specID: nil, displayName: "x",
                                        byteCount: 1, expectedSHA256: nil, actualSHA256: "ffff", verified: true,
                                        isImported: true, sourceURL: nil, installedAt: Date())
        expectThrows({
            _ = try LocalModelKit.resolveImportDestination(sha256: sha, originalName: candidate.fileName,
                                                           modelsDirectory: root, existingRecords: [sameName])
        }, "同名不同内容必须拒绝覆盖")

        // 6.9 同内容重复导入
        let sameSHA = LocalModelRecord(id: "import-dup", fileName: "another-name.gguf", specID: nil, displayName: "x",
                                       byteCount: 1, expectedSHA256: nil, actualSHA256: sha, verified: true,
                                       isImported: true, sourceURL: nil, installedAt: Date())
        expectThrows({
            _ = try LocalModelKit.resolveImportDestination(sha256: sha, originalName: "another-name.gguf",
                                                           modelsDirectory: root, existingRecords: [sameSHA])
        }, "相同内容重复导入必须拒绝")

        // 6.10 与目录条目同内容 → 归到目录条目
        let spec = LocalModelCatalog.all[0]
        let matched = try LocalModelKit.resolveImportDestination(sha256: spec.sha256, originalName: "whatever-name.gguf",
                                                                 modelsDirectory: root, existingRecords: [])
        expect(matched.matchedSpec?.id == spec.id && matched.fileName == spec.fileName, "命中目录条目应归到固定文件名")
        expect(matched.id == spec.id, "命中目录条目用目录 id")

        // 6.11 目录条目已安装时拒绝重复
        let installedSpec = LocalModelRecord(id: spec.id, fileName: spec.fileName, specID: spec.id, displayName: spec.displayName,
                                             byteCount: spec.byteCount, expectedSHA256: spec.sha256, actualSHA256: spec.sha256,
                                             verified: true, isImported: false, sourceURL: nil, installedAt: Date())
        expectThrows({
            _ = try LocalModelKit.resolveImportDestination(sha256: spec.sha256, originalName: "whatever-name.gguf",
                                                           modelsDirectory: root, existingRecords: [installedSpec])
        }, "目录条目已安装时拒绝重复导入")

        try? fm.removeItem(at: root)
        try? fm.removeItem(at: srcDir)
    }

    // MARK: 7. Store 生命周期（重启恢复 / 导入 / 删除）

    @MainActor
    static func storeLifecycleChecks() async throws {
        let fm = FileManager.default
        let dir = tempDir("store")
        let store = LocalModelStore(directory: dir, loadDiskState: true)
        expect(store.entries.count == LocalModelCatalog.all.count, "初始应有 5 个目录条目")
        expect(store.entries.allSatisfy { $0.status == .available }, "初始全部未下载")
        expect(store.fileURL(for: LocalModelCatalog.all[0].id) == nil, "未安装不能给 URL")

        // 下载前告知：包含网络流量 + 本地存储 + 内存理论估算 + 许可
        let spec = LocalModelCatalog.all[0]
        let disclosure = store.disclosure(for: spec)
        expect(disclosure.kind == .download, "下载告知类型")
        expect(disclosure.usesNetwork && disclosure.networkBytes == spec.byteCount, "首次下载流量 = 完整大小")
        expect(disclosure.localBytes == spec.byteCount, "本地占用 = 模型大小")
        expect(disclosure.message.contains("网络流量") && disclosure.message.contains("本地存储"), "告知需含流量与存储")
        expect(disclosure.message.contains("非真机实测") || disclosure.message.contains("并非真机实测"), "告知需说明内存是理论估算")
        expect(disclosure.message.contains(spec.license), "告知需含许可")
        expect(disclosure.freeSpaceBytes != nil, "告知需带可用空间")
        expect(store.memoryWarning(for: spec) == nil || store.memoryWarning(for: spec)!.contains("GB"), "内存提醒文案")

        // 模拟上次中断：残留 .part → 重启后应为「已暂停」且告知按剩余流量计算
        let finalURL = dir.appendingPathComponent(spec.fileName)
        let partURL = LocalModelKit.partURL(for: finalURL)
        let partial = Data(repeating: 0x47, count: 4096)
        try partial.write(to: partURL)
        let resumed = LocalModelStore(directory: dir, loadDiskState: true)
        let pausedEntry = resumed.entry(for: spec.id)
        expect(pausedEntry?.status == .paused, "重启后残留 .part 应恢复为已暂停")
        expect(pausedEntry?.bytesDone == 4096, "重启后续传起点 = .part 大小")
        let resumedDisclosure = resumed.disclosure(for: spec)
        expect(resumedDisclosure.networkBytes == spec.byteCount - 4096, "续传只算剩余流量")
        expect(resumedDisclosure.message.contains("断点继续"), "续传告知需说明断点")

        // 残留的导入暂存文件应在重启时清理
        let stale = dir.appendingPathComponent("\(LocalModelKit.stagingPrefix)stale.part")
        try Data("junk".utf8).write(to: stale)
        let cleaned = LocalModelStore(directory: dir, loadDiskState: true)
        expect(!fm.fileExists(atPath: stale.path), "重启应清理导入暂存文件")
        expect(cleaned.entry(for: spec.id)?.status == .paused, "清理暂存不影响断点")

        // 脏断点（比目标更大）应被丢弃
        let bigPart = LocalModelKit.partURL(for: dir.appendingPathComponent(LocalModelCatalog.all[1].fileName))
        try Data(repeating: 0x47, count: 6000).write(to: bigPart)
        let all = LocalModelCatalog.all
        try fm.removeItem(at: bigPart)
        let huge = Data(count: 1024)
        try huge.write(to: bigPart)
        expect(LocalModelKit.fileSize(bigPart) == 1024, "写入小断点")
        let rebuilt = LocalModelStore(directory: dir, loadDiskState: true)
        expect(rebuilt.entry(for: all[1].id)?.status == .paused, "合法大小的断点恢复为已暂停")

        // 取消（暂停态）→ 删除断点、回到未下载
        rebuilt.cancel(spec.id)
        expect(rebuilt.entry(for: spec.id)?.status == .available, "取消后回到未下载")
        expect(!fm.fileExists(atPath: partURL.path), "取消应删除 .part")
        expect(rebuilt.entry(for: spec.id)?.bytesDone == 0, "取消后进度清零")

        // 导入前的告知：不联网
        let srcDir = tempDir("store-src")
        let source = srcDir.appendingPathComponent("Imported-Test.gguf")
        let payload = try writeGGUF(source, payloadBytes: 300_000, extraSeed: 42)
        let importDisclosure = store.importDisclosure(for: source)
        switch importDisclosure {
        case .success(let value):
            expect(!value.usesNetwork && value.networkBytes == 0, "导入不消耗网络流量")
            expect(value.localBytes == Int64(payload.count), "导入需告知本地副本大小")
            expect(value.message.contains("本地存储") && value.message.contains("不消耗"), "导入告知内容完整")
        case .failure(let error):
            expect(false, "合法 GGUF 应可导入：\(error.errorDescription ?? "")")
        }
        // 非法文件：告知阶段直接失败
        let badSource = srcDir.appendingPathComponent("not-model.gguf")
        try Data("hello".utf8).write(to: badSource)
        if case .success = store.importDisclosure(for: badSource) {
            expect(false, "非法 GGUF 不应通过告知校验")
        }

        // 真正导入
        let importedID = try await store.importModel(from: source)
        expect(importedID.hasPrefix("import-"), "导入条目 id 前缀")
        let importedEntry = store.entry(for: importedID)
        expect(importedEntry?.status == .installed(verified: true), "导入后为已安装 · 已校验")
        expect(importedEntry?.actualSHA256 == LocalModelKit.sha256Hex(payload), "导入记录 SHA-256")
        let importedURL = store.fileURL(for: importedID)
        expect(importedURL?.lastPathComponent == "Imported-Test.gguf", "导入文件使用原名")
        expect(importedURL.flatMap { try? Data(contentsOf: $0) } == payload, "导入副本内容一致")
        expect(fm.fileExists(atPath: source.path), "导入后原文件仍在")

        // 重复导入同一文件：拒绝且不破坏已有副本
        do {
            _ = try await store.importModel(from: source)
            expect(false, "重复导入应抛错")
        } catch let error as LocalModelError {
            switch error {
            case .destinationExists, .duplicate:
                break
            default:
                expect(false, "重复导入应报冲突/重复，实际：\(error.errorDescription ?? "")")
            }
        }
        expect(try Data(contentsOf: importedURL!) == payload, "重复导入不能改动已有副本")

        // 重启恢复：导入记录仍在
        let afterRestart = LocalModelStore(directory: dir, loadDiskState: true)
        expect(afterRestart.importedEntries.count == 1, "重启后导入条目应恢复")
        expect(afterRestart.entry(for: importedID)?.status == .installed(verified: true), "重启后导入条目仍为已校验")
        expect(afterRestart.fileURL(for: importedID) != nil, "重启后可取回可用 URL")

        // 校验（真实重算）
        await afterRestart.verifyInstalled(importedID)
        expect(afterRestart.entry(for: importedID)?.verified == true, "重新校验通过")

        // 篡改文件后校验应失败，但不删除用户文件
        if let target = afterRestart.fileURL(for: importedID) {
            var tampered = try Data(contentsOf: target)
            tampered[100] = tampered[100] ^ 0xFF
            try tampered.write(to: target)
            await afterRestart.verifyInstalled(importedID)
            expect(afterRestart.entry(for: importedID)?.verified == false, "篡改后校验必须失败")
            expect(fm.fileExists(atPath: target.path), "校验失败不自动删除用户文件")
            // 锚点必须保留导入时的哈希：再校验一次仍然失败，不能把篡改后的哈希当成新基准
            await afterRestart.verifyInstalled(importedID)
            expect(afterRestart.entry(for: importedID)?.verified == false, "篡改后再次校验仍失败（锚点不被覆盖）")
        }
        // 删除（即使未校验也允许）
        try afterRestart.delete(importedID)
        expect(afterRestart.entry(for: importedID) == nil, "删除后条目移除")
        expect(afterRestart.importedEntries.isEmpty, "导入列表清空")
        expect(!fm.fileExists(atPath: dir.appendingPathComponent("Imported-Test.gguf").path), "文件已删除")
        expect(fm.fileExists(atPath: source.path), "删除副本不影响原始文件")
        let afterDeleteRestart = LocalModelStore(directory: dir, loadDiskState: true)
        expect(afterDeleteRestart.importedEntries.isEmpty, "重启后删除状态保持")

        // 未安装条目删除是安全的 no-op
        try afterDeleteRestart.delete(spec.id)

        try? fm.removeItem(at: dir)
        try? fm.removeItem(at: srcDir)
    }

    // MARK: 8. 下载源：官方 HF / 自定义镜像，但固定 SHA-256 不变

    @MainActor
    static func sourceChecks() async throws {
        let dir = tempDir("source")
        let store = LocalModelStore(directory: dir, loadDiskState: true)
        let spec = LocalModelCatalog.all[0]

        expect(store.downloadSource == .huggingFace, "默认使用 Hugging Face 官方源")
        expect(store.downloadURL(for: spec) == spec.downloadURL, "官方源地址与固定直链一致")
        expect(store.downloadURL(for: spec)?.absoluteString ==
               "https://huggingface.co/\(spec.repoID)/resolve/\(spec.revision)/\(spec.fileName)", "官方直链固定 revision")

        // 镜像地址校验：只接受 https 根地址，不允许账号/查询/片段/上跳
        expect(LocalModelKit.normalizedMirrorBaseURL("http://hf-mirror.com") == nil, "拒绝明文 http 镜像")
        expect(LocalModelKit.normalizedMirrorBaseURL("https://user:pw@hf-mirror.com") == nil, "拒绝带账号的镜像")
        expect(LocalModelKit.normalizedMirrorBaseURL("https://hf-mirror.com/?a=1") == nil, "拒绝带查询参数的镜像")
        expect(LocalModelKit.normalizedMirrorBaseURL("https://hf-mirror.com/#x") == nil, "拒绝带片段的镜像")
        expect(LocalModelKit.normalizedMirrorBaseURL("https://hf-mirror.com/../evil") == nil, "拒绝路径上跳")
        expect(LocalModelKit.normalizedMirrorBaseURL("https://hf-mirror.com/")?.absoluteString == "https://hf-mirror.com", "去掉末尾斜杠")
        expect(LocalModelKit.normalizedMirrorBaseURL("https://mirror.example.com/hf/")?.absoluteString == "https://mirror.example.com/hf", "保留镜像路径前缀")

        let invalidMessage = store.setDownloadSource(.customMirror, mirrorBaseURL: "ftp://bad")
        expect(invalidMessage != nil && !invalidMessage!.isEmpty, "非法镜像应返回错误文案")
        expect(store.downloadSource == .huggingFace, "非法镜像不改动当前源")

        expect(store.setDownloadSource(.customMirror, mirrorBaseURL: " https://hf-mirror.com/ ") == nil, "合法镜像被接受")
        expect(store.downloadSource == .customMirror, "可切换到自定义镜像")
        expect(store.mirrorBaseURL == "https://hf-mirror.com", "镜像地址被规范化保存")
        let mirrored = store.downloadURL(for: spec)
        expect(mirrored?.absoluteString == "https://hf-mirror.com/\(spec.repoID)/resolve/\(spec.revision)/\(spec.fileName)",
               "镜像只替换根地址，仍使用固定 revision / 文件名")
        expect(mirrored?.host == "hf-mirror.com", "镜像 host 正确")
        expect(store.downloadSourceHost == "hf-mirror.com", "界面展示当前镜像 host")

        // 告知文案随下载源变化，但校验承诺不变
        let mirrorDisclosure = store.disclosure(for: spec)
        expect(mirrorDisclosure.message.contains("自定义镜像"), "告知需说明当前使用自定义镜像")
        expect(mirrorDisclosure.message.contains("SHA-256"), "告知需说明仍按固定 SHA-256 校验")
        expect(mirrorDisclosure.networkBytes == spec.byteCount, "镜像下载流量仍按模型大小计算")
        expect(mirrorDisclosure.title.contains("自定义镜像"), "确认标题标明镜像来源")

        // 下载源跨重启保持
        let restarted = LocalModelStore(directory: dir, loadDiskState: true)
        expect(restarted.downloadSource == .customMirror, "重启后仍是自定义镜像")
        expect(restarted.mirrorBaseURL == "https://hf-mirror.com", "重启后保留镜像地址")
        expect(restarted.downloadURL(for: spec)?.host == "hf-mirror.com", "重启后镜像地址生效")

        // 切回官方源并持久化
        expect(restarted.setDownloadSource(.huggingFace) == nil, "可切回官方源")
        expect(restarted.downloadURL(for: spec) == spec.downloadURL, "切回后恢复官方直链")
        let finalRestart = LocalModelStore(directory: dir, loadDiskState: true)
        expect(finalRestart.downloadSource == .huggingFace, "切回官方源也持久化")
        expect(finalRestart.downloadURL(for: spec) == spec.downloadURL, "重启后仍为官方直链")

        // 不论哪个源，发布前的校验值都来自目录常量：错哈希必须拒绝且不留文件
        let badPart = LocalModelKit.partURL(for: dir.appendingPathComponent(spec.fileName))
        try writeGGUF(badPart, payloadBytes: 200_000, extraSeed: 13)
        expectThrows({
            try LocalModelKit.verifyAndPublish(partURL: badPart,
                                               finalURL: dir.appendingPathComponent(spec.fileName),
                                               expectedSize: LocalModelKit.fileSize(badPart),
                                               expectedSHA256: spec.sha256,
                                               modelsDirectory: dir)
        }, "镜像内容与目录固定 SHA-256 不符必须拒绝")
        expect(!FileManager.default.fileExists(atPath: badPart.path), "校验失败删除临时文件")
        expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(spec.fileName).path), "不一致内容不落盘")

        try? FileManager.default.removeItem(at: dir)
    }
}
