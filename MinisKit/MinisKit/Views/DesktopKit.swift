import SwiftUI
import UIKit

// MARK: - 窗口模型

/// 每个窗口独立的几何 / 字体状态；`center`、`size` 为 nil 时由桌面自动摆放。
/// 所有坐标都在桌面（安全区）坐标系里。
struct DesktopWindow: Identifiable {
    let id = UUID()
    var kind: AppWindow.Kind
    var decor: String = ""
    /// 窗口中心
    var center: CGPoint? = nil
    /// 窗口大小
    var size: CGSize? = nil
    /// 窗口内字号倍率（0.9 ~ 1.3），每个窗口互不影响
    var fontScale: CGFloat = 1
    /// 是否最大化
    var portraitCenter: CGPoint?
    var portraitSize: CGSize?
    var portraitZoomed = false
    var zoomed: Bool = false
    /// 最大化前的位置 / 大小，用于还原
    var savedCenter: CGPoint? = nil
    var savedSize: CGSize? = nil

    init(kind: AppWindow.Kind, decor: String = "") {
        self.kind = kind
        self.decor = decor
    }
}

// MARK: - 窗口集合操作（各桌面共用）

extension Array where Element == DesktopWindow {
    /// 打开窗口：已存在则置顶，否则追加
    mutating func desktopOpen(_ kind: AppWindow.Kind, decor: String = "") {
        if let i = firstIndex(where: { $0.kind == kind && $0.decor == decor }) {
            let w = remove(at: i)
            append(w)
        } else {
            append(DesktopWindow(kind: kind, decor: decor))
        }
    }

    mutating func desktopFocus(_ id: UUID) {
        guard let i = firstIndex(where: { $0.id == id }), i < count - 1 else { return }
        let w = remove(at: i)
        append(w)
    }

    mutating func desktopClose(_ id: UUID) {
        removeAll { $0.id == id }
    }

    mutating func desktopMove(_ id: UUID, to center: CGPoint) {
        guard let i = firstIndex(where: { $0.id == id }) else { return }
        self[i].center = center
        self[i].zoomed = false
    }

    mutating func desktopResize(_ id: UUID, to size: CGSize, center: CGPoint) {
        guard let i = firstIndex(where: { $0.id == id }) else { return }
        self[i].size = size
        self[i].center = center
        self[i].zoomed = false
    }

    /// 最大化 / 还原
    mutating func desktopZoom(_ id: UUID) {
        guard let i = firstIndex(where: { $0.id == id }) else { return }
        if self[i].zoomed {
            self[i].zoomed = false
            if let c = self[i].savedCenter { self[i].center = c }
            if let s = self[i].savedSize { self[i].size = s }
            self[i].savedCenter = nil
            self[i].savedSize = nil
        } else {
            self[i].savedCenter = self[i].center
            self[i].savedSize = self[i].size
            self[i].zoomed = true
        }
    }

    mutating func desktopFont(_ id: UUID, scale: CGFloat) {
        guard let i = firstIndex(where: { $0.id == id }) else { return }
        self[i].fontScale = Swift.min(1.3, Swift.max(0.9, scale))
    }

    func desktopZIndex(_ id: UUID) -> Double {
        Double(firstIndex(where: { $0.id == id }) ?? 0)
    }

    func desktopIsActive(_ id: UUID) -> Bool { last?.id == id }
}

// MARK: - 退出桌面

@MainActor
enum DesktopExit {
    static func leave() {
        withAnimation(.easeInOut(duration: 0.2)) {
            ThemeStore.shared.theme = .standard
        }
    }
}

// MARK: - 窗口外观

enum DesktopWindowStyle {
    case mac
    case win95
    case winxp
    case linux
    case material

    var theme: AppTheme {
        switch self {
        case .mac: return .macos
        case .win95: return .win95
        case .winxp: return .winxp
        case .linux: return .linux
        case .material: return .material
        }
    }

