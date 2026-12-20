import SwiftUI
import UIKit

// MARK: - 蓝紫光感设计系统（原生 Lumo 界面共用）
//
// 约定：
// 1. 只服务于「iOS 默认」主题，其它主题（Win95 / XP / Linux / macOS / Material / 伪系统）
//    继续走 Core/Theme.swift 里的 ThemeStyle，不受这里影响。
// 2. 全部颜色都是「深浅色双值」，尺寸用 @ScaledMetric / 相对字号，跟随动态字体缩放。
// 3. 动效都会检查 `dev.noAnim` 与「减弱动态效果」，关掉时静态呈现。

// MARK: 深浅色双值颜色

extension Color {
    /// 一个颜色同时给深浅色两套值，自动跟随系统外观
    init(lumoLight: Color, lumoDark: Color) {
        self.init(uiColor: UIColor { traits in
            let base = traits.userInterfaceStyle == .dark ? lumoDark : lumoLight
            return UIColor(base).resolvedColor(with: traits)
        })
    }
}

// MARK: 配色与渐变

enum LumoTheme {
    /// 亮蓝（浅色稍深一点保证白字对比，深色提亮）
    static let blue = Color(lumoLight: Color(red: 0.239, green: 0.463, blue: 0.980),
                            lumoDark: Color(red: 0.478, green: 0.667, blue: 1.000))
    /// 靛蓝
    static let indigo = Color(lumoLight: Color(red: 0.392, green: 0.408, blue: 0.945),
                              lumoDark: Color(red: 0.596, green: 0.616, blue: 1.000))
    /// 紫罗兰
    static let violet = Color(lumoLight: Color(red: 0.573, green: 0.341, blue: 0.965),
                              lumoDark: Color(red: 0.741, green: 0.580, blue: 1.000))
    /// 天青点缀
    static let cyan = Color(lumoLight: Color(red: 0.157, green: 0.702, blue: 0.933),
                            lumoDark: Color(red: 0.400, green: 0.831, blue: 0.984))

