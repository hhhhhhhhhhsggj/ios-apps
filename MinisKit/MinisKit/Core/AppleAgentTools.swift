import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

/// Lumo 原生 Apple 工具：PDF、图片、二维码 / 条码、压缩包清单与文件夹对比。
///
/// 设计约束（与 ToolRunner 现有约定一致）：
/// - 只读工具不写任何文件；生成文件的工具只允许「主任务 + 标准及以上权限 + work/ 下新文件」。
/// - 所有输入路径都先过 `ToolPath`，只接受 `work/` 内的普通文件：拒绝 `..`、隐藏文件、符号链接、设备 / 管道等特殊文件。
/// - 尺寸、像素、页数、条目数、输出字节数都有上限，避免一次调用拖垮手机内存。
/// - 不联网、不调用模型、不引入第三方依赖；只用 iOS 17 自带的 PDFKit / Vision / CoreImage / ImageIO / CryptoKit。
/// - 写文件前必须经过 `AskBus` 向用户确认，取消即不落盘；并发写入同一路径会被互斥保护；永不覆盖已有文件。
enum AppleAgentTools {
    typealias Args = [String: Any]

    /// 只读工具：不产生任何文件，可在「只读」权限下使用。
    static let readOnly: Set<String> = [
        "pdf_text", "image_exif", "image_palette", "image_similarity",
        "barcode_scan", "zip_list", "dir_compare"
    ]

    /// 展示名称，供工具箱 / ToolGuide / 审计使用。
    static let titles: [String: String] = [
        "pdf_text": "PDF 文本提取",
        "pdf_merge": "PDF 合并",
        "pdf_extract": "PDF 拆页",
        "pdf_render": "PDF 转图片",
        "image_resize": "图片缩放与格式转换",
        "image_exif": "照片 EXIF 信息",
        "image_palette": "提取图片调色板",
        "image_similarity": "图片相似度（Vision）",
        "barcode_scan": "二维码 / 条码识别",
        "qr_create": "生成二维码",
        "zip_list": "压缩包清单（ZIP）",
        "dir_compare": "文件夹对比"
    ]