    /// 标题栏高度（保证手指能按住拖动）
    func titleBarHeight(_ m: DesktopMetrics) -> CGFloat {
        switch self {
        case .mac: return max(30, m.s(32))
        case .win95: return max(28, m.s(28))
        case .winxp: return max(30, m.s(32))
        case .linux: return max(36, m.s(36))
        case .material: return max(36, m.s(40))
        }
    }

    /// 每种主题的配色（保证深浅色下都有足够对比）；`scheme` 是窗口外的当前深浅色
    func palette(m: DesktopMetrics, active: Bool, glass: Int = 0, scheme: ColorScheme = .light) -> DesktopPalette {
        switch self {
        case .mac:
            let dark = scheme == .dark
            return DesktopPalette(
                titleBG: AnyShapeStyle(Color(white: dark ? (active ? 0.22 : 0.16) : (active ? 0.96 : 0.90))),
                titleText: dark ? Color(white: 0.95) : Color(white: 0.12),
                controlBG: dark ? Color.white.opacity(0.16) : Color.white.opacity(0.92),
                controlText: dark ? Color(white: 0.95) : Color(white: 0.12),
                bodyBG: AnyShapeStyle(Color(white: dark ? (active ? 0.15 : 0.11) : (active ? 0.985 : 0.95))),
                contentBG: AnyShapeStyle(Color(.systemBackground)),
                border: dark ? Color.white.opacity(0.18) : Color.black.opacity(0.16),
                borderWidth: 0.8,
                corner: max(9, m.s(11)),
                shadowColor: Color.black.opacity(active ? 0.42 : 0.28),
                shadowRadius: max(8, m.s(20)),
                bevel: false,
                contentScheme: nil,
                tint: nil)

        case .win95:
            return DesktopPalette(
                titleBG: AnyShapeStyle(LinearGradient(
                    colors: [Color(red: 0.0, green: 0.0, blue: 0.62),
                             Color(red: 0.0, green: 0.0, blue: 0.82)],
                    startPoint: .leading, endPoint: .trailing)),
                titleText: .white,
                controlBG: Color(white: 0.78),
                controlText: .black,
                bodyBG: AnyShapeStyle(Color(white: 0.78)),
                contentBG: AnyShapeStyle(Color(white: 0.985)),
                border: Color(white: 0.15),
                borderWidth: 2,
                corner: 0,
                shadowColor: Color.black.opacity(0.35),
                shadowRadius: m.s(6),
                bevel: true,
                contentScheme: .light,
                tint: Color(red: 0.0, green: 0.0, blue: 0.62))

        case .winxp:
            return DesktopPalette(
                titleBG: AnyShapeStyle(LinearGradient(
                    colors: [Color(red: 0.10, green: 0.32, blue: 0.84),
                             Color(red: 0.38, green: 0.62, blue: 0.98)],
                    startPoint: .leading, endPoint: .trailing)),
                titleText: .white,
                controlBG: Color(red: 0.92, green: 0.94, blue: 1.0),
                controlText: Color(red: 0.08, green: 0.14, blue: 0.35),
                bodyBG: AnyShapeStyle(Color(red: 0.93, green: 0.95, blue: 1.0)),
                contentBG: AnyShapeStyle(Color(white: 0.99)),
                border: Color(red: 0.12, green: 0.30, blue: 0.72),
                borderWidth: 1.5,
                corner: max(6, m.s(8)),
                shadowColor: Color.black.opacity(0.35),
                shadowRadius: max(4, m.s(12)),
                bevel: false,
                contentScheme: .light,
                tint: Color(red: 0.19, green: 0.42, blue: 0.83))

        case .linux:
            return DesktopPalette(
                titleBG: AnyShapeStyle(Color(red: 0.11, green: 0.125, blue: 0.135)),
                titleText: Color(red: 0.42, green: 0.95, blue: 0.50),
                controlBG: Color.white.opacity(0.08),
                controlText: Color(red: 0.80, green: 0.97, blue: 0.82),
                bodyBG: AnyShapeStyle(Color(red: 0.055, green: 0.06, blue: 0.065)),
                contentBG: AnyShapeStyle(Color(red: 0.05, green: 0.055, blue: 0.06)),
                border: Color(red: 0.30, green: 0.80, blue: 0.40).opacity(0.55),
                borderWidth: 1,
                corner: 0,
                shadowColor: Color.black.opacity(0.55),
                shadowRadius: m.s(12),
                bevel: false,
                contentScheme: .dark,
                tint: Color(red: 0.35, green: 0.90, blue: 0.45))

        case .material:
            let bg: AnyShapeStyle
            switch glass {
            case 1: bg = AnyShapeStyle(Material.ultraThinMaterial)
            case 2: bg = AnyShapeStyle(Color.white)
            default: bg = AnyShapeStyle(Color.white.opacity(0.96))
            }
            return DesktopPalette(
                titleBG: AnyShapeStyle(Color(red: 0.40, green: 0.30, blue: 0.86)),
                titleText: .white,
                controlBG: Color.white.opacity(0.24),
                controlText: .white,
                bodyBG: bg,
                contentBG: AnyShapeStyle(Color.clear),
                border: Color.black.opacity(0.06),
                borderWidth: 0,
                corner: max(16, m.s(24)),
                shadowColor: Color.black.opacity(0.26),
                shadowRadius: max(10, m.s(22)),
                bevel: false,
                contentScheme: glass == 1 ? .dark : .light,
                tint: Color(red: 0.40, green: 0.30, blue: 0.86))
        }
    }
}