    /// 蓝 → 紫（图标、装饰条、边框描边）
    static var gradient: LinearGradient {
        LinearGradient(colors: [blue, violet],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 天青 → 蓝 → 紫（大面积柔光）
    static var coolGradient: LinearGradient {
        LinearGradient(colors: [cyan, blue, violet],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 高饱和实心渐变：白字保持对比度，深浅色通用
    static let solidGradient = LinearGradient(
        colors: [Color(red: 0.220, green: 0.420, blue: 0.988),
                 Color(red: 0.482, green: 0.298, blue: 0.957)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    /// 竖向高光：叠在渐变上做玻璃反光
    static let sheen = LinearGradient(
        colors: [Color.white.opacity(0.30), Color.white.opacity(0.03)],
        startPoint: .top, endPoint: .center)

    /// 深浅色通用的柔和投影色
    static func glow(_ scheme: ColorScheme, _ color: Color = violet) -> Color {
        color.opacity(scheme == .dark ? 0.34 : 0.22)
    }
}

// MARK: - 清晰流畅模式（默认开启）

/// 全局画质开关：`pref.crisp` 默认为 true（没写过这个偏好也按 true 处理）。
/// 开启时减少毛玻璃、模糊光斑、阴影与循环动画，布局与信息层级不变；关掉即恢复到原来的光感画质。
enum LumoCrisp {
    static let key = "pref.crisp"

    /// 未写入过偏好时按「清晰流畅」处理
    static var isOn: Bool {
        let d = UserDefaults.standard
        guard d.object(forKey: key) != nil else { return true }
        return d.bool(forKey: key)
    }
}

// MARK: - 是否允许动效

enum LumoMotion {
    /// 用户关掉动画 / 系统减弱动态 / 清晰流畅模式 → false
    static func allowed(_ reduceMotion: Bool) -> Bool {
        if reduceMotion { return false }
        if LumoCrisp.isOn { return false }
        if UserDefaults.standard.bool(forKey: "dev.noAnim") { return false }
        return true
    }
}

extension View {
    /// 清晰模式下完全不生成阴影层（省掉离屏渲染）
    @ViewBuilder
    func lumoShadow(_ color: Color, radius: CGFloat, y: CGFloat, enabled: Bool) -> some View {
        if enabled, radius > 0 {
            self.shadow(color: color, radius: radius, x: 0, y: y)
        } else {
            self
        }
    }
}

// MARK: - 光晕背景

/// 蓝紫柔光背景：几团低速漂浮的模糊光斑 + 很浅的竖向底色
struct LumoAuraBackground: View {
    /// 被壁纸 / 终端主题强制成深色底时为 true
    var onDark: Bool = false
    var intensity: Double = 1.0

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("pref.crisp") private var crisp = true
    @AppStorage("lumo.simple") private var minimalStyle = true
    @AppStorage("lumo.palette") private var paletteID = 0
    @State private var drift = false

    private var dark: Bool { onDark || scheme == .dark }
    private var animate: Bool { !crisp && LumoMotion.allowed(reduceMotion) }

    var body: some View {
        ZStack {
            base
            if !crisp && !minimalStyle {
                // 原画质：三团大半径模糊光斑 + 慢速漂移
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    ZStack {
                        orb(color: LumoTheme.blue, size: w * 1.05, opacity: dark ? 0.34 : 0.20)
                            .blur(radius: 90)
                            .offset(x: (drift ? -0.06 : -0.22) * w,
                                    y: (drift ? -0.06 : -0.14) * h)
                        orb(color: LumoTheme.violet, size: w * 0.95, opacity: dark ? 0.30 : 0.17)
                            .blur(radius: 100)
                            .offset(x: (drift ? 0.28 : 0.16) * w,
                                    y: (drift ? 0.62 : 0.74) * h)
                        orb(color: LumoTheme.cyan, size: w * 0.75, opacity: dark ? 0.16 : 0.11)
                            .blur(radius: 95)
                            .offset(x: (drift ? -0.30 : -0.12) * w,
                                    y: (drift ? 0.86 : 0.72) * h)
                    }
                    .frame(width: w, height: h)
                    .clipped()
                    .onAppear {
                        guard animate else { return }
                        withAnimation(.easeInOut(duration: 13).repeatForever(autoreverses: true)) {
                            drift = true
                        }
                    }
                }
            }
        }
        .ignoresSafeArea()
        .opacity(max(0.05, min(1, intensity)))
        .accessibilityHidden(true)
    }

    private var base: some View {
        LinearGradient(
            colors: dark
                ? [Color(red: 0.043, green: 0.047, blue: 0.078),
                   Color(red: 0.055, green: 0.051, blue: 0.098),
                   Color(red: 0.039, green: 0.043, blue: 0.071)]
                : [Color(red: 0.973, green: 0.976, blue: 1.000),
                   Color(red: 0.965, green: 0.961, blue: 0.996),
                   Color(red: 0.957, green: 0.965, blue: 1.000)],
            startPoint: .top, endPoint: .bottom)
    }

    private func orb(color: Color, size: CGFloat, opacity: Double) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color.opacity(opacity), color.opacity(0)],
                                 center: .center, startRadius: 0, endRadius: size / 2))
            .frame(width: size, height: size)
    }
}

// MARK: - 玻璃卡片

struct LumoCardModifier: ViewModifier {
    var radius: CGFloat = 20
    var tint: Color? = nil
    var elevated: Bool = true
    var material: Bool = true
    @Environment(\.colorScheme) private var scheme
    /// 清晰流畅（默认开）：去毛玻璃、去阴影，只留实色底 + 细描边
    @AppStorage("pref.crisp") private var crisp = true
    @AppStorage("lumo.simple") private var minimalStyle = true
    @AppStorage("lumo.palette") private var paletteID = 0

