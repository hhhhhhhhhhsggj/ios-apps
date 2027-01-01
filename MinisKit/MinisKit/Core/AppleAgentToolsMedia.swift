import Foundation
import PDFKit
import Vision
import CoreImage
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// MARK: - PDF（PDFKit / CoreGraphics）

extension AppleAgentTools {
    /// 读取 PDF 文字层。只读，不写文件。
    static func pdfText(_ args: Args) throws -> String {
        let file = try Support.workFile(Support.string("path", args), maxBytes: Support.maxPDFBytes)
        guard file.ext == "pdf" else { throw Support.Fault("pdf_text 只处理 .pdf；\(file.relative) 不是 PDF") }
        guard let doc = PDFDocument(url: file.url) else { throw Support.Fault("PDF 打不开，可能已损坏") }
        guard !doc.isLocked else { throw Support.Fault("PDF 有密码保护，暂不支持解密") }
        let pageCount = doc.pageCount
        guard pageCount > 0 else { throw Support.Fault("PDF 没有任何页面") }
        guard pageCount <= Support.maxPDFPages else {
            throw Support.Fault("PDF 共 \(pageCount) 页，超过上限 \(Support.maxPDFPages) 页；请先用 pdf_extract 拆分")
        }
        let budget = min(20_000, max(400, Support.int("max_chars", args) ?? 6000))
        let picked = try Support.pageIndexes(Support.string("pages", args),
                                             pageCount: pageCount,
                                             fallback: 1...min(pageCount, 5),
                                             maxPages: Support.maxPagesPerCall)
        let attributes = doc.documentAttributes
        let title = ((attributes?[PDFDocumentAttribute.titleAttribute] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let creator = ((attributes?[PDFDocumentAttribute.creatorAttribute] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var lines: [String] = []
        var head = "PDF：\(file.relative) · 共 \(pageCount) 页 · \(Support.byteText(file.size))"
        if !title.isEmpty { head += " · 标题：\(title)" }
        if !creator.isEmpty { head += " · 创建工具：\(creator)" }
        lines.append(head)

        var used = 0
        var truncated = false
        for index in picked {
            guard let page = doc.page(at: index) else { continue }
            let raw = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                lines.append("--- 第 \(index + 1) 页 ---\n（本页没有可选中的文字，可能是扫描件；可用 pdf_render 转成图片后交给 ocr）")
                continue
            }
            let remaining = budget - used
            if remaining <= 0 { truncated = true; break }
            let body = raw.count > remaining ? String(raw.prefix(remaining)) : raw
            used += body.count
            if body.count < raw.count { truncated = true }
            lines.append("--- 第 \(index + 1) 页 ---\n\(body)")
        }
        let pageList = picked.map { String($0 + 1) }.joined(separator: ",")
        var footer = "已读取页：\(pageList) · 提取 \(used) 字"
        if truncated { footer += " · 内容已截断（可调大 max_chars 或换 pages 继续）" }
        lines.append(footer)
        return lines.joined(separator: "\n")
    }

    /// 合并 2–8 个 PDF 到 work/ 下的新文件。写操作：需主任务 + 标准权限 + 用户确认。
    static func pdfMerge(_ args: Args) async throws -> String {
        let list = Support.lineList(Support.string("paths", args))
        guard (2...8).contains(list.count) else { throw Support.Fault("paths 需要 2–8 个 PDF 路径，每行一个") }
        let target = try Support.outputTarget(Support.string("output", args), exts: ["pdf"])
        var sources: [PDFDocument] = []
        var files: [Support.WorkFile] = []
        var total = 0
        for raw in list {
            let f = try Support.workFile(raw, maxBytes: Support.maxPDFBytes)
            guard f.ext == "pdf" else { throw Support.Fault("\(f.relative) 不是 .pdf") }
            guard let d = PDFDocument(url: f.url) else { throw Support.Fault("\(f.relative) 打不开，可能已损坏") }
            guard !d.isLocked else { throw Support.Fault("\(f.relative) 有密码保护，暂不支持解密") }
            guard d.pageCount > 0 else { throw Support.Fault("\(f.relative) 没有页面") }
            total += d.pageCount
            guard total <= Support.maxPDFPages else {
                throw Support.Fault("合并后共 \(total) 页，超过上限 \(Support.maxPDFPages) 页")
            }
            sources.append(d)
            files.append(f)
        }
        let pages = sources.flatMap { doc in
            (0..<doc.pageCount).compactMap { doc.page(at: $0) }
        }
        guard pages.count == total else {throw Support.Fault("PDF 中存在缺失页面")}
        let data = try Self.encodedPDF(pages)
        guard let verify = PDFDocument(data: data), verify.pageCount == total else {
            throw Support.Fault("合并结果校验失败，未写入文件")
        }
        let detail = files.map { "\($0.name)（\(Support.byteText($0.size))）" }.joined(separator: " + ") + " → 共 \(total) 页"
        return try await Support.commitNewFile(data, to: target, title: "合并 PDF", detail: detail)
    }

    /// 按页范围抽出若干页，另存为新 PDF。
    static func pdfExtract(_ args: Args) async throws -> String {
        let file = try Support.workFile(Support.string("path", args), maxBytes: Support.maxPDFBytes)
        guard file.ext == "pdf" else { throw Support.Fault("pdf_extract 只处理 .pdf") }
        let target = try Support.outputTarget(Support.string("output", args), exts: ["pdf"])
        guard let source = PDFDocument(url: file.url) else { throw Support.Fault("PDF 打不开，可能已损坏") }
        guard !source.isLocked else { throw Support.Fault("PDF 有密码保护，暂不支持解密") }
        let pageCount = source.pageCount
        guard pageCount > 0 else { throw Support.Fault("PDF 没有任何页面") }
        let picked = try Support.pageIndexes(Support.string("pages", args),
                                             pageCount: pageCount,
                                             fallback: 1...1,
                                             maxPages: 60)
        let selectedPages = picked.compactMap { source.page(at: $0) }
        guard selectedPages.count == picked.count else { throw Support.Fault("PDF 页面缺失，已放弃") }
        let data = try Self.encodedPDF(selectedPages)
        guard let verify = PDFDocument(data: data), verify.pageCount == picked.count else {
            throw Support.Fault("拆页结果校验失败，未写入文件")
        }
        let detail = "\(file.name) 第 \(picked.map { String($0 + 1) }.joined(separator: ",")) 页 → \(picked.count) 页"
        return try await Support.commitNewFile(data, to: target, title: "PDF 拆页", detail: detail)
    }

    /// 先将经过 60 页限制的页面绘制为 PDF，再在唯一输入页时使用 CGPDFDocument。
    static func pdfRender(_ args: Args) async throws -> String {
        let file = try Support.workFile(Support.string("path", args), maxBytes: Support.maxPDFBytes)
        guard file.ext == "pdf" else { throw Support.Fault("pdf_render 只处理 .pdf") }
        let target = try Support.outputTarget(Support.string("output", args), exts: ["png", "jpg", "jpeg"])
        guard let doc = CGPDFDocument(file.url as CFURL) else { throw Support.Fault("PDF 打不开，可能已损坏") }
        guard doc.isUnlocked else { throw Support.Fault("PDF 有密码保护，暂不支持解密") }
        let pageCount = doc.numberOfPages
        guard pageCount > 0 else { throw Support.Fault("PDF 没有任何页面") }
        let requestedPage = min(max(1, Support.int("page", args) ?? 1), pageCount)
        guard let page=doc.page(at:requestedPage) else {throw Support.Fault("无法读取第 \(requestedPage) 页")}
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 1, box.height > 1, box.width.isFinite, box.height.isFinite else {
            throw Support.Fault("第 \(requestedPage) 页尺寸异常，无法渲染")
        }
        let requestedWidth = min(2048, max(320, Support.int("width", args) ?? 1200))
        var width = max(1, Int((CGFloat(requestedWidth)).rounded()))
        var height = max(1, Int((CGFloat(requestedWidth) * box.height / box.width).rounded()))
        // 像素上限 800 万、高不超过 4096；超了等比缩小。
        let maxPixels = 8_000_000
        if width * height > maxPixels || height > 4096 {
            let k = min(CGFloat(maxPixels) / CGFloat(width * height), 4096 / CGFloat(height))
            width = max(1, Int(CGFloat(width) * k))
            height = max(1, Int(CGFloat(height) * k))
        }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Support.Fault("无法创建 \(width)×\(height) 画布")
        }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(canvas)
        ctx.concatenate(page.getDrawingTransform(.mediaBox, rect: canvas, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        guard let cg = ctx.makeImage() else { throw Support.Fault("渲染第 \(requestedPage) 页失败") }
        let data = try Support.encode(cg, as: target.ext, quality: 0.88)
        let detail = "PDF 第 \(requestedPage)/\(pageCount) 页 · \(width)×\(height) 像素 · 白底"
        return try await Support.commitNewFile(data, to: target, title: "PDF 转图片", detail: detail)
    }
}

// MARK: - 图片（ImageIO / CoreGraphics / Vision / CoreImage）

extension AppleAgentTools {
    /// 图片缩放 / 格式转换，输出到 work/ 下的新文件。
    static func imageResize(_ args: Args) async throws -> String {
        let file = try Support.workFile(Support.string("path", args), maxBytes: Support.maxImageBytes)
        let target = try Support.outputTarget(Support.string("output", args), exts: ["png", "jpg", "jpeg"])
        let raster = try Support.raster(file)
        let wantWidth = Support.int("width", args)
        let wantHeight = Support.int("height", args)
        var width = raster.width
        var height = raster.height
        if let w = wantWidth, let h = wantHeight {
            width = w
            height = h
        } else if let w = wantWidth {
            width = w
            height = max(1, Int((Double(raster.height) * Double(w) / Double(raster.width)).rounded()))
        } else if let h = wantHeight {
            height = h
            width = max(1, Int((Double(raster.width) * Double(h) / Double(raster.height)).rounded()))
        }
        guard width >= 1, height >= 1 else { throw Support.Fault("目标尺寸无效：需要正整数 width / height") }
        guard width <= 4096, height <= 4096 else {
            throw Support.Fault("目标 \(width)×\(height) 超过单边 4096 像素上限")
        }
        guard Int64(width) * Int64(height) <= 16_000_000 else {
            throw Support.Fault("目标 \(width)×\(height) 约 \(width * height / 1_000_000) MP，超过 16 MP 上限")
        }
        let quality = min(1.0, max(0.2, Support.double("quality", args) ?? 0.85))
        let cg = try Support.thumbnail(raster.source, maxPixel: max(width, height))
        let isJPEG = target.ext == "jpg" || target.ext == "jpeg"
        let rendered = try Support.draw(cg, width: width, height: height, opaqueWhite: isJPEG)
        let data = try Support.encode(rendered, as: target.ext, quality: quality)
        let qualityNote = isJPEG ? String(format: " · 质量 %.2f", quality) : ""
        let detail = "\(raster.width)×\(raster.height) → \(width)×\(height) · \(target.ext.uppercased())\(qualityNote)"
        let receipt = try await Support.commitNewFile(data, to: target, title: "图片缩放 / 格式转换", detail: detail)
        return receipt + "\n\(raster.width)×\(raster.height) → \(width)×\(height) · \(target.ext.uppercased()) · \(Support.byteText(data.count))"
    }

    /// 只读：EXIF / TIFF / GPS 元数据。全程本地解析。
    static func imageEXIF(_ args: Args) throws -> String {
        let file = try Support.workFile(Support.string("path", args), maxBytes: Support.maxImageBytes)
        let raster = try Support.raster(file)
        let props = (CGImageSourceCopyPropertiesAtIndex(raster.source, 0, nil) as? [CFString: Any]) ?? [:]
        let tiff = (props[kCGImagePropertyTIFFDictionary] as? [String: Any]) ?? [:]
        let exif = (props[kCGImagePropertyExifDictionary] as? [String: Any]) ?? [:]
        let gps = (props[kCGImagePropertyGPSDictionary] as? [String: Any]) ?? [:]

        func text(_ any: Any?) -> String {
            if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = any as? NSNumber { return n.stringValue }
            return ""
        }
        func number(_ any: Any?) -> Double? {
            if let n = any as? NSNumber { return n.doubleValue }
            if let list = any as? [NSNumber], let first = list.first { return first.doubleValue }
            if let list = any as? [Any], let first = list.first as? NSNumber { return first.doubleValue }
            if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
            return nil
        }
        func short(_ value: Double) -> String {
            if value == value.rounded() { return String(Int(value)) }
            return String(format: "%.2f", value)
        }

        var lines: [String] = []
        lines.append("图片：\(file.relative) · \(raster.width)×\(raster.height) · \(raster.format) · \(Support.byteText(file.size))")

        let make = text(tiff[kCGImagePropertyTIFFMake as String])
        let model = text(tiff[kCGImagePropertyTIFFModel as String])
        let camera = [make, model].filter { !$0.isEmpty }.joined(separator: " ")
        lines.append("相机：" + (camera.isEmpty ? "没有记录" : camera))
        let lens = text(exif[kCGImagePropertyExifLensModel as String])
        if !lens.isEmpty { lines.append("镜头：\(lens)") }
        let shot = text(exif[kCGImagePropertyExifDateTimeOriginal as String])
        let digitized = text(exif[kCGImagePropertyExifDateTimeDigitized as String])
        let fileDate = text(tiff[kCGImagePropertyTIFFDateTime as String])
        let stamp = !shot.isEmpty ? shot : (!digitized.isEmpty ? digitized : fileDate)
        if !stamp.isEmpty { lines.append("拍摄时间：\(stamp)") }

        var exposure: [String] = []
        if let t = number(exif[kCGImagePropertyExifExposureTime as String]) {
            if t > 0, t < 1 { exposure.append("1/\(Int((1 / t).rounded())) s") } else { exposure.append("\(short(t)) s") }
        }
        if let f = number(exif[kCGImagePropertyExifFNumber as String]) { exposure.append("f/\(short(f))") }
        if let iso = number(exif[kCGImagePropertyExifISOSpeedRatings as String]) { exposure.append("ISO \(short(iso))") }
        if let focal = number(exif[kCGImagePropertyExifFocalLength as String]) { exposure.append("\(short(focal)) mm") }
        if let equiv = number(exif[kCGImagePropertyExifFocalLenIn35mmFilm as String]) { exposure.append("等效 \(short(equiv)) mm") }
        if let flash = number(exif[kCGImagePropertyExifFlash as String]) { exposure.append(flash == 0 ? "未闪光" : "闪光灯 \(short(flash))") }
        if !exposure.isEmpty { lines.append("曝光：" + exposure.joined(separator: " · ")) }

        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let orientationText: String
        switch orientation {
        case 1: orientationText = "1（正常）"
        case 3: orientationText = "3（旋转 180°）"
        case 6: orientationText = "6（顺时针 90°）"
        case 8: orientationText = "8（逆时针 90°）"
        default: orientationText = "\(orientation)（含镜像或其它旋转）"
        }
        lines.append("方向：\(orientationText)")

        var color: [String] = []
        if let colorModel = props[kCGImagePropertyColorModel] as? String { color.append(colorModel) }
        if let profile = props[kCGImagePropertyProfileName] as? String { color.append(profile) }
        if let dpiW = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue, let dpiH = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue {
            color.append("\(short(dpiW))×\(short(dpiH)) DPI")
        }
        if !color.isEmpty { lines.append("色彩：" + color.joined(separator: " · ")) }

        let software = text(tiff[kCGImagePropertyTIFFSoftware as String])
        if !software.isEmpty { lines.append("软件：\(software)") }

        if let lat = number(gps[kCGImagePropertyGPSLatitude as String]), let lon = number(gps[kCGImagePropertyGPSLongitude as String]) {
            let latRef = text(gps[kCGImagePropertyGPSLatitudeRef as String]).uppercased()
            let lonRef = text(gps[kCGImagePropertyGPSLongitudeRef as String]).uppercased()
            let latValue = latRef == "S" ? -lat : lat
            let lonValue = lonRef == "W" ? -lon : lon
            lines.append(String(format: "GPS：%.6f, %.6f（照片自带，只在本机读取，不会上传）", latValue, lonValue))
        }
        if camera.isEmpty && exposure.isEmpty && stamp.isEmpty && lens.isEmpty {
            lines.append("说明：这张图没有可读的 EXIF（截图、网图或已被平台清除元数据）。")
        }
        return lines.joined(separator: "\n")
    }

    /// 只读：提取主色调。缩小到 96 像素内采样，按 4 bit/通道分桶后取平均色，再按差异做去重。
    static func imagePalette(_ args: Args) throws -> String {
        let file = try Support.workFile(Support.string("path", args), maxBytes: Support.maxImageBytes)
        let raster = try Support.raster(file)
        let want = min(8, max(2, Support.int("count", args) ?? 5))
        let cg = try Support.thumbnail(raster.source, maxPixel: 96)
        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0 else { throw Support.Fault("图片太小，无法取色") }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Support.Fault("无法建立取色画布")
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        struct Bucket {
            var count = 0
            var red = 0.0
            var green = 0.0
            var blue = 0.0
        }
        var buckets: [Int: Bucket] = [:]
        var opaque = 0
        var index = 0
        while index + 3 < pixels.count {
            let alpha = Int(pixels[index + 3])
            if alpha > 24 {
                let a = Double(alpha) / 255
                let r = min(255, Double(pixels[index]) / a)
                let g = min(255, Double(pixels[index + 1]) / a)
                let b = min(255, Double(pixels[index + 2]) / a)
                let key = (Int(r) >> 4) << 8 | (Int(g) >> 4) << 4 | (Int(b) >> 4)
                var bucket = buckets[key] ?? Bucket()
                bucket.count += 1
                bucket.red += r
                bucket.green += g
                bucket.blue += b
                buckets[key] = bucket
                opaque += 1
            }
            index += 4
        }
        guard opaque > 0 else { throw Support.Fault("图片完全透明，没有可提取的颜色") }

        var picked: [(r: Double, g: Double, b: Double, share: Double)] = []
        for bucket in buckets.values.sorted(by: { $0.count > $1.count }) {
            let cr = bucket.red / Double(bucket.count)
            let cgreen = bucket.green / Double(bucket.count)
            let cb = bucket.blue / Double(bucket.count)
            let distinct = picked.allSatisfy { item in
                let dr = item.r - cr
                let dg = item.g - cgreen
                let db = item.b - cb
                return (dr * dr + dg * dg + db * db).squareRoot() >= 42
            }
            if distinct { picked.append((cr, cgreen, cb, Double(bucket.count) / Double(opaque))) }
            if picked.count >= want { break }
        }
        guard !picked.isEmpty else { throw Support.Fault("没有提取到颜色") }

        var lines: [String] = []
        lines.append("图片：\(file.relative) · \(raster.width)×\(raster.height) · 取 \(picked.count) 色（采样 \(width)×\(height)，跳过透明像素）")
        for (i, item) in picked.enumerated() {
            let r = Int(item.r.rounded())
            let g = Int(item.g.rounded())
            let b = Int(item.b.rounded())
            let hex = String(format: "#%02X%02X%02X", r, g, b)
            lines.append("\(i + 1). \(hex) · \(String(format: "%.0f%%", item.share * 100)) · rgb(\(r), \(g), \(b))")
        }
        return lines.joined(separator: "\n")
    }

    /// 只读：Vision 特征距离比较 2–4 张图片，越小越相似。
    static func imageSimilarity(_ args: Args) throws -> String {
        let list = Support.lineList(Support.string("paths", args))
        guard (2...Support.maxQueryImages).contains(list.count) else {
            throw Support.Fault("paths 需要 2–4 张图片的路径，每行一个")
        }
        var prints: [(name: String, observation: VNFeaturePrintObservation)] = []
        for raw in list {
            let file = try Support.workFile(raw, maxBytes: Support.maxImageBytes)
            let raster = try Support.raster(file)
            let cg = try Support.thumbnail(raster.source, maxPixel: 1024)
            let request = VNGenerateImageFeaturePrintRequest()
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            do { try handler.perform([request]) } catch {
                throw Support.Fault("\(file.relative) 特征提取失败：\(error.localizedDescription)")
            }
            guard let observation = (request.results as? [VNFeaturePrintObservation])?.first else {
                throw Support.Fault("\(file.relative) 生成不了图像特征，请换一张更清晰的图片")
            }
            prints.append((file.name, observation))
        }
        var lines: [String] = []
        lines.append("图片相似度：Vision 特征距离，越小越相似（同一张图约 0）；只是相对参考，不同内容之间没有绝对阈值。")
        var i = 0
        while i < prints.count {
            var j = i + 1
            while j < prints.count {
                let a = prints[i]
                let b = prints[j]
                do {
                    var distance: Float = 0
                    try a.observation.computeDistance(&distance, to: b.observation)
                    lines.append("\(a.name) ↔ \(b.name)：\(String(format: "%.3f", distance))")
                } catch {
                    lines.append("\(a.name) ↔ \(b.name)：计算失败（\(error.localizedDescription)）")
                }
                j += 1
            }
            i += 1
        }
        return lines.joined(separator: "\n")
    }

    /// 只读：Vision 识别二维码 / 一维条码。
    static func barcodeScan(_ args: Args) throws -> String {
        let file = try Support.workFile(Support.string("path", args), maxBytes: Support.maxImageBytes)
        let raster = try Support.raster(file)
        let cg = try Support.thumbnail(raster.source, maxPixel: 4096)
        let request = VNDetectBarcodesRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do { try handler.perform([request]) } catch {
            throw Support.Fault("条码识别失败：\(error.localizedDescription)")
        }
        let found = (request.results as? [VNBarcodeObservation]) ?? []
        guard !found.isEmpty else {
            return "图片：\(file.relative)\n没有识别到二维码或条码。支持 QR、EAN-8/13、UPC-E、Code 39/93/128、ITF、PDF417、Aztec、DataMatrix；码太小、反光、模糊或变形都会失败。"
        }
        var lines: [String] = []
        lines.append("图片：\(file.relative) · 识别到 \(found.count) 个码" + (found.count > 20 ? "（只列前 20 个）" : ""))
        for (i, item) in found.prefix(20).enumerated() {
            let kind = item.symbology.rawValue.replacingOccurrences(of: "VNBarcodeSymbology", with: "")
            let payload = (item.payloadStringValue ?? "（无法解码成文本，可能是二进制或已损坏）")
                .replacingOccurrences(of: "\n", with: "⏎")
                .replacingOccurrences(of: "\r", with: "")
            let box = item.boundingBox
            let x = Int((box.origin.x * 100).rounded())
            let y = Int(((1 - box.origin.y - box.height) * 100).rounded())
            let w = Int((box.width * 100).rounded())
            let h = Int((box.height * 100).rounded())
            lines.append("\(i + 1). \(kind)：\(String(payload.prefix(600)))")
            lines.append("   位置：左上角约 x=\(x)%、y=\(y)%（从图片左上起），大小 \(w)%×\(h)%，置信度 \(String(format: "%.2f", item.confidence))")
        }
        return lines.joined(separator: "\n")
    }

    /// 生成二维码 PNG，写入 work/ 下的新文件。
    static func qrCreate(_ args: Args) async throws -> String {
        let text = Support.string("text", args)
        guard !text.isEmpty else { throw Support.Fault("缺少 text：要编码进二维码的文字或链接") }
        let bytes = Data(text.utf8)
        guard bytes.count <= 1200 else {
            throw Support.Fault("text 有 \(bytes.count) 字节，超过二维码容量（本工具最多约 1200 字节，内容越短越可靠）")
        }
        let target = try Support.outputTarget(Support.string("output", args), exts: ["png"])
        let size = min(1024, max(128, Support.int("size", args) ?? 360))
        let requestedLevel = Support.string("level", args).uppercased()
        let level = ["L", "M", "Q", "H"].contains(requestedLevel) ? requestedLevel : "M"
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { throw Support.Fault("系统缺少二维码生成器") }
        filter.setValue(bytes, forKey: "inputMessage")
        filter.setValue(level, forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else {
            throw Support.Fault("文本太长，或无法编码为纠错等级 \(level) 的二维码；请缩短 text 或降低 level")
        }
        let extent = output.extent.integral
        guard extent.width >= 21, extent.height >= 21 else { throw Support.Fault("二维码生成结果异常") }
        let context = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB()])
        guard let modules = context.createCGImage(output, from: extent) else {
            throw Support.Fault("无法把二维码渲染成像素")
        }
        let moduleCount = Int(extent.width)
        let quiet = 4
        let total = moduleCount + quiet * 2
        let scale = max(1, size / total)
        let pixel = total * scale
        guard pixel <= 2048 else { throw Support.Fault("二维码输出 \(pixel)×\(pixel) 过大，请调小 size") }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: pixel, height: pixel, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Support.Fault("无法创建二维码画布")
        }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: pixel, height: pixel))
        ctx.interpolationQuality = .none
        let inset = quiet * scale
        ctx.draw(modules, in: CGRect(x: inset, y: inset, width: moduleCount * scale, height: moduleCount * scale))
        guard let image = ctx.makeImage() else { throw Support.Fault("二维码渲染失败") }
        let data = try Support.encode(image, as: "png")
        let detail = "\(pixel)×\(pixel) 像素 · 纠错 \(level) · \(moduleCount) 模块 + 4 模块静区 · 内容 \(bytes.count) 字节"
        let receipt = try await Support.commitNewFile(data, to: target, title: "生成二维码", detail: detail)
        return receipt + "\n\(pixel)×\(pixel) PNG · 纠错 \(level) · 编码 \(bytes.count) 字节"
    }

    static func encodedPDF(_ pages:[PDFPage]) throws -> Data {
        guard !pages.isEmpty,pages.count <= Support.maxPDFPages else {throw Support.Fault("PDF 页数超限")}
        let doc=PDFDocument()
        for page in pages {doc.insert(page,at:doc.pageCount)}
        guard doc.pageCount==pages.count,let data=doc.dataRepresentation(),!data.isEmpty else {
            throw Support.Fault("PDF 数据创建失败")
        }
        return data
    }

    static func encodedPDF(_ document:PDFDocument,indexes:[Int]) throws -> Data {
        let count=document.pageCount
        guard !indexes.isEmpty,indexes.count<=Support.maxPDFPages,indexes.allSatisfy({$0>=0 && $0<count}) else {
            throw Support.Fault("所选 PDF 页面超出原文范围")
        }
        let pages=indexes.compactMap{document.page(at:$0)}
        guard pages.count==indexes.count else{throw Support.Fault("所选 PDF 页面无法读取")}
        return try encodedPDF(pages)
    }
}
