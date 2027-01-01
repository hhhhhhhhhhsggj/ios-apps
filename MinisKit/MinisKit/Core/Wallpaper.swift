import SwiftUI
import CoreImage

/// 对话页壁纸 + 从图片提取主色做主题色
@MainActor
final class Wallpaper: ObservableObject {
    static let shared = Wallpaper()

    @Published var image: UIImage?
    @Published var accent: Color = .accentColor
    @Published var isDark = false
    @Published var enabled = false
    /// 动态壁纸：none / aurora / bubbles / stars
    @Published var style: String = "none" {
        didSet { UserDefaults.standard.set(style, forKey: "pref.liveStyle") }
    }
    /// 缩放比例（0.6 - 1.6）
    @Published var scale: Double = 1.0 {
        didSet { UserDefaults.standard.set(scale, forKey: "pref.wallpaperScale") }
    }
    /// 亮度遮罩强度（0.3 - 0.9）
    @Published var dim: Double = 0.7 {
        didSet { UserDefaults.standard.set(dim, forKey: "pref.wallpaperDim") }
    }

    private let fm = FileManager.default
    var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wallpaper.jpg")
    }

    init() {
        style = UserDefaults.standard.string(forKey: "pref.liveStyle") ?? "none"
        scale = UserDefaults.standard.object(forKey: "pref.wallpaperScale") as? Double ?? 1.0
        dim = UserDefaults.standard.object(forKey: "pref.wallpaperDim") as? Double ?? 0.7
        load()
    }

    // MARK: 自定义动态壁纸（GIF / 视频）

    private static let liveNames = ["live.gif", "live.mp4", "live.mov", "live.m4v"]

    private var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var customFile: URL? {
        for n in Self.liveNames {
            let u = docs.appendingPathComponent(n)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// 导入 GIF / 视频，替换掉旧的并切过去
    @discardableResult
    func setCustom(from src: URL) -> Bool {
        let fm = FileManager.default
        let ext = src.pathExtension.lowercased()
        guard ["gif", "mp4", "mov", "m4v"].contains(ext) else { return false }

        for n in Self.liveNames {
            try? fm.removeItem(at: docs.appendingPathComponent(n))
        }
        let dst = docs.appendingPathComponent("live.\(ext)")
        do {
            try fm.copyItem(at: src, to: dst)
            style = "custom"
            return true
        } catch {
            return false
        }
    }

    func removeCustom() {
        let fm = FileManager.default
        for n in Self.liveNames {
            try? fm.removeItem(at: docs.appendingPathComponent(n))
        }
        if style == "custom" { style = "none" }
    }

    private var pendingLoad: Task<Void,Never>?
    func load() {
        pendingLoad?.cancel()
        enabled = UserDefaults.standard.bool(forKey:"pref.wallpaperOn")
        guard enabled else { return }
        let file=fileURL
        pendingLoad=Task { [weak self] in
            let prepared=await Task.detached(priority:.utility) { () -> (UIImage,UIColor?)? in
                guard let bytes=try? Data(contentsOf:file,options:.mappedIfSafe),let img=LumoChatMedia.thumbnail(bytes,pixels:2048) else {return nil}
                return (img,Wallpaper.averageColor(img))
            }.value
            guard let self,!Task.isCancelled,self.enabled else { return }
            guard let (img,average)=prepared else { self.enabled=false; return }
            self.image=img
            if let average { self.apply(color:average) }
        }
    }

    func set(_ img: UIImage) {
        pendingLoad?.cancel()
        // 压缩存储，避免占空间
        let small = Self.downscale(img, maxSide: 3000)
        if let d = small.jpegData(compressionQuality: 0.95) {
            try? d.write(to: fileURL, options: .atomic)
        }
        image = small
        enabled = true
        UserDefaults.standard.set(true, forKey: "pref.wallpaperOn")
        apply(from: small, persist: true)
    }

    func remove() {
        pendingLoad?.cancel()
        image = nil
        enabled = false
        accent = .accentColor
        isDark = false
        UserDefaults.standard.set(false, forKey: "pref.wallpaperOn")
        try? fm.removeItem(at: fileURL)
    }

    // MARK: 取色

    private func apply(from img: UIImage, persist: Bool) {
        guard let c = Self.averageColor(img) else { return }
        apply(color:c)
    }
    private func apply(color c:UIColor) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)

        // 饱和一点，避免灰扑扑
        let hsv = Self.rgbToHSV(r, g, b)
        let boosted = Self.hsvToRGB(hsv.h,
                                    min(1, max(0.55, hsv.s)),
                                    min(0.9, max(0.45, hsv.v)))

        accent = Color(red: Double(boosted.r),
                       green: Double(boosted.g),
                       blue: Double(boosted.b))

        // 亮度决定遮罩深浅
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        isDark = lum < 0.5
    }

    nonisolated static func averageColor(_ img: UIImage) -> UIColor? {
        guard let ci = CIImage(image: img) else { return nil }
        let e = ci.extent
        guard let f = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ci,
            kCIInputExtentKey: CIVector(x: e.origin.x, y: e.origin.y,
                                        z: e.width, w: e.height)
        ]), let out = f.outputImage else { return nil }

        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB()])
        ctx.render(out, toBitmap: &px, rowBytes: 4,
                   bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBA8,
                   colorSpace: CGColorSpaceCreateDeviceRGB())
        return UIColor(red: CGFloat(px[0]) / 255,
                       green: CGFloat(px[1]) / 255,
                       blue: CGFloat(px[2]) / 255,
                       alpha: 1)
    }

    static func downscale(_ img: UIImage, maxSide: CGFloat) -> UIImage {
        let w = img.size.width * img.scale, h = img.size.height * img.scale
        guard w > 0, h > 0 else { return img }
        let s = min(1, maxSide / max(w, h))
        guard s < 1 else { return img }
        let size = CGSize(width: w * s, height: h * s)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    // MARK: HSV

    private static func rgbToHSV(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat)
        -> (h: CGFloat, s: CGFloat, v: CGFloat) {
        let mx = max(r, g, b), mn = min(r, g, b)
        let d = mx - mn
        var h: CGFloat = 0
        if d > 0 {
            if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, mx == 0 ? 0 : d / mx, mx)
    }

    private static func hsvToRGB(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat)
        -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let i = Int(h * 6)
        let f = h * 6 - CGFloat(i)
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i % 6 {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }
}
