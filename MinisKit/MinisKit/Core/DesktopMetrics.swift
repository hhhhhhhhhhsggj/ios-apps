import SwiftUI

/// 全局桌面比例：MacShell / WinDesktop / LinuxDesktop / MaterialDesktop / PseudoSystemView 共用。
/// 以 iPhone 横屏 844×390 的安全区可用尺寸为 1.0，缩放限制在 0.72–1.35，不再写死像素。
///
/// `top / bottom / leading / trailing` 是安全区（刘海、灵动岛、Home 指示条）四边的内缩量。
/// 各桌面把 GeometryReader 直接放在安全区内，此时四项都是 0；
/// 如果某个视图自己忽略了安全区，再把这四个值显式传进来即可。
///
/// `portrait` 为 true 时桌面进入竖屏单栏：窗口不按 `center / size` 摆放，而是铺满工作区（最大化），
/// 模型里的横屏几何保持不变，横屏回来立刻恢复。缩放仍按安全区尺寸算，所以竖屏不会溢出。
struct DesktopMetrics {
    let w: CGFloat
    let h: CGFloat
    let top: CGFloat
    let bottom: CGFloat
    let leading: CGFloat
    let trailing: CGFloat
    /// 竖屏单栏（最大化）模式
    let portrait: Bool

    static let baseW: CGFloat = 844
    static let baseH: CGFloat = 390

    init(w: CGFloat, h: CGFloat,
         top: CGFloat = 0,
         bottom: CGFloat = 0,
         leading: CGFloat = 0,
         trailing: CGFloat = 0,
         portrait: Bool = false) {
        self.w = w.isFinite ? max(1, w) : 1
        self.h = h.isFinite ? max(1, h) : 1
        self.top = max(0, top)
        self.bottom = max(0, bottom)
        self.leading = max(0, leading)
        self.trailing = max(0, trailing)
        self.portrait = portrait
    }

    // MARK: 安全区

    /// 安全区内可用的宽 / 高
    var safeW: CGFloat { max(160, w - leading - trailing) }
    var safeH: CGFloat { max(120, h - top - bottom) }

    var scale: CGFloat {
        let raw = min(safeW / Self.baseW, safeH / Self.baseH)
        guard raw.isFinite else { return 1 }
        return min(1.35, max(0.72, raw))
    }

    /// 按比例缩放并取整（用于间距 / 图标边长）
    func s(_ v: CGFloat) -> CGFloat { (v * scale).rounded() }

    // MARK: 通用尺寸

    var menuH: CGFloat { max(22, s(30)) }
    /// Dock 区域总高（含底部留白），窗口与图标都不应进入这块
    var dockH: CGFloat { max(46, s(64)) }
    var taskbarH: CGFloat { max(26, s(34)) }

    var titleFont: CGFloat { max(10, s(13)) }
    var smallFont: CGFloat { max(9, s(11)) }
    var tinyFont: CGFloat { max(8, s(9)) }
    var bodyFont: CGFloat { max(12, s(14)) }
    var icon: CGFloat { s(44) }
    var dock: CGFloat { s(46) }
    var gap: CGFloat { s(14) }
    var radius: CGFloat { s(12) }

    /// 菜单栏和 Dock 之间的可用高度（兼容旧调用）
    var contentH: CGFloat { max(80, safeH - menuH - dockH - s(12)) }

    // MARK: 图标

    /// 在给定行数下能放下的图标边长（含文字行高与间距）
    func iconFit(rows: Int, cols: Int = 2) -> CGFloat {
        iconFit(height: contentH, rows: rows)
    }

    /// 在指定高度内按行数把图标缩到不溢出（自动扣掉文字行高与间距）
    func iconFit(height: CGFloat, rows: Int) -> CGFloat {
        let n = CGFloat(max(rows, 1))
        let cell = max(26, height / n)
        let label = max(12, s(14))
        return max(s(20), min(icon, cell - label - s(6)))
    }

    // MARK: 窗口（整扇窗必须始终留在工作区内，标题栏与右下角拖拽柄都可达）

    var minWinW: CGFloat { max(220, s(280)) }
    var minWinH: CGFloat { max(160, s(200)) }

    /// 把窗口尺寸限制进工作区（四周留一点边距，保证边框、阴影与拖拽柄可见）
    func clampWindowSize(_ size: CGSize, in area: CGRect) -> CGSize {
        let margin = s(6)
        let maxW = max(140, area.width - margin * 2)
        let maxH = max(110, area.height - margin * 2)
        let minW = min(minWinW, maxW)
        let minH = min(minWinH, maxH)
        let width = size.width.isFinite ? size.width : minW
        let height = size.height.isFinite ? size.height : minH
        return CGSize(width: min(max(minW, width), maxW),
                      height: min(max(minH, height), maxH))
    }

    /// 把窗口中心限制进工作区：整扇窗都不会被屏幕边缘、刘海或键盘吞掉
    func clampWindowCenter(_ center: CGPoint,
                           size: CGSize,
                           in area: CGRect,
                           margin: CGFloat = 4) -> CGPoint {
        let halfW = size.width / 2
        let halfH = size.height / 2
        let loX = area.minX + halfW + margin
        let hiX = area.maxX - halfW - margin
        let loY = area.minY + halfH + margin
        let hiY = area.maxY - halfH - margin
        let wantX = center.x.isFinite ? center.x : area.midX
        let wantY = center.y.isFinite ? center.y : area.midY
        let x = loX <= hiX ? min(max(wantX, loX), hiX) : area.midX
        let y = loY <= hiY ? min(max(wantY, loY), hiY) : area.midY
        return CGPoint(x: x, y: y)
    }

    /// 默认窗口大小：略小于工作区，四周还能看到桌面背景
    func defaultWindowSize(in area: CGRect) -> CGSize {
        let margin = s(8)
        let wantW = min(area.width - margin * 2, max(s(360), area.width * 0.74))
        let wantH = min(area.height - margin * 2, max(s(220), area.height * 0.92))
        return clampWindowSize(CGSize(width: wantW, height: wantH), in: area)
    }
}
