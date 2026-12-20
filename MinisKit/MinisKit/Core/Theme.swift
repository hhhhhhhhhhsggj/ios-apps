import SwiftUI

/// 视觉主题：不只是换配色，控件形状、边框、字体都跟着变
enum AppTheme: String, CaseIterable, Identifiable {
    case standard
    case workbench
    case win95
    case winxp
    case linux
    case macos
    case material
    case pseudo

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "iOS 默认"
        case .workbench: return "电脑工作台"
        case .win95:    return "Windows 95"
        case .winxp:    return "Windows XP"
        case .linux:    return "Linux 终端"
        case .macos:    return "macOS"
        case .material: return "Material"
        case .pseudo:   return "伪系统桌面"
        }
    }

    var hint: String {
        switch self {
        case .standard: return "系统原生样式"
        case .workbench: return "对话与文件、终端、预览并排使用"
        case .win95:    return "方角、灰底、立体边框"
        case .winxp:    return "蓝渐变标题、圆角高光"
        case .linux:    return "黑底绿字、等宽、直角"
        case .macos:    return "大圆角、半透明、细边"
        case .material: return "胶囊形、纯色、大阴影"
        case .pseudo:   return "假系统主屏 + Lumo 一个真应用"
        }
    }

    var style: ThemeStyle {
        switch self {
        case .standard, .workbench:
            return ThemeStyle(
                bubbleRadius: 16, inputRadius: 18, buttonRadius: 18,
                borderWidth: 0, bevel: false, shadow: false,
                mono: false, uppercase: false,
                accent: .accentColor,
                bubbleBG: Color(.secondarySystemBackground),
                userBubbleBG: nil,
                onDarkText: nil)

        case .win95:
            return ThemeStyle(
                bubbleRadius: 0, inputRadius: 0, buttonRadius: 0,
                borderWidth: 2, bevel: true, shadow: false,
                mono: false, uppercase: false,
                accent: Color(red: 0.0, green: 0.0, blue: 0.50),
                bubbleBG: Color(white: 0.84),
                userBubbleBG: Color(red: 0.0, green: 0.0, blue: 0.50),
                onDarkText: nil)

        case .winxp:
            return ThemeStyle(
                bubbleRadius: 4, inputRadius: 3, buttonRadius: 4,
                borderWidth: 1, bevel: true, shadow: false,
                mono: false, uppercase: false,
                accent: Color(red: 0.19, green: 0.42, blue: 0.83),
                bubbleBG: Color(red: 0.93, green: 0.95, blue: 1.0),
                userBubbleBG: Color(red: 0.19, green: 0.42, blue: 0.83),
                onDarkText: nil)

        case .linux:
            return ThemeStyle(
                bubbleRadius: 2, inputRadius: 2, buttonRadius: 2,
                borderWidth: 1, bevel: false, shadow: false,
                mono: true, uppercase: false,
                accent: Color(red: 0.35, green: 0.95, blue: 0.45),
                bubbleBG: Color(white: 0.07),
                userBubbleBG: Color(red: 0.10, green: 0.32, blue: 0.14),
                onDarkText: Color(red: 0.75, green: 0.98, blue: 0.78))

        case .macos:
            return ThemeStyle(
                bubbleRadius: 12, inputRadius: 10, buttonRadius: 9,
                borderWidth: 0.5, bevel: false, shadow: true,
                mono: false, uppercase: false,
                accent: Color(red: 0.0, green: 0.48, blue: 1.0),
                bubbleBG: Color(.secondarySystemBackground),
                userBubbleBG: nil,
                onDarkText: nil)

        case .pseudo, .material:
            return ThemeStyle(
                bubbleRadius: 20, inputRadius: 26, buttonRadius: 26,
                borderWidth: 0, bevel: false, shadow: true,
                mono: false, uppercase: false,
                accent: Color(red: 0.40, green: 0.24, blue: 0.85),
                bubbleBG: Color(.secondarySystemBackground),
                userBubbleBG: Color(red: 0.40, green: 0.24, blue: 0.85),
                onDarkText: nil)
        }
    }
}

struct ThemeStyle {
    var bubbleRadius: CGFloat
    var inputRadius: CGFloat
    var buttonRadius: CGFloat
    var borderWidth: CGFloat
    /// Windows 风格的外凸立体边
    var bevel: Bool
    var shadow: Bool
    /// 等宽字体（终端风）
    var mono: Bool
    var uppercase: Bool

    var accent: Color
    var bubbleBG: Color
    /// nil 表示用 accent 做用户气泡底色
    var userBubbleBG: Color?
    /// 非 nil 时强制正文用这个颜色（终端风）
    var onDarkText: Color?

    var userBG: Color { userBubbleBG ?? accent }

    /// 气泡背景是不是深色
    var bubbleIsDark: Bool { onDarkText != nil || userBubbleBG != nil && false }
}

/// 主题管理器
@MainActor
final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()

    @Published var theme: AppTheme = .standard {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "pref.theme") }
    }

    var style: ThemeStyle { theme.style }

    init() {
        if let raw = UserDefaults.standard.string(forKey: "pref.theme"),
           let t = AppTheme(rawValue: raw) {
            theme = t
        }
    }
}

// MARK: - 主题化容器

/// 按当前主题画一个块：圆角 / 直角 / 立体边 / 阴影
struct ThemedBox<Content: View>: View {
    var radius: CGFloat
    var fill: Color
    var border: Color = .secondary
    @ViewBuilder var content: Content

    @EnvironmentObject private var theme: ThemeStore

    var body: some View {
        let s = theme.style
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(fill)
            )
            .overlay {
                if s.bevel {
                    // Windows 风：右上暗、左下亮
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.75), lineWidth: 1)
                        .offset(x: -0.5, y: -0.5)
                        .mask(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                        )
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.45), lineWidth: 1)
                        .offset(x: 0.5, y: 0.5)
                } else if s.borderWidth > 0 {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(border.opacity(0.35),
                                      lineWidth: s.borderWidth)
                }
            }
            .shadow(color: s.shadow ? .black.opacity(0.18) : .clear,
                    radius: s.shadow ? 8 : 0, x: 0, y: s.shadow ? 3 : 0)
    }
}
