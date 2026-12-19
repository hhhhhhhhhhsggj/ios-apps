import SwiftUI

/// 全局桌面比例：MacShell / WinDesktop / LinuxDesktop / MaterialDesktop / PseudoSystemView 共用。
/// 以 iPhone 横屏 844×390 为 1.0，缩放限制在 0.78–1.35，禁止再写死像素。
struct DesktopMetrics {
    let w: CGFloat
    let h: CGFloat

    static let baseW: CGFloat = 844
    static let baseH: CGFloat = 390

    var scale: CGFloat {
        min(1.35, max(0.78, min(w / Self.baseW, h / Self.baseH)))
    }

    func s(_ v: CGFloat) -> CGFloat { (v * scale).rounded() }

    var menuH: CGFloat { s(30) }
    var dockH: CGFloat { s(64) }
    var titleFont: CGFloat { s(13) }
    var smallFont: CGFloat { s(11) }
    var tinyFont: CGFloat { s(9) }
    var bodyFont: CGFloat { s(14) }
    var icon: CGFloat { s(44) }
    var dock: CGFloat { s(46) }
    var gap: CGFloat { s(14) }
    var radius: CGFloat { s(12) }

    /// 菜单栏和 Dock 之间的可用高度
    var contentH: CGFloat { max(100, h - menuH - dockH - s(12)) }

    /// 在给定行数下能放下的图标边长（含文字行高）
    func iconFit(rows: Int, cols: Int = 2) -> CGFloat {
        let cell = contentH / CGFloat(max(rows, 1))
        return min(icon, max(s(20), cell - s(22)))
    }
}
