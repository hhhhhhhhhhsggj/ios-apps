import SwiftUI

/// 桌面在竖屏 / 横屏之间的连续切换（MacShell / WinDesktop / LinuxDesktop / MaterialDesktop / PseudoSystemView 共用）。
///
/// 竖屏 = 单栏最大化：桌面主题不退出，已打开的窗口、每扇窗的横屏位置 / 大小 / 字号 / 最大化状态全部留在
/// `wins` 模型里不动，只把前台的窗口铺满安全区；横屏回来时原样恢复，不需要任何快照或重建。
/// 不强制横屏：只根据 size class 选择布局。键盘弹出不会改变 size class（竖屏仍为 .regular，横屏仍为 .compact），
/// 因此输入时不会误触发横竖切换；布局高度由 GeometryReader 自动跟随键盘收缩。
enum DesktopLayoutMode {
    /// `verticalSizeClass` 不是 .compact 即竖屏（iPhone 上竖屏为 .regular，横屏为 .compact）
    static func portrait(_ vertical: UserInterfaceSizeClass?) -> Bool {
        vertical != .compact
    }
}

/// 过渡时长 / 曲线统一在这里，全部遵循「减弱动态效果」。
/// 开启后不做缩放、位移和弹簧，只保留极短的交叉淡化，避免眩晕。
enum DesktopMotion {
    /// 横竖切换时窗口 / 图标 / 栏位的布局过渡
    static func layout(_ reduce: Bool) -> Animation {
        reduce ? .easeInOut(duration: 0.12) : .spring(response: 0.40, dampingFraction: 0.88)
    }

    /// 同一方向内的状态变化：窗口开关、最大化、聚焦、切应用
    static func window(_ reduce: Bool) -> Animation {
        reduce ? .easeInOut(duration: 0.10) : .easeInOut(duration: 0.20)
    }

    /// 主题切换时的桌面 ↔ 手机界面交叉淡化
    static func fade(_ reduce: Bool) -> Animation {
        reduce ? .easeInOut(duration: 0.10) : .easeInOut(duration: 0.22)
    }

    /// 窗口出现 / 关闭的过渡：减弱动态时只淡化，不做缩放
    static func windowTransition(_ reduce: Bool,
                                 insertion: AnyTransition,
                                 removal: AnyTransition? = nil) -> AnyTransition {
        reduce ? .opacity : .asymmetric(insertion: insertion, removal: removal ?? insertion)
    }
}

extension View {
    /// 竖屏单栏时只让当前窗口可见：其余窗口继续留在视图树里（内容状态、滚动位置都不丢），
    /// 只是透明、不响应触摸、对读屏隐藏。用透明度而不是 if / else，结构不变化，横屏回来直接复原。
    func desktopWindowSlot(active: Bool, portrait: Bool) -> some View {
        let hidden = portrait && !active
        return self
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
    }
}

extension Array where Element == DesktopWindow {
    /// 竖屏且存在窗口时，桌面图标栏让位给最大化窗口
    func desktopRailVisible(portrait: Bool) -> Bool {
        !portrait || isEmpty
    }
}