    static let specs: [ToolSpec] = [
        ToolSpec(name: "pdf_text",
                 description: "读取 work/ 内本地 PDF 的文字层并按页输出，不联网。可指定页范围；扫描件没有文字层时会提示先转图再 OCR。",
                 parameters: [
                    "path": ["type": "string", "description": "work/ 内的 .pdf 路径，例如 work/report.pdf"],
                    "pages": ["type": "string", "description": "页范围，例如 1-3,5；默认前 5 页，单次最多 30 页"],
                    "max_chars": ["type": "integer", "description": "最多返回多少字，400–20000，默认 6000"]
                 ],
                 required: ["path"]),

        ToolSpec(name: "pdf_merge",
                 description: "把 2–8 个本地 PDF 按顺序合并成一个新 PDF，写入 work/ 下的新文件。会弹确认框，只新增不覆盖。",
                 parameters: [
                    "paths": ["type": "string", "description": "PDF 路径，每行一个，2–8 个，例如 work/a.pdf\\nwork/b.pdf"],
                    "output": ["type": "string", "description": "新文件名，例如 work/merged.pdf（不能已存在）"]
                 ],
                 required: ["paths", "output"]),

        ToolSpec(name: "pdf_extract",
                 description: "从本地 PDF 里按页范围抽出若干页，另存为 work/ 下的新 PDF。会弹确认框，只新增不覆盖。",
                 parameters: [
                    "path": ["type": "string", "description": "work/ 内的 .pdf 路径"],
                    "pages": ["type": "string", "description": "要抽出的页，例如 1-2,8；单次最多 60 页"],
                    "output": ["type": "string", "description": "新文件名，例如 work/pages.pdf（不能已存在）"]
                 ],
                 required: ["path", "pages", "output"]),

        ToolSpec(name: "pdf_render",
                 description: "把本地 PDF 的某一页渲染成 PNG/JPEG 图片，存到 work/ 下的新文件；配合 ocr 可读扫描件。会弹确认框。",
                 parameters: [
                    "path": ["type": "string", "description": "work/ 内的 .pdf 路径"],
                    "page": ["type": "integer", "description": "第几页，从 1 开始，默认 1"],
                    "width": ["type": "integer", "description": "图片宽度像素，320–2048，默认 1200；高度按比例"],
                    "output": ["type": "string", "description": "新图片路径，.png / .jpg，例如 work/page1.png（不能已存在）"]
                 ],
                 required: ["path", "output"]),

        ToolSpec(name: "image_resize",
                 description: "把 work/ 内的图片缩放（给 width 或 height）或只转格式，输出到新文件。限制输出边长 4096、1600 万像素。会弹确认框。",
                 parameters: [
                    "path": ["type": "string", "description": "work/ 内的图片路径（JPEG/PNG/HEIC/GIF 等）"],
                    "width": ["type": "integer", "description": "目标宽度；只给 width 时高度按比例"],
                    "height": ["type": "integer", "description": "目标高度；同时给 width 和 height 时按该尺寸拉伸"],
                    "quality": ["type": "number", "description": "JPEG 质量 0.2–1.0，默认 0.85；PNG 忽略"],
                    "output": ["type": "string", "description": "新图片路径，.png / .jpg / .jpeg（不能已存在）"]
                 ],
                 required: ["path", "output"]),

        ToolSpec(name: "image_exif",
                 description: "只读查看本地图片的 EXIF：相机型号、镜头、拍摄时间、曝光、方向、DPI、色彩配置和 GPS 坐标。不会上传。",
                 parameters: [
                    "path": ["type": "string", "description": "work/ 内的图片路径"]
                 ],
                 required: ["path"]),

        ToolSpec(name: "image_palette",
                 description: "只读提取图片的主要颜色（调色板）：每色给 HEX、RGB 和占比，适合取色、设计参考。",
                 parameters: [
                    "path": ["type": "string", "description": "work/ 内的图片路径"],
                    "count": ["type": "integer", "description": "提取几种颜色，2–8，默认 5"]
                 ],
                 required: ["path"]),

        ToolSpec(name: "image_similarity",
                 description: "只读比较 2–4 张本地图片的内容相似度（Vision 特征距离，越小越相似），用于找重复图或挑选近似素材。",
                 parameters: [
                    "paths": ["type": "string", "description": "图片路径，每行一个，2–4 个"]
                 ],
                 required: ["paths"]),

        ToolSpec(name: "barcode_scan",
                 description: "只读识别本地图片里的二维码 / 一维条码（QR、EAN、Code128、PDF417、Aztec 等），返回内容与位置。纯本机 Vision 识别。",
                 parameters: [
                    "path": ["type": "string", "description": "work/ 内的图片路径"]
                 ],
                 required: ["path"]),

        ToolSpec(name: "qr_create",
                 description: "把文字或链接生成二维码 PNG，写入 work/ 下的新文件，可设尺寸和纠错等级。会弹确认框，只新增不覆盖。",
                 parameters: [
                    "text": ["type": "string", "description": "要编码的内容，最多约 1200 字节"],
                    "size": ["type": "integer", "description": "目标边长像素，128–1024，默认 360"],
                    "level": ["type": "string", "description": "纠错等级 L / M / Q / H，默认 M；H 更耐污损但容量更小"],
                    "output": ["type": "string", "description": "新 PNG 路径，例如 work/qr.png（不能已存在）"]
                 ],
                 required: ["text", "output"]),

        ToolSpec(name: "zip_list",
                 description: "只读列出本地 ZIP（含 docx / xlsx / epub 等 ZIP 容器）的条目清单：名称、原始大小、压缩方式、是否加密。不解压、不写文件。",
                 parameters: [
                    "path": ["type": "string", "description": "work/ 内的 .zip 路径"],
                    "limit": ["type": "integer", "description": "最多列出多少条，1–200，默认 40"]
                 ],
                 required: ["path"]),

        ToolSpec(name: "dir_compare",
                 description: "只读对比 work/ 下两个文件夹：只在 A、只在 B、内容不同的文件分别列出，用大小 + SHA256 判断，适合核对同步与备份。",
                 parameters: [
                    "a": ["type": "string", "description": "第一个文件夹，例如 work/backup-old"],
                    "b": ["type": "string", "description": "第二个文件夹，例如 work/backup-new"],
                    "max": ["type": "integer", "description": "最多列出多少条差异，20–500，默认 200"]
                 ],
                 required: ["a", "b"])
    ]

