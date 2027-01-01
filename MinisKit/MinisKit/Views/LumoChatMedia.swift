import SwiftUI
import ImageIO
import UIKit

/// ImageIO decodes the thumbnail directly; never decode a 12 MP image just to draw a row.
enum LumoChatMedia {
    static let cache: NSCache<NSString, UIImage> = {
        let v = NSCache<NSString, UIImage>(); v.totalCostLimit = 16 * 1024 * 1024; v.countLimit = 28; return v
    }()
    static func thumbnail(_ data: Data, pixels:Int) -> UIImage? {
        guard data.count <= 40 * 1024 * 1024,
              let src = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary) else { return nil }
        return thumb(src, 0, pixels:pixels)
    }
    static func thumb(_ source:CGImageSource,_ index:Int,pixels:Int) -> UIImage? {
        let config:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true, kCGImageSourceShouldCacheImmediately:true,
            kCGImageSourceThumbnailMaxPixelSize:pixels]
        guard let small = CGImageSourceCreateThumbnailAtIndex(source,index,config as CFDictionary) else { return nil }
        return UIImage(cgImage:small)
    }
    static func jpeg(_ raw:Data) -> Data? {
        thumbnail(raw,pixels:1280)?.jpegData(compressionQuality:0.76)
    }
    static func read(_ url:URL, image:Bool) throws -> Data {
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let n = image ? 40*1024*1024 : 5_000_000
        let v = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
        guard v.isRegularFile == true, v.isSymbolicLink != true, (v.fileSize ?? 0) <= n else { throw CocoaError(.fileReadTooLarge) }
        let handle = try FileHandle(forReadingFrom:url); defer { try? handle.close() }
        let d = try handle.read(upToCount:n+1) ?? Data()
        guard d.count <= n else { throw CocoaError(.fileReadTooLarge) }
        if image { guard let value = jpeg(d) else { throw CocoaError(.fileReadCorruptFile) }; return value }
        return d
    }
}

struct LumoChatThumbnail: View {
    let data: Data
    let messageID: UUID?
    let pixels: Int
    @State private var loaded: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let loaded { Image(uiImage:loaded).resizable().scaledToFit() }
            else if failed { Label("图片无法预览",systemImage:"photo.badge.exclamationmark").font(.caption) }
            else { ProgressView().frame(width:44,height:44) }
        }.task(id:data) {
            failed=false; loaded=nil
            let bytes = data, dim = pixels, id = messageID
            let result = await Task.detached(priority:.userInitiated) { () -> UIImage? in
                let key = id.map { "\($0.uuidString):\(dim):\(bytes.hashValue)" as NSString }
                if let key,let cached = LumoChatMedia.cache.object(forKey:key) { return cached }
                let value = LumoChatMedia.thumbnail(bytes,pixels:dim)
                if let value, let key, let cg = value.cgImage {
                    LumoChatMedia.cache.setObject(value,forKey:key,cost:cg.bytesPerRow*cg.height)
                }
                return value
            }.value
            guard !Task.isCancelled else { return }
            loaded=result; failed=result == nil
        }
    }
}
