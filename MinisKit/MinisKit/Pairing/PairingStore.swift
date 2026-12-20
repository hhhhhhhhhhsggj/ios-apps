import SwiftUI
import UniformTypeIdentifiers

// 配对文件存储与运行时状态。
// - 配对文件原文保存在 Documents/Pairing/ 下（iOS 文件保护 complete）；
// - pairing.json 只保存元数据与公钥指纹，不写私钥；
// - 探测结果都来自真实的 sysctl / Network.framework 调用。

struct ProbeLine: Identifiable, Equatable {
    let id = UUID()
    let host: String
    let result: PairingRuntime.ProbeResult
}

@MainActor
final class PairingStore: ObservableObject {
    static let shared = PairingStore()

    @Published private(set) var records: [PairingRecord] = []
    @Published private(set) var logs: [String] = []
    @Published private(set) var lastProbe: [ProbeLine] = []
    @Published private(set) var deviceInfo: LocalDeviceInfo?
    @Published private(set) var processes: [ProcessEntry] = []
    @Published private(set) var processNote = ""
    @Published private(set) var busy = false
    @Published private(set) var lastSummary = ""

    private let fm = FileManager.default
    private let maxPairingBytes = 1_048_576

    let root: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pairing", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private var metaFile: URL { root.appendingPathComponent("pairing.json") }

    private init() {
        load()
    }

    // MARK: 日志

    func log(_ text: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        logs.insert("[\(stamp)] \(text)", at: 0)
        if logs.count > 200 { logs.removeLast(100) }
    }

    // MARK: 持久化

    private func load() {
        guard let d = try? Data(contentsOf: metaFile),
              let list = try? JSONDecoder().decode([PairingRecord].self, from: d) else { return }
        records = list
    }