    /// 工具入口。名字不认识时返回 nil，方便 ToolRunner 直接把未知名字继续交给后面的分发器。
    static func run(_ name: String, _ args: Args) async -> String? {
        switch name {
        case "pdf_text":       return await Support.attempt { try pdfText(args) }
        case "pdf_merge":      return await Support.attempt { try await pdfMerge(args) }
        case "pdf_extract":    return await Support.attempt { try await pdfExtract(args) }
        case "pdf_render":     return await Support.attempt { try await pdfRender(args) }
        case "image_resize":   return await Support.attempt { try await imageResize(args) }
        case "image_exif":     return await Support.attempt { try imageEXIF(args) }
        case "image_palette":  return await Support.attempt { try imagePalette(args) }
        case "image_similarity": return await Support.attempt { try imageSimilarity(args) }
        case "barcode_scan":   return await Support.attempt { try barcodeScan(args) }
        case "qr_create":      return await Support.attempt { try await qrCreate(args) }
        case "zip_list":       return await Support.attempt { try zipList(args) }
        case "dir_compare":    return await Support.attempt { try dirCompare(args) }
        default:               return nil
        }
    }

    /// 参数校验、路径边界、写文件闸门等共用设施。
    enum Support {
        /// 带用户可读说明的失败。外层 `attempt` 会统一加 "error: " 前缀，与现有工具约定一致。
        struct Fault: Error {
            let message: String
            init(_ message: String) { self.message = message }
        }

        struct WorkFile {
            let url: URL
            let size: Int
            let name: String
            let relative: String
            let ext: String
        }

        struct OutputTarget {
            let url: URL
            let relative: String
            let ext: String
        }

        // MARK: 上限
        /// 图片输入：40 MB；像素与边长上限防解压炸弹。
        static let maxImageBytes = 40 * 1024 * 1024
        static let maxPDFBytes = 40 * 1024 * 1024
        static let maxArchiveBytes = 40 * 1024 * 1024
        static let maxInputPixels = 60_000_000
        static let maxInputSide = 12_000
        /// PDF：整本页数、单次处理页数。
        static let maxPDFPages = 400
        static let maxPagesPerCall = 30
        /// 单次生成文件不超过 32 MB。
        static let maxOutputBytes = 32 * 1024 * 1024
        /// 一次最多比较 4 张图片（6 组距离）。
        static let maxQueryImages = 4

        // MARK: 统一错误出口
        static func attempt(_ body: () async throws -> String) async -> String {
            do { return try await body() }
            catch let fault as Fault { return "error: " + fault.message }
            catch { return "error: " + error.localizedDescription }
        }

        // MARK: 参数读取
        static func string(_ key: String, _ args: Args) -> String {
            if let s = args[key] as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = args[key] as? NSNumber { return n.stringValue }
            return ""
        }

        static func int(_ key: String, _ args: Args) -> Int? {
            if let n = args[key] as? Int { return n }
            if let n = args[key] as? NSNumber { return n.intValue }
            if let s = args[key] as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if let d = args[key] as? Double { return Int(d) }
            return nil
        }

        static func double(_ key: String, _ args: Args) -> Double? {
            if let d = args[key] as? Double { return d }
            if let n = args[key] as? NSNumber { return n.doubleValue }
            if let s = args[key] as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return nil
        }

        /// 多行路径参数：按行拆开、去空白、丢空行。
        static func lineList(_ text: String) -> [String] {
            text.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }

        static func byteText(_ n: Int) -> String {
            if n < 1024 { return "\(n) B" }
            if n < 1024 * 1024 { return String(format: "%.1f KB", Double(n) / 1024) }
            return String(format: "%.1f MB", Double(n) / 1_048_576)
        }

