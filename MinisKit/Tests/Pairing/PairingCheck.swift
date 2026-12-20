import Foundation

// 配对文件解析 + lockdown 帧编解码 + 能力矩阵的独立校验（不依赖 UIKit / SwiftUI / App）。
// 编译运行（macOS）：
//   xcrun --sdk macosx swiftc -parse-as-library \
//     MinisKit/Pairing/PairingModels.swift MinisKit/Pairing/PairingHash.swift \
//     Tests/Pairing/PairingCheck.swift -o /tmp/lumo-pairing
//   /tmp/lumo-pairing
//
// 覆盖：jitterbugpair 格式（32 字节 ed25519 钥匙 + 16 字节 alt_irk）能导入；
//       idevicepair 格式（HostCertificate/DeviceCertificate 等）能识别；
//       缺 identifier / 缺密钥 / 长度异常被拒绝；
//       lockdown 帧 4 字节大端长度 + XML plist 往返；流式多帧与剩余缓冲；
//       超大帧拒绝；能力清单完整且标注状态。

struct PairingTestFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

@main
struct PairingCheck {
    static func expect(_ condition: Bool, _ message: String, line: UInt = #line) throws {
        if !condition { throw PairingTestFailure(message: "第 \(line) 行断言失败：\(message)") }
    }

    static func main() throws {
        do {
            try run()
            print("pairing-check: 全部通过")
        } catch {
            fputs("pairing-check: 失败 - \(error)\n", stderr)
            exit(1)
        }
    }

