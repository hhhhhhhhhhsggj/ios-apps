import SwiftUI

// MARK: - 常用页面共用组件
//
// 工作区、控制台、任务、设置这些常用页面共用这一套小部件，
// 视觉规则全部来自 Views/LumoUI.swift：蓝紫克制、深浅色双值、跟随动态字体。
// 只放「结构件」，不放业务逻辑。
// 清晰流畅模式（pref.crisp，默认 true）下：卡片去毛玻璃 / 去阴影、按钮去高光与投影，
// 设置页由 LumoCrispCard 提供显眼的总开关；关掉即恢复原光感画质。

// MARK: - 搜索框

/// 胶囊搜索框：渐变描边 + 清除按钮，和工具箱保持一致
struct LumoSearchField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    /// 清晰流畅模式：浅色也不再用毛玻璃
    @AppStorage("pref.crisp") private var crisp = true

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { onSubmit?() }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background {
            Capsule().fill(scheme == .dark
                           ? AnyShapeStyle(Color.white.opacity(0.07))
                           : (crisp ? AnyShapeStyle(Color.black.opacity(0.045))
                                    : AnyShapeStyle(Material.ultraThinMaterial)))
        }
        .overlay {
            Capsule().strokeBorder(LinearGradient(
                colors: [LumoTheme.blue.opacity(0.28), LumoTheme.violet.opacity(0.22)],
                startPoint: .leading, endPoint: .trailing), lineWidth: 0.8)
        }
    }
}

// MARK: - 分段条

/// 胶囊分段条：选中项实心蓝紫渐变，未选中项透明，用在页面顶部切页签
struct LumoSegmentBar: View {
    let items: [String]
    @Binding var selection: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("pref.crisp") private var crisp = true

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items.indices, id: \.self) { i in
                let on = (i == selection)
                Button {
                    guard i != selection else { return }
                    if !crisp, LumoMotion.allowed(reduceMotion) {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            selection = i
                        }
                    } else {
                        selection = i
                    }
                } label: {
                    Text(items[i])
                        .font(.footnote.weight(on ? .semibold : .regular))
                        .foregroundStyle(on ? Color.white : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if on {
                                Capsule().fill(LumoTheme.solidGradient)
                                    .lumoShadow(LumoTheme.violet.opacity(0.30),
                                                radius: 6, y: 3, enabled: !crisp)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(items[i])
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : [.isButton])
            }
        }
        .padding(4)
        .background {
            Capsule().fill(scheme == .dark
                           ? Color.white.opacity(0.07)
                           : Color.black.opacity(0.045))
        }
        .overlay {
            Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.6)
        }
    }
}

// MARK: - 空状态

/// 统一空状态：渐变图标 + 标题 + 说明 + 可选操作
struct LumoEmptyState<Actions: View>: View {
    let icon: String
    let title: String
    let message: String
    let tint: [Color]
    let actions: Actions

    init(icon: String, title: String, message: String,
         tint: [Color] = [LumoTheme.blue, LumoTheme.violet],
         @ViewBuilder actions: () -> Actions) {
        self.icon = icon
        self.title = title
        self.message = message
        self.tint = tint
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 10) {
            LumoIconTile(symbol: icon, gradient: tint, size: 46)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            actions
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 26)
        .lumoCard(radius: 22, tint: tint.first ?? LumoTheme.blue, elevated: false)
    }
}

extension LumoEmptyState where Actions == EmptyView {
    init(icon: String, title: String, message: String,
         tint: [Color] = [LumoTheme.blue, LumoTheme.violet]) {
        self.init(icon: icon, title: title, message: message, tint: tint) {
            EmptyView()
        }
    }
}

// MARK: - 主按钮