        // MARK: 输入路径（仅 work/，经 ToolPath）
        /// 所有输入文件都必须走这里：`ToolPath` 解析 → 只能是 `work/` → 拒绝隐藏路径 →
        /// `ToolPath.url` 已逐段确认没有符号链接 → 资源值确认是普通文件（排除 FIFO / 设备 / 目录 / 链接）。
        static func workFile(_ raw: String, maxBytes: Int, allowDirectory: Bool = false) throws -> WorkFile {
            let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { throw Fault("缺少 path：请填 work/ 内的文件路径") }
            guard path.utf8.count <= 400, !path.utf8.contains(0) else { throw Fault("路径过长或包含控制字符") }
            let tp = ToolPath(path)
            guard tp.valid, tp.area == "work", !tp.parts.isEmpty else {
                throw Fault("只接受 work/ 目录内的路径（不能包含 ..，也不能读 creative/、scripts/）")
            }
            guard !tp.parts.contains(where: { $0.hasPrefix(".") || $0.utf8.contains(0) }) else {
                throw Fault("不接受隐藏文件或控制字符")
            }
            guard let url = tp.url else { throw Fault("路径无效，或路径上有符号链接") }
            let short = tp.parts.joined(separator: "/")
            let relative = "work/" + short
            let fm = FileManager.default
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw Fault("work/ 里找不到 \(short)")
            }
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            } catch {
                throw Fault("读不到 \(relative) 的信息：\(error.localizedDescription)")
            }
            if values.isSymbolicLink == true { throw Fault("不接受符号链接：\(relative)") }
            if allowDirectory {
                guard values.isDirectory == true else { throw Fault("\(relative) 不是文件夹") }
                return WorkFile(url: url, size: 0, name: url.lastPathComponent, relative: relative, ext: "")
            }
            guard values.isRegularFile == true else {
                throw Fault("只能处理 work/ 内的普通文件；链接、设备、管道和文件夹都不接受")
            }
            let size = values.fileSize ?? 0
            guard size > 0 else { throw Fault("\(relative) 是空文件（0 字节）") }
            guard size <= maxBytes else {
                throw Fault("\(relative) 是 \(byteText(size))，超过本工具上限 \(byteText(maxBytes))")
            }
            return WorkFile(url: url, size: size, name: url.lastPathComponent, relative: relative, ext: url.pathExtension.lowercased())
        }

        // MARK: 输出路径（仅 work/ 新文件）
        static func outputTarget(_ raw: String, exts: Set<String>) throws -> OutputTarget {
            let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { throw Fault("缺少 output：请填 work/ 下新的文件名，例如 work/out.png") }
            guard path.utf8.count <= 400, !path.utf8.contains(0) else { throw Fault("输出路径过长或包含控制字符") }
            let tp = ToolPath(path)
            guard tp.valid, tp.area == "work", !tp.parts.isEmpty else {
                throw Fault("输出只能写到 work/ 目录内，不能包含 ..")
            }
            guard !tp.parts.contains(where: { $0.hasPrefix(".") || $0.utf8.contains(0) }) else {
                throw Fault("输出路径不能使用隐藏文件")
            }
            guard tp.writable, let url = tp.url else { throw Fault("输出路径无效，或路径上有符号链接") }
            let ext = url.pathExtension.lowercased()
            guard exts.contains(ext) else {
                throw Fault("输出扩展名只支持 " + exts.sorted().joined(separator: " / ") + "，收到 .\(ext.isEmpty ? "（无扩展名）" : ext)")
            }
            return OutputTarget(url: url, relative: "work/" + tp.parts.joined(separator: "/"), ext: ext)
        }

        // MARK: 写文件闸门
        /// 同一进程内同一输出路径同时只允许一次写入；等待用户确认期间也占位。
        private final class WriteGate: @unchecked Sendable {
            private let lock = NSLock()
            private var busy: Set<String> = []

            func reserve(_ key: String) -> Bool {
                lock.lock(); defer { lock.unlock() }
                guard !busy.contains(key) else { return false }
                busy.insert(key)
                return true
            }

            func release(_ key: String) {
                lock.lock(); defer { lock.unlock() }
                busy.remove(key)
            }
        }

        private static let gate = WriteGate()

        /// 生成文件的唯一出口：主任务 + 权限 ≥ 标准 + 未取消 + 用户确认 + 并发占位 + 绝不覆盖。
        static func commitNewFile(_ data: Data, to target: OutputTarget, title: String, detail: String) async throws -> String {
            guard RunScope.child == nil else { throw Fault("生成文件需要主任务；子任务不能写文件") }
            guard ToolAccess.level >= 1 else { throw Fault("生成文件需要「标准」或「完全」权限，请在工具箱里切换") }
            guard !Task.isCancelled else { throw Fault("已取消") }
            guard data.count <= maxOutputBytes else {
                throw Fault("生成结果 \(byteText(data.count)) 超过单次上限 \(byteText(maxOutputBytes))，请降低分辨率、减少页数或拆分处理")
            }
            let fm = FileManager.default
            let key = target.url.standardizedFileURL.path.lowercased()
            guard gate.reserve(key) else { throw Fault("另一个任务正在写入 \(target.relative)，请稍后重试") }
            defer { gate.release(key) }
            guard !fm.fileExists(atPath: target.url.path) else {
                throw Fault("\(target.relative) 已存在；本工具只新增文件、不覆盖，请换一个输出名")
            }
            guard ToolPath(target.relative).url != nil, ToolPath(target.relative).area == "work" else {
                throw Fault("\(target.relative) 的路径校验失败，已放弃写入")
            }
            let prompt = """
            生成新文件 \(target.relative)？
            \(title)
            \(detail)
            约 \(byteText(data.count))，只新增、不覆盖已有文件。
            """
            let answer = await AskBus.shared.ask(AskBus.Question(prompt: prompt, options: ["允许写入", "取消"], allowOther: false))
            guard answer == "允许写入", !Task.isCancelled, RunScope.child == nil, ToolAccess.level >= 1 else {
                throw Fault("用户未批准，未写入任何文件")
            }
            // 确认期间状态可能变化：再查一次存在性和符号链接，避免覆盖或写到链接后面
            guard !fm.fileExists(atPath: target.url.path) else {
                throw Fault("确认期间 \(target.relative) 已被创建；已放弃写入，请换一个输出名")
            }
            guard ToolPath(target.relative).url != nil else {
                throw Fault("\(target.relative) 的路径现在不可用（可能被换成符号链接），已放弃写入")
            }
            do {
                let folder = target.url.deletingLastPathComponent()
                if !fm.fileExists(atPath: folder.path) {
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                // withoutOverwriting：即便此刻有别的进程抢先创建同名文件，也会失败而不是覆盖
                try data.write(to: target.url, options: .withoutOverwriting)
            } catch {
                throw Fault("写入 \(target.relative) 失败：\(error.localizedDescription)")
            }
            let written = (try? target.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard written == data.count else { throw Fault("写入后大小校验不一致（\(written) ≠ \(data.count)），请检查 \(target.relative)") }
            return "已生成 \(target.relative) · \(byteText(written))（新文件，未覆盖任何已有内容）"
        }

        // MARK: 页范围
        /// 解析 "1-3,5" 这类页范围，返回 0 基页号。越界、非法、超过单次上限都会报错。
        static func pageIndexes(_ spec: String, pageCount: Int, fallback: ClosedRange<Int>, maxPages: Int) throws -> [Int] {
            guard pageCount > 0 else { throw Fault("PDF 没有可读取的页面") }
            let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
            var result: [Int] = []
            if trimmed.isEmpty {
                result = Array(fallback).map { $0 - 1 }
            } else {
                for piece in trimmed.split(separator: ",") {
                    let token = piece.trimmingCharacters(in: .whitespaces)
                    guard !token.isEmpty else { continue }
                    if let dash = token.firstIndex(of: "-") {
                        let lhs = token[token.startIndex..<dash].trimmingCharacters(in: .whitespaces)
                        let rhs = token[token.index(after: dash)...].trimmingCharacters(in: .whitespaces)
                        guard let a = Int(lhs), let b = Int(rhs) else { throw Fault("pages 格式示例：1-3,5 或单页 2") }
                        let lo = max(1, min(a, b))
                        let hi = min(pageCount, max(a, b))
                        guard lo <= hi else { throw Fault("页码范围 \(token) 超出 1–\(pageCount)") }
                        for page in lo...hi where !result.contains(page - 1) { result.append(page - 1) }
                    } else {
                        guard let n = Int(token) else { throw Fault("pages 里有无法识别的页号：\(token)") }
                        guard (1...pageCount).contains(n) else { throw Fault("页号 \(n) 超出 1–\(pageCount)") }
                        if !result.contains(n - 1) { result.append(n - 1) }
                    }
                }
            }
            guard !result.isEmpty else { throw Fault("pages 没有选中任何页") }
            guard result.count <= maxPages else { throw Fault("一次最多处理 \(maxPages) 页（这次选中 \(result.count) 页），请缩小 pages 范围") }
            return result
        }

        // MARK: 图片解码 / 编码
        struct Raster {
            let source: CGImageSource
            let width: Int
            let height: Int
            let format: String
        }

        /// 读图片头信息并按显示方向换算宽高；像素、边长超限直接拒绝。
        static func raster(_ file: WorkFile) throws -> Raster {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let src = CGImageSourceCreateWithURL(file.url as CFURL, sourceOptions as CFDictionary) else {
                throw Fault("\(file.relative) 不是系统能识别的图片（支持 JPEG、PNG、HEIC、GIF 等）")
            }
            guard CGImageSourceGetCount(src) > 0 else { throw Fault("\(file.relative) 没有可解码的帧") }
            let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
            let pixelWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let pixelHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            guard pixelWidth > 0, pixelHeight > 0 else { throw Fault("读不到 \(file.relative) 的像素尺寸") }
            let swapped = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            guard pixelWidth <= maxInputSide, pixelHeight <= maxInputSide,
                  Int64(pixelWidth) * Int64(pixelHeight) <= Int64(maxInputPixels) else {
                throw Fault("\(file.relative) 是 \(pixelWidth)×\(pixelHeight)，超过上限：单边 \(maxInputSide) 像素或 \(maxInputPixels / 1_000_000) MP")
            }
            let type = (CGImageSourceGetType(src) as String?) ?? "unknown"
            let format = UTType(type)?.preferredFilenameExtension?.uppercased() ?? type
            let rotated = swapped >= 5 && swapped <= 8
            return Raster(source: src, width: rotated ? pixelHeight : pixelWidth, height: rotated ? pixelWidth : pixelHeight, format: format)
        }

        /// 用 ImageIO 生成等比缩略图（自动应用 EXIF 方向），避免整张原图进内存。
        static func thumbnail(_ src: CGImageSource, maxPixel: Int) throws -> CGImage {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(16, maxPixel),
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
                throw Fault("图片解码失败（可能已损坏或格式不受支持）")
            }
            return cg
        }

        /// 画到 RGBA 位图；背景可选（JPEG 用白底，PNG 保留透明）。
        static func draw(_ cg: CGImage, width: Int, height: Int, opaqueWhite: Bool) throws -> CGImage {
            let space = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw Fault("无法创建 \(width)×\(height) 画布（内存不足或尺寸过大）")
            }
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            if opaqueWhite {
                ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                ctx.fill(rect)
            }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: rect)
            guard let out = ctx.makeImage() else { throw Fault("渲染失败") }
            return out
        }

        /// PNG / JPEG 编码。
        static func encode(_ cg: CGImage, as ext: String, quality: Double = 0.85) throws -> Data {
            let out = NSMutableData()
            let uti: CFString
            var props: [CFString: Any] = [:]
            switch ext {
            case "png":
                uti = UTType.png.identifier as CFString
            case "jpg", "jpeg":
                uti = UTType.jpeg.identifier as CFString
                props[kCGImageDestinationLossyCompressionQuality] = min(1.0, max(0.2, quality))
            default:
                throw Fault("只支持输出 png / jpg")
            }
            guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, uti, 1, nil) else { throw Fault("无法创建图片输出") }
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw Fault("图片编码失败") }
            return out as Data
        }

        // MARK: ZIP 小端读取
        static func le16(_ bytes: [UInt8], _ offset: Int) -> Int {
            guard offset >= 0, offset + 1 < bytes.count else { return 0 }
            return Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
        }

        static func le32(_ bytes: [UInt8], _ offset: Int) -> Int {
            guard offset >= 0, offset + 3 < bytes.count else { return 0 }
            return Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8) | (Int(bytes[offset + 2]) << 16) | (Int(bytes[offset + 3]) << 24)
        }

        /// 在文件尾部 64 KB 里找 ZIP 的 End of Central Directory（签名 0x06054b50）。
        static func zipEndOfCentralDirectory(_ bytes: [UInt8]) -> Int? {
            guard bytes.count >= 22 else { return nil }
            var i = bytes.count - 22
            while i >= 0 {
                if bytes[i] == 0x50, bytes[i + 1] == 0x4b, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 {
                    let comment = Int(bytes[i + 20]) | (Int(bytes[i + 21]) << 8)
                    if i + 22 + comment <= bytes.count { return i }
                }
                i -= 1
            }
            return nil
        }

        // MARK: 目录指纹
        struct Fingerprint {
            let size: Int
            let digest: String
        }

        /// ≤ 2 MB 用整文件 SHA256；更大的用「大小 + 首 2 MB 的 SHA256」，既能发现改动又不会把大文件读进内存。
        static func digest(_ url: URL, size: Int) -> String? {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            var hasher = SHA256()
            hasher.update(data: Data("size:\(size);".utf8))
            let cap = min(size, 2_000_000)
            if cap > 0, let chunk = (try? handle.read(upToCount: cap)) ?? nil, !chunk.isEmpty {
                hasher.update(data: chunk)
            }
            let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return String(hex.prefix(16))
        }

        /// 递归给文件夹里的普通文件建指纹（跳过隐藏文件与符号链接），条目过多直接报错防止超时。
        static func fingerprints(_ folder: WorkFile, cap: Int) throws -> [String: Fingerprint] {
            let fm = FileManager.default
            guard let enumerator = fm.enumerator(at: folder.url,
                                                 includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey],
                                                 options: [.skipsHiddenFiles],
                                                 errorHandler: nil) else {
                throw Fault("无法遍历 \(folder.relative)")
            }
            var result: [String: Fingerprint] = [:]
            var visited = 0
            for case let item as URL in enumerator {
                visited += 1
                if visited > cap { throw Fault("\(folder.relative) 里的条目超过 \(cap) 个，请先缩小范围再比较") }
                guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                      values.isSymbolicLink != true, values.isRegularFile == true else { continue }
                let size = values.fileSize ?? 0
                let prefix = folder.url.path.hasSuffix("/") ? folder.url.path : folder.url.path + "/"
                let relative = item.path.hasPrefix(prefix) ? String(item.path.dropFirst(prefix.count)) : item.lastPathComponent
                guard let digest = digest(item, size: size) else { continue }
                result[relative] = Fingerprint(size: size, digest: digest)
            }
            return result
        }
    }
}

