import SwiftUI
import UIKit

/// 各主题字体与回退：找不到系统字体时逐级回退到系统默认
enum ThemeFonts {
    private static let stacks: [AppTheme: [String]] = [
        .macos:    ["SF Pro Text", "SF Pro Display", ".SFUI-Regular", "Helvetica Neue", "PingFang SC"],
        .win95:    ["Tahoma", "MS Sans Serif", "Geneva", "PingFang SC"],
        .winxp:    ["Tahoma", "Segoe UI", "PingFang SC"],
        .linux:    ["DejaVu Sans Mono", "Menlo", "Courier New", "PingFang SC"],
        .material: ["Roboto", "Roboto-Regular", "PingFang SC"],
        .pseudo:   ["SF Pro Text", "Helvetica Neue", "PingFang SC"],
        .standard: ["PingFang SC"]
    ]

    /// 返回该主题可用的字体族名（保证非 nil，最差返回 nil 表示用系统字体）
    static func family(for theme: AppTheme) -> String? {
        for name in stacks[theme] ?? [] {
            if UIFont(name: name, size: 12) != nil { return name }
        }
        return nil
    }

    static func font(_ theme: AppTheme, size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let f = family(for: theme) {
            return .custom(f, size: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if UIFont(name: "DejaVu Sans Mono", size: size) != nil {
            return .custom("DejaVu Sans Mono", size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: .monospaced)
    }
}