    func body(content: Content) -> some View {
        let base = tint ?? LumoTheme.violet
        let glass = material && !crisp && !minimalStyle
        let solid: AnyShapeStyle = AnyShapeStyle(scheme == .dark
                                                 ? Color(white: crisp ? 0.12 : 0.11).opacity(crisp ? 1 : 0.92)
                                                 : Color.white.opacity(crisp ? 0.94 : 0.86))
        if minimalStyle {
            content.background(Color(uiColor: .secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:12))
                .overlay { RoundedRectangle(cornerRadius:12).strokeBorder(Color.secondary.opacity(0.15),lineWidth:0.6) }
        } else {
        content
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(glass ? AnyShapeStyle(Material.ultraThinMaterial) : solid)
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(LinearGradient(
                                colors: [base.opacity(scheme == .dark ? (crisp ? 0.10 : 0.17) : 0.065),
                                         LumoTheme.blue.opacity(scheme == .dark ? (crisp ? 0.035 : 0.06) : 0.02),
                                         Color.clear],
                                startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(LinearGradient(
                        colors: [Color.white.opacity(scheme == .dark ? 0.20 : 0.85),
                                 base.opacity(scheme == .dark ? (crisp ? 0.30 : 0.22) : 0.16),
                                 Color.white.opacity(scheme == .dark ? 0.03 : 0.30)],
                        startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 0.8)
            }
            .lumoShadow(Color.black.opacity(scheme == .dark ? 0.38 : 0.07),
                        radius: elevated ? 13 : 0, y: elevated ? 6 : 0, enabled: !crisp && !minimalStyle)
            .lumoShadow(scheme == .dark ? Color.clear : LumoTheme.violet.opacity(0.06),
                        radius: elevated ? 6 : 0, y: elevated ? 2 : 0, enabled: !crisp && !minimalStyle)
        }
    }
}

extension View {
    /// 统一玻璃卡片：毛玻璃 + 蓝紫描边 + 柔影
    func lumoCard(radius: CGFloat = 20,
                  tint: Color? = nil,
                  elevated: Bool = true,
                  material: Bool = true) -> some View {
        modifier(LumoCardModifier(radius: radius, tint: tint,
                                  elevated: elevated, material: material))
    }
}

// MARK: - 图标方块

/// 渐变圆角图标：带高光、细描边与同色投影，尺寸随动态字体放大（有上限）
struct LumoIconTile: View {
    let symbol: String
    var gradient: [Color] = [LumoTheme.blue, LumoTheme.violet]
    var size: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @AppStorage("pref.crisp") private var crisp = true
    @AppStorage("lumo.simple") private var minimalStyle = true
    @AppStorage("lumo.palette") private var paletteID = 0

    private var side: CGFloat { min(size * min(scale, 1.32), size * 1.32) }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .symbolRenderingMode(.hierarchical)
            .frame(width: side, height: side)
            .background {
                ZStack {
                    LinearGradient(colors: minimalStyle ? [LumoPalette.tint(paletteID), LumoPalette.tint(paletteID)] : (gradient.isEmpty ? [LumoTheme.blue, LumoTheme.violet] : gradient),
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    if !crisp && !minimalStyle { LumoTheme.sheen }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: side * 0.28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.6)
            }
            .lumoShadow((gradient.first ?? LumoTheme.violet).opacity(0.38),
                        radius: side * 0.14, y: side * 0.07, enabled: !crisp && !minimalStyle)
            .accessibilityHidden(true)
    }
}

// MARK: - 权限圆球

/// 右上角权限圆球：三档颜色（只读红 / 标准绿 / 完全 蓝紫光），带呼吸光晕
struct PermissionOrb: View {
    let level: Int
    var size: CGFloat = 16

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("pref.crisp") private var crisp = true
    @AppStorage("lumo.simple") private var minimalStyle = true
    @AppStorage("lumo.palette") private var paletteID = 0
    @State private var pulse = false
    @State private var spin = false

    private var tint: Color {
        switch level {
        case 0:  return Color(red: 0.93, green: 0.26, blue: 0.32)
        case 1:  return Color(red: 0.18, green: 0.76, blue: 0.46)
        default: return LumoTheme.violet
        }
    }

    private var animate: Bool { !crisp && LumoMotion.allowed(reduceMotion) }

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [tint.opacity(crisp ? 0.35 : 0.55), tint.opacity(0)],
                                     center: .center, startRadius: 0, endRadius: size * 1.35))
                .frame(width: size * 2.7, height: size * 2.7)
                .scaleEffect(pulse ? 1.12 : 1.0)
                .opacity(pulse ? 0.9 : (crisp ? 0.75 : 0.55))
                .animation(animate
                           ? .easeInOut(duration: 2.0).repeatForever(autoreverses: true)
                           : nil,
                           value: pulse)