struct DesktopPalette {
    var titleBG: AnyShapeStyle
    var titleText: Color
    var controlBG: Color
    var controlText: Color
    var bodyBG: AnyShapeStyle
    var contentBG: AnyShapeStyle
    var border: Color
    var borderWidth: CGFloat
    var corner: CGFloat
    var shadowColor: Color
    var shadowRadius: CGFloat
    var bevel: Bool
    /// 非 nil 时窗口内容强制使用这套深浅色（Windows 浅色 / Linux 深色）
    var contentScheme: ColorScheme?
    var tint: Color?
}

// MARK: - 窗口外框（标题栏拖动 / 右下角缩放 / 最大化 / 独立字体）

@MainActor
struct DesktopWindowFrame<Content: View>: View {
    private let window: DesktopWindow
    private let style: DesktopWindowStyle
    private let title: String
    private let m: DesktopMetrics
    private let workArea: CGRect
    private let active: Bool
    private let glass: Int
    private let cascade: Int
    private let onFocus: () -> Void
    private let onClose: () -> Void
    private let onMove: (CGPoint) -> Void
    private let onResize: (CGSize, CGPoint) -> Void
    private let onZoom: () -> Void
    private let onFont: (CGFloat) -> Void
    private let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @State private var dragBase: CGPoint?
    @State private var resizeBase: CGSize?
    @State private var resizeBaseCenter: CGPoint?

    init(window: DesktopWindow,
         style: DesktopWindowStyle,
         title: String,
         m: DesktopMetrics,
         workArea: CGRect,
         active: Bool,
         glass: Int = 0,
         cascade: Int = 0,
         onFocus: @escaping () -> Void = {},
         onClose: @escaping () -> Void = {},
         onMove: @escaping (CGPoint) -> Void = { _ in },
         onResize: @escaping (CGSize, CGPoint) -> Void = { _, _ in },
         onZoom: @escaping () -> Void = {},
         onFont: @escaping (CGFloat) -> Void = { _ in },
         @ViewBuilder content: () -> Content) {
        self.window = window
        self.style = style
        self.title = title
        self.m = m
        self.workArea = workArea
        self.active = active
        self.glass = glass
        self.cascade = cascade
        self.onFocus = onFocus
        self.onClose = onClose
        self.onMove = onMove
        self.onResize = onResize
        self.onZoom = onZoom
        self.onFont = onFont
        self.content = content()
    }