    static func plist(_ dict: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    static func run() throws {
        // 1) jitterbugpair 格式（与用户提供的 pairingFile.plist 同样的字段结构）
        let jb: [String: Any] = [
            "public_key": Data((0..<32).map { UInt8($0) }),
            "private_key": Data((0..<32).map { UInt8(255 - $0) }),
            "identifier": "11111111-2222-3333-4444-555555555555",
            "alt_irk": Data(repeating: 0xAB, count: 16)
        ]
        let parsed = try LockdownCodec.parsePairing(try plist(jb))
        try expect(parsed.identifier == "11111111-2222-3333-4444-555555555555", "identifier 应解析")
        try expect(parsed.publicKey.count == 32 && parsed.privateKey.count == 32, "ed25519 钥匙应为 32 字节")
        try expect(parsed.format == "jitterbugpair", "应识别为 jitterbugpair，实际 \(parsed.format)")
        try expect(parsed.hostCertificate == nil && parsed.deviceCertificate == nil, "jitterbugpair 无证书")
        let fp = LockdownCodec.fingerprint(parsed.publicKey)
        try expect(fp.hasSuffix("…") && fp.count == 17, "指纹应为 16 位十六进制加省略号：\(fp)")
        try expect(fp != LockdownCodec.fingerprint(parsed.privateKey), "公钥和私钥指纹不应相同")

        // 2) idevicepair 格式（电脑上 idevicepair pair 生成）
        let cert = Data(repeating: 0x30, count: 800)
        let key = Data(repeating: 0x41, count: 1680)
        let idev: [String: Any] = [
            "DeviceCertificate": cert,
            "HostCertificate": cert,
            "RootCertificate": cert,
            "HostPrivateKey": key,
            "DevicePublicKey": Data(repeating: 0x55, count: 270),
            "RootPrivateKey": key,
            "EscrowBag": Data(repeating: 0x77, count: 32),
            "SystemBUID": "00008110-0000000000000000",
            "WiFiMACAddress": "aa:bb:cc:dd:ee:ff",
            "UniqueDeviceID": "00008110-000123456789ABCD",
            "ProductType": "iPhone15,2",
            "ProductVersion": "17.5",
            "DeviceName": "Test iPhone"
        ]
        let p2 = try LockdownCodec.parsePairing(try plist(idev))
        try expect(p2.identifier == "00008110-000123456789ABCD", "应取 UniqueDeviceID")
        try expect(p2.format == "idevicepair", "应识别为 idevicepair，实际 \(p2.format)")
        try expect(p2.escrowBag != nil && p2.systemBUID != nil && p2.wifiMACAddress == "aa:bb:cc:dd:ee:ff", "扩展字段应解析")
        try expect(p2.deviceName == "Test iPhone" && p2.productType == "iPhone15,2" && p2.iosVersion == "17.5", "设备信息应解析")

        // 3) 拒绝异常文件
        func rejects(_ dict: [String: Any], _ note: String) throws {
            var ok = false
            do { _ = try LockdownCodec.parsePairing(try plist(dict)) } catch { ok = true }
            try expect(ok, "应拒绝：\(note)")
        }
        try rejects(["public_key": Data(repeating: 1, count: 32)], "缺 identifier")
        try rejects(["identifier": "x", "alt_irk": Data(repeating: 1, count: 16)], "缺密钥")
        try rejects(["identifier": "x", "public_key": Data(repeating: 1, count: 5)], "公钥长度异常")
        try rejects(["identifier": "x", "public_key": Data(repeating: 1, count: 32), "alt_irk": Data(repeating: 1, count: 8)], "alt_irk 长度异常")
        try rejects(["identifier": "x", "public_key": Data(repeating: 1, count: 32), "HostPrivateKey": Data(repeating: 1, count: 10)], "HostPrivateKey 过短")

        var emptyRejected = false
        do { _ = try LockdownCodec.parsePairing(Data()) } catch { emptyRejected = true }
        try expect(emptyRejected, "空文件应拒绝")
        var textRejected = false
        do { _ = try LockdownCodec.parsePairing(Data("not a plist".utf8)) } catch { textRejected = true }
        try expect(textRejected, "非 plist 应拒绝")

        // 4) 请求构造
        try expect(LockdownCodec.queryType()["Request"] as? String == "QueryType", "QueryType")
        try expect(LockdownCodec.getValue("ProductVersion")["Key"] as? String == "ProductVersion", "GetValue")
        try expect(LockdownCodec.startService("com.apple.debugserver.DVTSecureSocketProxy")["Service"] as? String == "com.apple.debugserver.DVTSecureSocketProxy", "StartService")
        try expect(LockdownCodec.pairingRecordMessage(deviceID: "abc")["PairRecord"] as? String == "abc", "PairRecord")

        // 5) 帧往返
        let msg: [String: Any] = ["Label": "Lumo", "Request": "GetValue", "Key": "DeviceName"]
        let framed = try LockdownCodec.frame(msg)
        let len = Endian.readBE32(framed)
        try expect(Int(len) == framed.count - 4, "长度头应等于 plist 字节数")
        try expect(framed[0] == 0 && framed[1] == 0, "大端长度头高字节为 0")
        let one = try LockdownCodec.unframe(framed)
        try expect(one != nil && one!.consumed == framed.count, "应解出一帧")
        try expect(one!.message["Key"] as? String == "DeviceName", "帧内容应一致")
        try expect(try LockdownCodec.unframe(framed.prefix(3)) == nil, "不足 4 字节应返回 nil")
        try expect(try LockdownCodec.unframe(framed.dropLast()) == nil, "不完整帧应返回 nil")

        // 6) 流式多帧 + 剩余
        let resp: [String: Any] = ["Request": "GetValue", "Value": "Lumo-Test", "Error": "InvalidHostID"]
        let two = try LockdownCodec.frame(msg) + LockdownCodec.frame(resp) + Data([0, 0, 0, 99, 1, 2])
        let all = try LockdownCodec.unframeAll(two)
        try expect(all.messages.count == 2, "应解出 2 帧，实际 \(all.messages.count)")
        try expect(all.remaining.count == 6, "应剩下 6 字节")
        try expect(LockdownCodec.isError(all.messages[1]) == "InvalidHostID", "应读出 Error")

        // 7) 非法长度头
        var badHeader = Data([0, 0, 0, 0])
        badHeader.append(Data(repeating: 0, count: 20))
        var badRejected = false
        do { _ = try LockdownCodec.unframe(badHeader) } catch { badRejected = true }
        try expect(badRejected, "长度为 0 的帧应拒绝")
        var huge = Data([0xFF, 0xFF, 0xFF, 0xFF])
        huge.append(Data(repeating: 0, count: 8))
        var hugeRejected = false
        do { _ = try LockdownCodec.unframe(huge) } catch { hugeRejected = true }
        try expect(hugeRejected, "超大长度应拒绝")

        // 8) 能力矩阵
        let none = PairingCapabilities.all(hasPairing: false)
        let some = PairingCapabilities.all(hasPairing: true)
        try expect(none.count == some.count && some.count >= 8, "能力数量应一致且不少于 8 项")
        try expect(Set(some.map { $0.key }).count == some.count, "能力 key 不应重复")
        for c in some {
            try expect(!c.detail.isEmpty, "\(c.key) 缺少说明")
        }
        let byKey = Dictionary(uniqueKeysWithValues: some.map { ($0.key, $0) })
        try expect(byKey["pairing.sandboxEscape"]?.status == .impossible, "跨 App 沙盒应标为做不到")
        try expect(byKey["pairing.import"]?.status == .available, "导入应标为可用")
        try expect(byKey["pairing.import"]?.status == .limited || none[0].status == .limited, "未导入时导入项为受限")
        try expect(byKey["pairing.lockdownProbe"]?.status == .available, "端口探测应可用")
        try expect(byKey["pairing.lockdownQuery"]?.status == .blocked, "TLS lockdown 查询应标注受限")
        try expect(byKey["pairing.debugserver"]?.status == .blocked, "debugserver 应标注受限")
        for c in some {
            if c.status != .available {
                try expect(!c.alternative.isEmpty, "\(c.key) 受限制时必须有替代方案")
            }
        }

        // 9) 配对记录模型可编码解码
        let record = PairingRecord(
            identifier: parsed.identifier,
            publicKeyFingerprint: fp,
            publicKeyBytes: 32,
            hasHostCertificate: false,
            hasHostPrivateKey: false,
            hasDeviceCertificate: false,
            hasRootCertificate: false,
            hasEscrowBag: false,
            hasSystemBUID: false,
            format: parsed.format,
            fileName: "x.plist",
            importedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(record)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(PairingRecord.self, from: data)
        try expect(back.identifier == record.identifier && back.publicKeyFingerprint == fp, "记录往返一致")
        let text = String(decoding: data, as: UTF8.self)
        try expect(!text.contains("private_key") && !text.contains("public_key\""), "元数据不应包含密钥字段原文")
    }
}
