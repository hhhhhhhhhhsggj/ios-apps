import SwiftUI
import UIKit

/// 各主题字体与回退：找不到系统字体时逐级回退到系统默认。
/// 解析结果启动时缓存一次，避免每个 body 都去实例化 UIFont。
enum ThemeFonts {
    private static let stacks: [AppTheme: [String]] = [
        .macos:    ["SF Pro Text", ".SFUI-Regular", "Helvetica Neue", "PingFang SC"],
        .win95:    ["Tahoma", "MS Sans Serif", "Geneva", "Helvetica Neue", "PingFang SC"],
        .winxp:    ["Tahoma", "Segoe UI", "Helvetica Neue", "PingFang SC"],
        .linux:    ["DejaVu Sans Mono", "Menlo", "Courier New", "Courier", "PingFang SC"],
        .material: ["Roboto", "Roboto-Regular", "Helvetica Neue", "PingFang SC"],
        .pseudo:   ["SF Pro Text", "Helvetica Neue", "PingFang SC"],
        .standard: ["PingFang SC"]
    ]

    /// theme → 实际可用的字体族名
    private static let resolved: [AppTheme: String] = {
        var out: [AppTheme: String] = [:]
        for (theme, names) in stacks {
            for name in names where UIFont(name: name, size: 12) != nil {
                out[theme] = name
                break
            }
        }
        return out
    }()

    /// 等宽字体族（终端 / Linux 主题）
    private static let monoName: String? = {
        let names = ["DejaVu Sans Mono", "Menlo", "Menlo-Regular", "Courier New", "Courier"]
        for name in names {
            if UIFont(name: name, size: 12) != nil { return name }
        }
        return nil
    }()

    /// 返回该主题可用的字体族名；nil 表示用系统字体
    static func family(for theme: AppTheme) -> String? {
        resolved[theme]
    }

    static func monoFamily() -> String? { monoName }

    /// 倍率限制在 0.75–1.6，避免极端值把窗口内容撑破
    private static func clampScale(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 1 }
        return min(1.6, max(0.75, value))
    }

    /// 主题字体。`scale` 用于窗口独立字号（默认 1）
    static func font(_ theme: AppTheme,
                     size: CGFloat,
                     weight: Font.Weight = .regular,
                     scale: CGFloat = 1) -> Font {
        let pt = max(7, (size * clampScale(scale)).rounded())
        if theme.style.mono {
            return mono(pt, weight: weight)
        }
        if let f = family(for: theme) {
            return .custom(f, size: pt).weight(weight)
        }
        return .system(size: pt, weight: weight)
    }

    /// 等宽字体：优先主题等宽族，否则系统等宽
    static func mono(_ size: CGFloat,
                     weight: Font.Weight = .regular,
                     scale: CGFloat = 1) -> Font {
        let pt = max(7, (size * clampScale(scale)).rounded())
        if let f = monoFamily() {
            return .custom(f, size: pt).weight(weight)
        }
        return .system(size: pt, weight: weight, design: .monospaced)
    }

    /// 窗口内字号倍率 → SwiftUI 动态字号（让 List / 表单等系统样式控件一起放大缩小）
    static func dynamicType(for scale: CGFloat) -> DynamicTypeSize {
        let v = clampScale(scale)
        if v < 0.86 { return .xSmall }
        if v < 0.96 { return .small }
        if v < 1.08 { return .large }
        if v < 1.2 { return .xLarge }
        if v < 1.32 { return .xxLarge }
        return .xxxLarge
    }
}