// MARK: - 压缩包与文件夹（纯 Foundation）

extension AppleAgentTools {
    /// 只读列出 ZIP 条目：读 EOCD + 中央目录，不解压、不落盘。
    static func zipList(_ args: Args) throws -> String {
        let file = try Support.workFile(Support.string("path", args), maxBytes: Support.maxArchiveBytes)
        let containers: Set<String> = ["zip", "docx", "xlsx", "pptx", "epub"]
        guard containers.contains(file.ext) else {
            throw Support.Fault("zip_list 只处理 ZIP 容器（.zip / .docx / .xlsx / .pptx / .epub），收到 .\(file.ext)")
        }
        let limit = min(200, max(1, Support.int("limit", args) ?? 40))
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file.url) } catch { throw Support.Fault("打不开压缩包：\(error.localizedDescription)") }
        defer { try? handle.close() }
        let size: UInt64
        do { size = try handle.seekToEnd() } catch { throw Support.Fault("读取压缩包失败：\(error.localizedDescription)") }
        guard size >= 22 else { throw Support.Fault("\(file.relative) 太小，不是 ZIP 压缩包") }

        let tailLength = Int(min(size, 65_557))
        var tail = Data()
        do {
            try handle.seek(toOffset: size - UInt64(tailLength))
            guard let chunk = try handle.read(upToCount: tailLength), chunk.count == tailLength else {
                throw Support.Fault("读取压缩包尾部失败")
            }
            tail = chunk
        } catch let fault as Support.Fault {
            throw fault
        } catch {
            throw Support.Fault("读取压缩包尾部失败：\(error.localizedDescription)")
        }
        let tailBytes = [UInt8](tail)
        guard let eocd = Support.zipEndOfCentralDirectory(tailBytes) else {
            throw Support.Fault("\(file.relative) 不是标准 ZIP（也可能已损坏或被追加了数据）")
        }
        let totalEntries = Support.le16(tailBytes, eocd + 10)
        let cdSize = Support.le32(tailBytes, eocd + 12)
        let cdOffset = Support.le32(tailBytes, eocd + 16)
        guard totalEntries != 0xFFFF, cdSize != 0xFFFF_FFFF, cdOffset != 0xFFFF_FFFF else {
            throw Support.Fault("这是 ZIP64 压缩包，暂不支持列出")
        }
        guard cdOffset >= 0, cdSize >= 0, UInt64(cdOffset) + UInt64(cdSize) <= size else {
            throw Support.Fault("ZIP 目录偏移异常，文件可能已损坏")
        }
        guard cdSize <= 8 * 1024 * 1024 else {
            throw Support.Fault("ZIP 目录有 \(Support.byteText(cdSize))，超过 8 MB 上限")
        }
        var cdData = Data()
        do {
            try handle.seek(toOffset: UInt64(cdOffset))
            guard let chunk = try handle.read(upToCount: cdSize), chunk.count == cdSize else {
                throw Support.Fault("读取 ZIP 目录失败")
            }
            cdData = chunk
        } catch let fault as Support.Fault {
            throw fault
        } catch {
            throw Support.Fault("读取 ZIP 目录失败：\(error.localizedDescription)")
        }

        let cd = [UInt8](cdData)
        var cursor = 0
        var names: [String] = []
        var rawSizes: [UInt64] = []
        var methods: [Int] = []
        var encrypted: [Bool] = []
        var totalRaw: UInt64 = 0
        var totalPacked: UInt64 = 0
        while cursor + 46 <= cd.count, names.count < 20_000 {
            guard Support.le32(cd, cursor) == 0x0201_4b50 else { break }
            let flags = Support.le16(cd, cursor + 8)
            let method = Support.le16(cd, cursor + 10)
            let packed = UInt64(Support.le32(cd, cursor + 20))
            let raw = UInt64(Support.le32(cd, cursor + 24))
            let nameLength = Support.le16(cd, cursor + 28)
            let extraLength = Support.le16(cd, cursor + 30)
            let commentLength = Support.le16(cd, cursor + 32)
            let nameStart = cursor + 46
            guard nameStart + nameLength <= cd.count else { break }
            let nameData = Data(cd[nameStart..<(nameStart + nameLength)])
            let decoded = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? "（文件名无法解码）"
            names.append(String(decoded.prefix(240)))
            rawSizes.append(raw)
            methods.append(method)
            encrypted.append((flags & 0x0001) != 0)
            totalRaw += raw
            totalPacked += packed
            cursor = nameStart + nameLength + extraLength + commentLength
        }
        guard !names.isEmpty else { throw Support.Fault("ZIP 目录里没有读到任何条目，文件可能已损坏") }

        var lines: [String] = []
        lines.append("压缩包：\(file.relative) · \(Support.byteText(file.size)) · 声明 \(totalEntries) 个条目，解析到 \(names.count) 个")
        let saving = totalRaw > 0 ? String(format: " · 压缩率 %.0f%%", (1 - Double(totalPacked) / Double(totalRaw)) * 100) : ""
        lines.append("原始大小合计 \(Support.byteText(Int(min(totalRaw, UInt64(Int.max))))) · 压缩后 \(Support.byteText(Int(min(totalPacked, UInt64(Int.max)))))\(saving)")
        let shown = min(limit, names.count)
        for i in 0..<shown {
            let name = names[i]
            let isDirectory = name.hasSuffix("/")
            let kind: String
            if isDirectory {
                kind = "目录"
            } else {
                let methodText = methods[i] == 0 ? "存储" : (methods[i] == 8 ? "deflate" : "方法\(methods[i])")
                kind = Support.byteText(Int(min(rawSizes[i], UInt64(Int.max)))) + " · " + methodText
            }
            let lock = encrypted[i] ? " · 已加密" : ""
            let suspicious = (name.contains("..") || name.hasPrefix("/")) ? " ⚠ 路径可疑" : ""
            lines.append("\(i + 1). \(kind)\(lock)  \(name)\(suspicious)")
        }
        if names.count > shown { lines.append("…还有 \(names.count - shown) 个条目未列出，可调大 limit（最多 200）") }
        return lines.joined(separator: "\n")
    }

    /// 只读对比 work/ 下两个文件夹：按相对路径对齐，用大小 + SHA256 判内容是否相同。
    static func dirCompare(_ args: Args) throws -> String {
        let left = try Support.workFile(Support.string("a", args), maxBytes: Support.maxPDFBytes, allowDirectory: true)
        let right = try Support.workFile(Support.string("b", args), maxBytes: Support.maxPDFBytes, allowDirectory: true)
        let limit = min(500, max(20, Support.int("max", args) ?? 200))
        let a = try Support.fingerprints(left, cap: 4000)
        let b = try Support.fingerprints(right, cap: 4000)

        let onlyA = a.keys.filter { b[$0] == nil }.sorted()
        let onlyB = b.keys.filter { a[$0] == nil }.sorted()
        let common = a.keys.filter { b[$0] != nil }.sorted()
        let changed = common.filter { a[$0]?.digest != b[$0]?.digest }
        let same = common.count - changed.count

        var rows: [(tag: String, path: String, note: String)] = []
        for path in onlyA { rows.append(("仅 A", path, Support.byteText(a[path]?.size ?? 0))) }
        for path in onlyB { rows.append(("仅 B", path, Support.byteText(b[path]?.size ?? 0))) }
        for path in changed {
            let x = a[path]?.size ?? 0
            let y = b[path]?.size ?? 0
            rows.append(("不同", path, x == y ? "内容改变（大小同为 \(Support.byteText(x))）" : "\(Support.byteText(x)) → \(Support.byteText(y))"))
        }

        var lines: [String] = []
        lines.append("目录对比：\(left.relative) ↔ \(right.relative)")
        lines.append("A 有 \(a.isEmpty ? 0 : a.count) 个文件 · B 有 \(b.count) 个文件 · 相同 \(same) · 内容不同 \(changed.count) · 仅 A \(onlyA.count) · 仅 B \(onlyB.count)")
        lines.append("（只比普通文件，跳过隐藏文件与符号链接；≤2 MB 比整文件 SHA256，更大的比大小 + 首 2 MB）")
        if rows.isEmpty {
            lines.append("两边文件清单与内容完全一致，没有差异。")
        } else {
            for row in rows.prefix(limit) { lines.append("· [\(row.tag)] \(row.path) — \(row.note)") }
            if rows.count > limit { lines.append("…还有 \(rows.count - limit) 条差异未列出，可调大 max（最多 500）") }
        }
        return lines.joined(separator: "\n")
    }
}