    private func saveMeta() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(records) {
            try? d.write(to: metaFile, options: .atomic)
        }
    }

    // MARK: 导入 / 删除

    /// 导入配对文件（从文件选择器得到的 URL 或分享进入的数据）
    @discardableResult
    func importPairing(from url: URL, move: Bool = false) throws -> PairingRecord {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let record = try importPairing(data: data, suggestedName: url.lastPathComponent)
        if move { try? fm.removeItem(at: url) }
        return record
    }

    @discardableResult
    func importPairing(data: Data, suggestedName: String = "pairing.plist") throws -> PairingRecord {
        guard data.count <= maxPairingBytes else {
            throw PairingCodecError.frameTooLarge(data.count)
        }
        let parsed = try LockdownCodec.parsePairing(data)
        let name = "\(UUID().uuidString).plist"
        let dst = root.appendingPathComponent(name)
        try data.write(to: dst, options: .atomic)
        // iOS 文件保护：设备解锁后才可读
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dst.path)

        let fp = LockdownCodec.fingerprint(parsed.publicKey.isEmpty
                                           ? (parsed.deviceCertificate ?? Data())
                                           : parsed.publicKey)
        let record = PairingRecord(
            identifier: parsed.identifier,
            deviceName: parsed.deviceName,
            productType: parsed.productType,
            iosVersion: parsed.iosVersion,
            publicKeyFingerprint: fp,
            publicKeyBytes: parsed.publicKey.count,
            hasHostCertificate: parsed.hostCertificate != nil,
            hasHostPrivateKey: parsed.hostPrivateKey != nil,
            hasDeviceCertificate: parsed.deviceCertificate != nil,
            hasRootCertificate: parsed.rootCertificate != nil,
            hasEscrowBag: parsed.escrowBag != nil,
            hasSystemBUID: parsed.systemBUID != nil,
            wifiMACAddress: parsed.wifiMACAddress,
            format: parsed.format,
            fileName: name,
            importedAt: Date(),
            lastCheckedAt: nil,
            lastCheckNote: nil)

        // 同一 identifier 重复导入时替换旧记录，并删除旧文件
        if let i = records.firstIndex(where: { $0.identifier == record.identifier }) {
            let old = records[i]
            try? fm.removeItem(at: root.appendingPathComponent(old.fileName))
            records[i] = record
        } else {
            records.insert(record, at: 0)
        }
        saveMeta()
        log("已导入配对文件 \(suggestedName) · 格式 \(record.format) · 指纹 \(record.publicKeyFingerprint)")
        return record
    }

    func activeRecord() -> PairingRecord? {
        records.first
    }

    func fileURL(for record: PairingRecord) -> URL {
        root.appendingPathComponent(record.fileName)
    }

    func remove(_ record: PairingRecord) {
        records.removeAll { $0.id == record.id }
        try? fm.removeItem(at: root.appendingPathComponent(record.fileName))
        saveMeta()
        log("已移除配对记录 \(record.identifier)（文件已删除）")
    }

    func removeAll() {
        for r in records {
            try? fm.removeItem(at: root.appendingPathComponent(r.fileName))
        }
        records.removeAll()
        saveMeta()
        lastProbe = []
        lastSummary = ""
        log("已清空全部配对记录")
    }

    // MARK: 能力

    var capabilities: [PairingCapability] {
        PairingCapabilities.all(hasPairing: !records.isEmpty)
    }

    var statusText: String {
        if records.isEmpty { return "未导入配对文件" }
        return "已导入 \(records.count) 个 · \(records.first?.format ?? "未知格式")"
    }

    // MARK: 刷新本机信息

    func refreshDeviceInfo() {
        deviceInfo = PairingRuntime.deviceInfo()
    }

    func refreshProcesses() {
        let r = PairingRuntime.processList()
        processes = r.entries
        processNote = r.note
    }

    // MARK: 真实探测

    func probe(extraHost: String? = nil, port: UInt16 = 62078) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let results = await PairingRuntime.probeLockdown(extraHost: extraHost, port: port)
        lastProbe = results.map { ProbeLine(host: $0.host, result: $0.result) }
        let summary = results.map { "\($0.host):\(port) \(PairingRuntime.describe($0.result))" }.joined(separator: "；")
        lastSummary = summary
        log("lockdownd 探测 · \(summary)")

        if let i = records.firstIndex(where: { $0.id == records[0].id }) {
            records[i].lastCheckedAt = Date()
            let anyOpen = results.contains { $0.result == .reachable }
            records[i].lastCheckNote = anyOpen ? "本机 62078 端口开放；TLS 握手受 SecIdentity 限制" : "本机 62078 端口未开放（可能未连 Wi-Fi 或未开启 Wi-Fi 同步）"
            saveMeta()
        }
    }

    // MARK: 供 AI 工具使用的纯文本摘要

    func statusReport() -> String {
        var lines: [String] = []
        lines.append("配对状态：\(statusText)")
        if records.isEmpty {
            lines.append("提示：配对文件只能在界面里用文件选择器导入（AI 不能代替用户选文件）。")
        }
        for r in records {
            lines.append("- ID \(r.identifier) · 格式 \(r.format) · 指纹 \(r.publicKeyFingerprint) · 导入于 \(r.importedAt.formatted(date: .abbreviated, time: .shortened))")
            if let n = r.lastCheckNote { lines.append("  最近检查：\(n)") }
        }
        let info = deviceInfo ?? PairingRuntime.deviceInfo()
        lines.append("本机：\(info.model) \(info.machine) · \(info.systemName) \(info.systemVersion) · 内存 \(info.physicalMemoryMB) MB · Lumo \(info.bundleVersion)(\(info.bundleBuild)) · pid \(info.processIdentifier)")
        return lines.joined(separator: "\n")
    }

    func capabilitiesReport() -> String {
        capabilities.map { c in
            "\(c.status.label) · \(c.title)：\(c.detail)" + (c.alternative.isEmpty ? "" : "（替代：\(c.alternative)）")
        }.joined(separator: "\n")
    }

    func probeReport() -> String {
        if lastProbe.isEmpty { return "尚未探测。请先调用 action=probe。" }
        return lastSummary
    }

    func processReport() -> String {
        let head = processNote.isEmpty ? "尚未刷新进程列表。请先调用 action=processes。" : processNote
        let body = processes.prefix(80).map { "\($0.pid) ppid=\($0.ppid) \($0.name)" }.joined(separator: "\n")
        return head + (body.isEmpty ? "" : "\n" + body)
    }
}
