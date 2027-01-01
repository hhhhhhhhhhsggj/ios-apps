import Foundation
import ImageIO
import UIKit
import Vision
import Darwin

/// 本机截图核对：只做「降采样 → Vision OCR → 文字与位置一一对应 → 目标文本是否出现」。
/// 不联网、不上传、不写相册、不打日志；不截屏、不点击输入、不读其它 App 的内容，也不调用任何模型。
enum LumoVisualCheck {
    /// 长边最多解码到 1600 px：主线程只拿这张小图，解码与识别都在后台。
    static let maxPixel = 1600
    /// 只接受相册选择器交来的单张图片，超过 32 MiB 直接拒绝，避免解码爆内存。
    static let maxBytes = 32 * 1024 * 1024
    static let languages = ["zh-Hans", "en-US"]

    /// 一行识别结果：`box` 已翻成左上原点的归一化坐标，乘显示尺寸就是屏幕上的框。
    struct Line: Identifiable, Equatable {
        let id: Int
        let text: String
        let confidence: Float
        let box: CGRect
    }

    enum Match: Equatable {
        case empty
        case found(Set<Int>)
        case missing

        /// 命中片段的 OCR 行号；界面据此把行文字和图上的框一起点亮。
        var ids: Set<Int> {
            if case .found(let ids) = self { return ids }
            return []
        }

        var text: String {
            switch self {
            case .empty: return "尚未输入目标文本"
            case .found(let ids): return "已出现（命中 \(ids.count) 行）"
            case .missing: return "未出现"
            }
        }
    }

    enum Failure: LocalizedError {
        case emptyImage
        case tooLarge
        case unreadableImage
        case recognition(String)

        var errorDescription: String? {
            switch self {
            case .emptyImage: return "图片内容为空，请重新选择截图"
            case .tooLarge: return "截图超过 32 MiB，请换一张截图"
            case .unreadableImage: return "无法读取这张图片，请换一张截图"
            case .recognition(let detail): return "本机文字识别失败：\(detail)"
            }
        }
    }

    // MARK: - 单位换算

    /// 原图长边（像素）→ 缩略图长边：不放大、不缩到 0。
    static func thumbnailSize(longestPixel: Int, cap: Int = maxPixel) -> Int {
        guard longestPixel > 0, cap > 0 else { return 0 }
        return min(max(1, longestPixel), cap)
    }

    /// Vision 的框原点在左下，SwiftUI / UIKit 原点在左上：翻转 Y 轴。
    static func topLeft(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }

    /// 归一化框 → 像素点：输入图片当前显示尺寸，输出该层坐标系里的矩形。
    static func pixels(_ normalized: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: normalized.minX * size.width, y: normalized.minY * size.height,
               width: normalized.width * size.width, height: normalized.height * size.height)
    }

    /// 等比适配：把图片放进容器并居中后，图片实际占的矩形。旋转改容器尺寸时框会跟着重排。
    static func fittedRect(image: CGSize, in container: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / image.width, container.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: (container.width - size.width) / 2, y: (container.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// 归一化框 → 整数百分比标签，方便用户核对位置。
    static func percentLabel(_ box: CGRect) -> String {
        let values = [box.minX, box.minY, box.width, box.height].map { Int(($0 * 100).rounded()) }
        return "x \(values[0])% · y \(values[1])% · 宽 \(values[2])% · 高 \(values[3])%"
    }

    // MARK: - 降采样（ImageIO）

    /// 只解码到长边 `cap`，按 EXIF 摆正；永远不在主线程调用。
    static func downsample(_ data: Data, cap: Int = maxPixel) throws -> UIImage {
        guard !data.isEmpty else { throw Failure.emptyImage }
        guard data.count <= maxBytes else { throw Failure.tooLarge }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(source) > 0 else { throw Failure.unreadableImage }
        let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let longest = thumbnailSize(longestPixel: max(width, height), cap: cap)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, longest)
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              cg.width > 0, cg.height > 0 else { throw Failure.unreadableImage }
        return UIImage(cgImage: cg)
    }

    // MARK: - 本机 OCR（Vision）

    /// 在后台队列跑 Vision，返回按阅读顺序排好的行；`Line.id` 与行一一对应。
    static func recognize(_ image: UIImage, languages: [String] = languages) async throws -> [Line] {
        guard !Task.isCancelled else { throw CancellationError() }
        guard let cg = image.cgImage else { throw Failure.unreadableImage }
        let langs = languages
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.recognitionLanguages = langs
                do {
                    try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
                } catch {
                    continuation.resume(throwing: Failure.recognition(error.localizedDescription))
                    return
                }
                let observations = request.results ?? []
                let lines = observations.compactMap { observation -> Line? in
                    guard let candidate = observation.topCandidates(1).first else { return nil }
                    let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    return Line(id: 0, text: text, confidence: candidate.confidence, box: topLeft(observation.boundingBox))
                }
                continuation.resume(returning: readingOrder(lines))
            }
        }
    }

    /// 阅读顺序：先按 2% 高度分桶算行号（避免同一行抖动），同桶内从左到右，再重排 id。
    static func readingOrder(_ lines: [Line]) -> [Line] {
        let sorted = lines.sorted { a, b in
            let rowA = Int((a.box.minY * 50).rounded()), rowB = Int((b.box.minY * 50).rounded())
            if rowA != rowB { return rowA < rowB }
            return a.box.minX < b.box.minX
        }
        return sorted.enumerated().map { pair in
            Line(id: pair.offset, text: pair.element.text, confidence: pair.element.confidence, box: pair.element.box)
        }
    }

    // MARK: - 目标文本匹配

    /// 比较前忽略大小写、空白与零宽字符：中文、英文、跨行断词都能对上。
    static func normalize(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            if scalar.value == 0x200B || scalar.value == 0x200C || scalar.value == 0x200D || scalar.value == 0xFEFF { continue }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    /// 归一化后逐行拼接，命中片段覆盖到的每一行都算命中；返回的行号与 OCR 的 `Line.id` 一致。
    static func match(target: String, lines: [Line]) -> Match {
        let needle = Array(normalize(target))
        guard !needle.isEmpty else { return .empty }
        var haystack: [Character] = [], owners: [Int] = []
        for line in lines {
            let chars = Array(normalize(line.text))
            haystack.append(contentsOf: chars)
            owners.append(contentsOf: [Int](repeating: line.id, count: chars.count))
        }
        guard haystack.count >= needle.count else { return .missing }
        var hits = Set<Int>()
        let end = haystack.count - needle.count
        for start in 0...end where haystack[start..<(start + needle.count)].elementsEqual(needle) {
            hits.formUnion(owners[start..<(start + needle.count)])
        }
        return hits.isEmpty ? .missing : .found(hits)
    }
}