            if level == 2 {
                Circle()
                    .strokeBorder(LumoTheme.gradient, lineWidth: 1)
                    .frame(width: size + 5, height: size + 5)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(animate
                               ? .linear(duration: 2.6).repeatForever(autoreverses: false)
                               : nil,
                               value: spin)
                    .opacity(0.85)
            }

            Circle()
                .fill(
                    level == 2
                    ? AnyShapeStyle(RadialGradient(colors: [Color(red: 0.62, green: 0.78, blue: 1.0), LumoTheme.violet],
                                                   center: .init(x: 0.34, y: 0.30),
                                                   startRadius: 0, endRadius: size * 0.95))
                    : AnyShapeStyle(RadialGradient(colors: [Color.white.opacity(0.85), tint],
                                                   center: .init(x: 0.34, y: 0.30),
                                                   startRadius: 0, endRadius: size * 0.95))
                )
                .frame(width: size, height: size)
                .overlay {
                    Circle().strokeBorder(Color.white.opacity(crisp ? 0.38 : 0.55), lineWidth: 0.7)
                }
                .lumoShadow(tint.opacity(0.55), radius: 3.5, y: 1.5, enabled: !crisp && !minimalStyle)
        }
        .frame(width: size * 1.4, height: size * 1.4)
        .contentShape(Circle())
        .onAppear {
            guard animate else { return }
            pulse = true
            spin = true
        }
        .accessibilityLabel(level == 0 ? "权限：只读" : level == 1 ? "权限：标准" : "权限：完全")
    }
}

// MARK: - 按压动效

/// 轻按回弹，用于卡片、图标按钮（清晰流畅模式下只留轻微的透明度反馈，不做缩放回弹）
struct LumoPressStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    private var flat: Bool { LumoCrisp.isOn }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(flat ? 1 : (configuration.isPressed ? scale : 1))
            .opacity(configuration.isPressed ? (flat ? 0.72 : 0.92) : 1)
            .animation(flat ? nil : .spring(response: 0.30, dampingFraction: 0.72),
                       value: configuration.isPressed)
    }
}

/// 发送键等圆形按钮的呼吸放大
struct LumoGlowButtonStyle: ButtonStyle {
    var enabled: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var glow: Bool { enabled && LumoMotion.allowed(reduceMotion) }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : (enabled ? 1.0 : 0.96))
            .lumoShadow(LumoTheme.violet.opacity(0.40),
                        radius: configuration.isPressed ? 3 : 9, y: 4, enabled: glow)
            .animation(LumoMotion.allowed(reduceMotion)
                       ? .spring(response: 0.30, dampingFraction: 0.65)
                       : nil,
                       value: configuration.isPressed)
    }
}

// MARK: - 小装饰

/// 设置分组标题：渐变小竖条 + 文字
struct LumoSectionTitle: View {
    let title: String
    @ScaledMetric(relativeTo: .footnote) private var bar: CGFloat = 12

    var body: some View {
        HStack(spacing: 7) {
            Capsule()
                .fill(LumoTheme.gradient)
                .frame(width: 3, height: bar)
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.top, 4)
        .accessibilityAddTraits(.isHeader)
    }
}