    // MARK: 计算后的几何

    private var palette: DesktopPalette {
        style.palette(m: m, active: active, glass: glass, scheme: colorScheme)
    }

    private var fontScale: CGFloat {
        guard window.fontScale.isFinite else { return 1 }
        return min(1.3, max(0.9, window.fontScale))
    }

    /// 铺满工作区：横屏时是「最大化」的窗口，竖屏单栏时是前台窗口（不写回模型，横屏几何保持不变）
    private var fillsArea: Bool { (m.portrait && style != .linux) || window.zoomed }

    private var size: CGSize {
        if fillsArea {
            return m.clampWindowSize(workArea.size, in: workArea)
        }
        if style == .linux, window.size == nil {
            let fraction: CGFloat = m.portrait ? 0.90 : 0.76
            return m.clampWindowSize(CGSize(width: workArea.width * fraction, height: workArea.height * 0.78), in: workArea)
        }
        let want = window.size ?? m.defaultWindowSize(in: workArea)
        return m.clampWindowSize(want, in: workArea)
    }

    private var center: CGPoint {
        let area = workArea
        if fillsArea {
            return m.clampWindowCenter(CGPoint(x: area.midX, y: area.midY), size: size, in: area)
        }
        // 自动摆放时按窗口顺序错开一点，多窗口叠放时也能直接抓到后面的标题栏
        let step = CGFloat(min(max(cascade, 0), 4))
        let auto = CGPoint(x: area.midX + step * m.s(14), y: area.midY + step * m.s(12))
        let want = window.center ?? auto
        return m.clampWindowCenter(want, size: size, in: area)
    }

    // MARK: body