/// 实心蓝紫渐变胶囊按钮：页面里的唯一主操作
struct LumoGradientButton: View {
    let title: String
    var icon: String = "plus"
    var enabled: Bool = true
    let action: () -> Void
    @AppStorage("pref.crisp") private var crisp = true

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background {
                ZStack {
                    Capsule().fill(LumoTheme.solidGradient)
                    if !crisp { LumoTheme.sheen.clipShape(Capsule()) }
                }
                .opacity(enabled ? 1 : 0.45)
            }
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6)
            }
            .lumoShadow(LumoTheme.violet.opacity(0.28), radius: 8, y: 4,
                        enabled: enabled && !crisp)
        }
        .buttonStyle(LumoPressStyle(scale: 0.98))
        .disabled(!enabled)
        .accessibilityLabel(title)
    }
}

// MARK: - 清晰流畅模式开关

/// 设置页顶部的画质开关卡片：默认开启清晰流畅（减少毛玻璃 / 模糊 / 阴影 / 循环动画），
/// 关掉即刻回到原来的光感画质。直接读写 `pref.crisp`，与 LumoUI 里各组件同一个 key。
struct LumoCrispCard: View {
    @AppStorage("pref.crisp") private var crisp = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                LumoIconTile(symbol: crisp ? "bolt.fill" : "sparkles",
                             gradient: crisp
                                ? [LumoTheme.cyan, LumoTheme.blue]
                                : [LumoTheme.violet, Color(red: 0.83, green: 0.36, blue: 0.93)],
                             size: 36)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("清晰流畅模式")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        LumoPill(text: crisp ? "默认 · 已开启" : "原画质",
                                 icon: crisp ? "checkmark.circle.fill" : "wand.and.stars",
                                 tint: crisp ? Color(red: 0.18, green: 0.72, blue: 0.48) : LumoTheme.violet)
                    }
                    Text(crisp
                         ? "已减少毛玻璃、模糊光斑、阴影与循环动画，更省电、滚动更跟手。关掉可回到原来的光感画质。"
                         : "正在用原来的光感画质（毛玻璃 / 柔光 / 阴影 / 动效）。卡顿或发热时可打开清晰流畅。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 6)

                Toggle("", isOn: $crisp)
                    .labelsHidden()
                    .tint(LumoTheme.blue)
                    .accessibilityLabel("清晰流畅模式")
                    .accessibilityValue(crisp ? "开启" : "关闭")
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 13)

            LumoRowDivider(leading: 15)

            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                Text("全局即时生效：对话、设置、工作区等 iOS 原生界面；Win95 / XP / Linux / macOS 等桌面主题保留自己的风格。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
        }
        .lumoCard(radius: 22, tint: LumoTheme.violet)
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(LumoTheme.gradient, lineWidth: 1.0)
                .opacity(scheme == .dark ? 0.62 : 0.42)
        }
        .lumoAppear()
    }
}

// MARK: - 摘要卡

/// 页面顶部摘要卡：图标 + 标题/副标题 + 可选胶囊与尾部控件
struct LumoSummaryCard: View {
    let symbol: String
    var colors: [Color] = [LumoTheme.blue, LumoTheme.violet]
    let title: String
    let subtitle: String
    var pill: String? = nil
    var pillIcon: String? = nil
    var pillTint: Color = LumoTheme.violet
    var trailing: AnyView? = nil

    var body: some View {
        HStack(spacing: 12) {
            LumoIconTile(symbol: symbol, gradient: colors, size: 42)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if let pill {
                        LumoPill(text: pill, icon: pillIcon, tint: pillTint)
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 0)

            if let trailing { trailing }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 22, tint: colors.last ?? LumoTheme.violet)
    }
}

// MARK: - 分组行

/// 卡片内的行分隔线（和设置页一致）
struct LumoRowDivider: View {
    var leading: CGFloat = 15
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(scheme == .dark ? 0.09 : 0.065))
            .frame(height: 0.6)
            .padding(.leading, leading)
    }
}

/// 行尾的小号圆角操作按钮（预览 / 运行）
struct LumoRowAction: View {
    let symbol: String
    var filled: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(filled ? Color.white : LumoTheme.violet)
            .frame(width: 30, height: 30)
            .background {
                if filled {
                    Circle().fill(LumoTheme.solidGradient)
                } else {
                    Circle().fill(LumoTheme.violet.opacity(scheme == .dark ? 0.24 : 0.12))
                }
            }
            .contentShape(Circle())
    }
}