/// 等待中三点律动（清晰流畅模式下静止显示三个点，不做循环动画）
struct LumoThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @AppStorage("pref.crisp") private var crisp = true
    @AppStorage("lumo.simple") private var minimalStyle = true
    @AppStorage("lumo.palette") private var paletteID = 0
    @State private var phase = false

    private var animate: Bool { !crisp && LumoMotion.allowed(reduceMotion) }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(LumoTheme.gradient)
                    .frame(width: 5.5, height: 5.5)
                    .scaleEffect(animate ? (phase ? 1.0 : 0.55) : 1.0)
                    .opacity(animate ? (phase ? 1.0 : 0.45) : 0.8)
                    .animation(animate
                               ? .easeInOut(duration: 0.55)
                                    .repeatForever(autoreverses: true)
                                    .delay(Double(i) * 0.16)
                               : nil,
                               value: phase)
            }
        }
        .frame(height: 12)
        .onAppear { phase = true }
        .accessibilityHidden(true)
    }
}

/// 聊天空状态主视觉：渐变光球 + 旋转光环 + 星芒呼吸
struct LumoHeroOrb: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @AppStorage("pref.crisp") private var crisp = true
    @AppStorage("lumo.simple") private var minimalStyle = true
    @AppStorage("lumo.palette") private var paletteID = 0
    @State private var spin = false
    @State private var breath = false

    private var animate: Bool { !crisp && LumoMotion.allowed(reduceMotion) }

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [LumoTheme.violet.opacity(scheme == .dark ? 0.48 : 0.30),
                                              LumoTheme.blue.opacity(scheme == .dark ? 0.20 : 0.10),
                                              Color.clear],
                                     center: .center, startRadius: 0, endRadius: 76))
                .frame(width: 152, height: 152)
                .scaleEffect(breath ? 1.06 : 0.94)
                .animation(animate
                           ? .easeInOut(duration: 2.6).repeatForever(autoreverses: true)
                           : nil,
                           value: breath)

            Circle()
                .strokeBorder(
                    AngularGradient(colors: [LumoTheme.cyan.opacity(0.0),
                                             LumoTheme.blue.opacity(0.85),
                                             LumoTheme.violet.opacity(0.95),
                                             LumoTheme.violet.opacity(0.0)],
                                    center: .center),
                    lineWidth: 2.2)
                .frame(width: 106, height: 106)
                .rotationEffect(.degrees(spin ? 360 : 0))
                .animation(animate
                           ? .linear(duration: 9).repeatForever(autoreverses: false)
                           : nil,
                           value: spin)

            Circle()
                .fill(LinearGradient(colors: [LumoTheme.blue.opacity(0.26),
                                              LumoTheme.violet.opacity(0.18)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 84, height: 84)
                .overlay {
                    Circle().strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(scheme == .dark ? 0.38 : 0.92),
                                                LumoTheme.violet.opacity(0.38)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 0.9)
                }
                .overlay {
                    Image(systemName: "sparkles")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(LumoTheme.gradient)
                        .symbolEffect(.pulse, isActive: animate)
                }
        }
        .frame(width: 124, height: 124)
        .onAppear {
            guard animate else { return }
            spin = true
            breath = true
        }
        .accessibilityHidden(true)
    }
}

/// 卡片进场：淡入 + 轻微上浮；清晰流畅 / 关闭动效时直接显示
struct LumoAppear: ViewModifier {
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("pref.crisp") private var crisp = true
    @AppStorage("lumo.simple") private var minimalStyle = true
    @AppStorage("lumo.palette") private var paletteID = 0
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .onAppear {
                guard !crisp, LumoMotion.allowed(reduceMotion), !shown else {
                    shown = true
                    return
                }
                withAnimation(.spring(response: 0.52, dampingFraction: 0.86).delay(delay)) {
                    shown = true
                }
            }
    }
}

extension View {
    /// 进场动效（设置卡片 / 列表卡片用）
    func lumoAppear(delay: Double = 0) -> some View {
        modifier(LumoAppear(delay: delay))
    }
}

/// 渐变描边的胶囊标签
struct LumoPill: View {
    let text: String
    var icon: String? = nil
    var tint: Color = LumoTheme.violet

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold))
            }
            Text(text).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(tint.opacity(0.12), in: Capsule())
        .overlay {
            Capsule().strokeBorder(tint.opacity(0.22), lineWidth: 0.6)
        }
    }
}