    var body: some View {
        VStack(spacing: 0) {
            titleBar

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.contentBG)
                .environment(\.dynamicTypeSize, ThemeFonts.dynamicType(for: fontScale))
                .environment(\.colorScheme, palette.contentScheme ?? colorScheme)
                .tint(palette.tint ?? Color.accentColor)
                .clipped()
        }
        .frame(width: size.width, height: size.height)
        .background(palette.bodyBG)
        .clipShape(RoundedRectangle(cornerRadius: palette.corner, style: .continuous))
        .overlay { frameBorder }
        .overlay(alignment: .bottomTrailing) {
            if !fillsArea { resizeGrip }
        }
        .shadow(color: palette.shadowColor,
                radius: palette.shadowRadius,
                x: 0,
                y: active ? max(3, m.s(9)) : max(2, m.s(4)))
        .contentShape(RoundedRectangle(cornerRadius: palette.corner, style: .continuous))
        .simultaneousGesture(
            TapGesture().onEnded { onFocus() }
        )
        .position(x: center.x, y: center.y)
        .onChange(of: m.portrait) { _, _ in
            dragBase = nil; resizeBase = nil; resizeBaseCenter = nil
        }
    }

    // MARK: 标题栏

    private var titleBar: some View {
        HStack(spacing: m.s(6)) {
            if style == .mac {
                macLights
                Spacer(minLength: m.s(4))
                titleLabel
                Spacer(minLength: m.s(4))
                Color.clear.frame(width: max(58, m.s(72)), height: 1)
            } else {
                titleLabel
                Spacer(minLength: m.s(4))
                chromeButtons
            }
        }
        .padding(.horizontal, style == .mac ? m.s(10) : m.s(8))
        .frame(height: style.titleBarHeight(m))
        .frame(maxWidth: .infinity)
        .background(palette.titleBG)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.border.opacity(style == .material ? 0 : 0.45))
                .frame(height: 1)
        }
        .contentShape(Rectangle())
        .gesture(titleDrag)
        .simultaneousGesture(
            TapGesture(count: 2).onEnded { if !m.portrait || style == .linux { onZoom() } }
        )
    }

    private var titleLabel: some View {
        Text(title)
            .font(ThemeFonts.font(style.theme,
                                  size: style == .material ? m.bodyFont : m.titleFont,
                                  weight: titleWeight,
                                  scale: fontScale))
            .foregroundStyle(palette.titleText)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var titleWeight: Font.Weight {
        switch style {
        case .mac: return .semibold
        case .win95, .winxp: return .bold
        case .linux: return .regular
        case .material: return .semibold
        }
    }

    private var macLights: some View {
        HStack(spacing: max(4, m.s(7))) {
            TrafficLight(color: Color(red: 1.0, green: 0.37, blue: 0.34),
                         symbol: "xmark", action: onClose)
            TrafficLight(color: Color(red: 1.0, green: 0.74, blue: 0.18),
                         symbol: "textformat", action: stepFont)
            if !m.portrait {
                TrafficLight(color: Color(red: 0.16, green: 0.80, blue: 0.25),
                             symbol: window.zoomed
                                ? "arrow.down.right.and.arrow.up.left"
                                : "arrow.up.left.and.arrow.down.right",
                             action: onZoom)
            }
        }
    }

    @ViewBuilder
    private var chromeButtons: some View {
        switch style {
        case .win95, .winxp:
            HStack(spacing: max(2, m.s(3))) {
                winButton("Aa", action: stepFont)
                if !m.portrait {
                    winButton(window.zoomed ? "❐" : "□", action: onZoom)
                }
                winButton("×", action: onClose)
            }
        case .linux:
            HStack(spacing: m.s(6)) {
                linuxButton("[Aa]", color: Color(red: 0.55, green: 0.95, blue: 0.62), action: stepFont)
                linuxButton(window.zoomed ? "[−]" : "[+]", color: Color(red: 0.55, green: 0.95, blue: 0.62), action: onZoom)
                linuxButton("[x]", color: Color(red: 1.0, green: 0.48, blue: 0.45), action: onClose)
            }
        case .material:
            HStack(spacing: m.s(6)) {
                roundButton("Aa", action: stepFont)
                if !m.portrait {
                    roundButton(window.zoomed
                                ? "arrow.down.right.and.arrow.up.left"
                                : "arrow.up.left.and.arrow.down.right",
                                action: onZoom)
                }
                roundButton("xmark", action: onClose)
            }
        case .mac:
            Color.clear.frame(width: 1, height: 1)
        }
    }

    private func winButton(_ label: String, action: @escaping () -> Void) -> some View {
        let r: CGFloat = style == .winxp ? 4 : 0
        return Button(action: action) {
            Text(label)
                .font(ThemeFonts.font(style.theme,
                                      size: max(10, m.smallFont),
                                      weight: .bold,
                                      scale: fontScale))
                .foregroundStyle(palette.controlText)
                .lineLimit(1)
                .frame(minWidth: max(24, m.s(26)), minHeight: max(20, m.s(22)))
                .background(palette.controlBG,
                            in: RoundedRectangle(cornerRadius: r, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: r, style: .continuous)
                        .stroke(Color.white.opacity(0.75), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
    }

    private func linuxButton(_ label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(ThemeFonts.mono(max(10, m.smallFont), weight: .regular, scale: fontScale))
                .foregroundStyle(color)
                .lineLimit(1)
                .frame(minWidth: 28, minHeight: max(22, m.s(24)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func roundButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if label == "Aa" {
                    Text(label)
                        .font(ThemeFonts.font(.material,
                                              size: max(10, m.smallFont),
                                              weight: .semibold,
                                              scale: fontScale))
                } else {
                    Image(systemName: label)
                        .font(.system(size: max(10, m.smallFont), weight: .semibold))
                }
            }
            .foregroundStyle(palette.controlText)
            .lineLimit(1)
            .frame(width: max(28, m.s(30)), height: max(28, m.s(30)))
            .background(palette.controlBG, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private var frameBorder: some View {
        let shape = RoundedRectangle(cornerRadius: palette.corner, style: .continuous)
        return ZStack {
            if palette.bevel {
                shape.strokeBorder(Color.black.opacity(0.6), lineWidth: max(1, palette.borderWidth))
                shape.inset(by: max(1, palette.borderWidth))
                    .strokeBorder(Color.white.opacity(0.55), lineWidth: 1)
            } else if palette.borderWidth > 0 {
                shape.strokeBorder(palette.border, lineWidth: palette.borderWidth)
            }
        }
    }

    // MARK: 拖动

    private var titleDrag: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: CoordinateSpace.named("desktop"))
            .onChanged { value in
                guard !fillsArea else { return }
                if dragBase == nil { dragBase = center; if style == .linux { onFocus() } }
                let base = dragBase ?? center
                let target = CGPoint(x: base.x + value.translation.width,
                                     y: base.y + value.translation.height)
                onMove(m.clampWindowCenter(target, size: size, in: workArea))
            }
            .onEnded { _ in
                dragBase = nil
            }
    }

    // MARK: 缩放

    private var gripColor: Color {
        switch style {
        case .mac: return Color.secondary
        case .win95, .winxp: return Color(white: 0.18)
        case .linux: return Color(red: 0.42, green: 0.95, blue: 0.50)
        case .material: return Color(white: 0.30).opacity(0.75)
        }
    }

    private var resizeGrip: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: style == .linux ? 16 : max(9, m.s(10)), weight: .bold))
                    .foregroundStyle(gripColor)
                    .padding(.trailing, style == .win95 ? 0 : m.s(4))
                    .padding(.bottom, style == .win95 ? 0 : m.s(4))
            }
        }
        .frame(width: max(38, m.s(42)), height: max(34, m.s(38)))
        .contentShape(Rectangle())
        .gesture(resizeDrag)
        .accessibilityLabel("拖动改变窗口大小")
    }

    private var resizeDrag: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: CoordinateSpace.named("desktop"))
            .onChanged { value in
                guard !fillsArea else { return }
                if resizeBase == nil {
                    if style == .linux { onFocus() }
                    resizeBase = size
                    resizeBaseCenter = center
                }
                let base = resizeBase ?? size
                let baseCenter = resizeBaseCenter ?? center
                let wanted = CGSize(width: base.width + value.translation.width,
                                    height: base.height + value.translation.height)
                let newSize = m.clampWindowSize(wanted, in: workArea)
                let newCenter = CGPoint(x: baseCenter.x + (newSize.width - base.width) / 2,
                                        y: baseCenter.y + (newSize.height - base.height) / 2)
                onResize(newSize, m.clampWindowCenter(newCenter, size: newSize, in: workArea))
            }
            .onEnded { _ in
                resizeBase = nil
                resizeBaseCenter = nil
            }
    }

    // MARK: 字号

    private func stepFont() {
        let steps: [CGFloat] = [0.9, 1.0, 1.15, 1.3]
        let cur = fontScale
        let next = steps.first(where: { $0 > cur + 0.001 }) ?? steps[0]
        onFont(next)
    }
}

/// macOS 红绿灯按钮
@MainActor
struct TrafficLight: View {
    let color: Color
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(color)
                Image(systemName: symbol)
                    .font(.system(size: 8, weight: .black))
                    .foregroundStyle(Color.black.opacity(0.55))
            }
            .frame(width: 15, height: 15)
            .frame(width: 22, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 图标拖动

/// 按手指位置计算桌面图标的新偏移：图标中心限制在 `bounds` 内（已按图标半径内缩），
/// 因此图标永远不会被拖到刘海、菜单栏或 Dock 下面。
func desktopIconOffset(base: CGSize, start: CGPoint, location: CGPoint, bounds: CGRect) -> CGSize {
    let clampedX = min(max(location.x, bounds.minX), bounds.maxX)
    let clampedY = min(max(location.y, bounds.minY), bounds.maxY)
    return CGSize(width: base.width + clampedX - start.x,
                  height: base.height + clampedY - start.y)
}