// MARK: - 只读体检（不启动引擎、不打开 MCP）

/// 只读探测：只查符号、状态和目录，不加载模型、不初始化推理后端、不读口令、不写任何文件。
@MainActor
enum LumoDeviceCheck {
    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let value: String
        let detail: String
        let ok: Bool
    }

    /// 推理运行时是否被链接进本进程：只查符号表，不调用符号，也不加载模型。
    static func engineLinked() -> Bool {
        if let process = dlopen(nil, RTLD_NOW) {
            for name in ["lumo_gguf_default_config", "llama_backend_init"] where dlsym(process, name) != nil {
                return true
            }
        }
        // 兜底：包内嵌入了 llama.framework 也算已链接。
        let llama = Bundle.main.bundleURL.appendingPathComponent("Frameworks/llama.framework/llama")
        return FileManager.default.fileExists(atPath: llama.path)
    }

    /// 引擎运行状态：只读 `GGUFEngine` 已发布的状态，绝不在体检里触发加载或生成。
    static func engineItem(_ engine: GGUFEngine) -> Item {
        let linked = engineLinked()
        if engine.busy || engine.loadedModel != nil {
            let model = engine.loadedModel.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "正在载入"
            return Item(id: "engine", title: "推理引擎",
                        value: engine.busy ? "运行中 · 正在生成" : "运行中 · 已载入模型",
                        detail: "\(linked ? "运行时已链接" : "未探测到运行时符号")；当前模型：\(model)", ok: true)
        }
        return Item(id: "engine", title: "推理引擎", value: linked ? "已链接 · 未运行" : "未探测到",
                    detail: "只读探测，不会自动加载模型或启动引擎。", ok: linked)
    }

    /// MCP 是否打开：只看开关、地址和范围，不读取口令。
    static func mcpItem(_ server: MCPServer) -> Item {
        guard server.active || server.starting else {
            return Item(id: "mcp", title: "MCP 服务", value: "未打开",
                        detail: "当前没有监听端口；这里不会替你打开它。", ok: true)
        }
        let scope = server.lan ? "局域网" : "仅本机"
        return Item(id: "mcp", title: "MCP 服务",
                    value: server.starting ? "正在打开" : "已打开（\(scope)）",
                    detail: "地址：\(server.endpoint ?? "正在监听")；口令不读取、不显示。", ok: true)
    }

    /// 模型目录里是否存在 GGUF：只列目录看扩展名，不解析文件内容、不读取权重。
    static func ggufFiles(in directory: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                                  options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
        return items.filter { url in
            guard url.pathExtension.lowercased() == "gguf" else { return false }
            let values = try? url.resourceValues(forKeys: keys)
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        }
    }

    static func modelItem(_ store: LocalModelStore) -> Item {
        let files = ggufFiles(in: store.modelsDirectory)
        guard let first = files.first else {
            return Item(id: "gguf", title: "本地 GGUF 模型", value: "没有",
                        detail: "模型目录 \(store.modelsDirectory.lastPathComponent) 里没有 .gguf 文件", ok: false)
        }
        return Item(id: "gguf", title: "本地 GGUF 模型", value: "存在 \(files.count) 个",
                    detail: "例如：\(first.lastPathComponent)", ok: true)
    }

    static func items(engine: GGUFEngine, server: MCPServer, store: LocalModelStore) -> [Item] {
        [engineItem(engine), mcpItem(server), modelItem(store)]
    }
}
