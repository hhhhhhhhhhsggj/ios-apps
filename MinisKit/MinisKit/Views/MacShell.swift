import SwiftUI

/// macOS 桌面：菜单栏 + 壁纸 + 右侧桌面图标 + 多窗口 + Dock + 会话侧栏。
/// 菜单栏 / Dock 不会盖住图标；窗口限制在菜单栏与 Dock 之间，每扇窗独立大小 / 位置 / 字体。
@MainActor
struct MacShell: View {
    @EnvironmentObject private var st: AppState
    /// 竖屏单栏（窗口铺满工作区）/ 横屏多窗口，只由 size class 决定，不强制旋转
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSidebar = true
    @State private var wins: [DesktopWindow] = []
    @State private var now = Date()
    @State private var iconOffsets: [String: CGSize] = [:]
    @State private var dragIcon: String?
    @State private var dragIconBase: CGSize?
    @State private var dragIconStart: CGPoint?

    private struct MacApp: Identifiable {
        var id: String { name }
        let name: String
        let img: String
        let kind: AppWindow.Kind
        let decor: String
        let real: Bool
    }

    /// 桌面真应用（点开对应窗口）
    private let realApps: [MacApp] = [
        MacApp(name: "Lumo", img: "chat", kind: .chat, decor: "", real: true),
        MacApp(name: "设置", img: "settings", kind: .settings, decor: "", real: true),
        MacApp(name: "引擎", img: "monitor", kind: .engine, decor: "", real: true),
        MacApp(name: "Python", img: "terminal", kind: .python, decor: "", real: true),
        MacApp(name: "插件", img: "todo", kind: .plugins, decor: "", real: true),
        MacApp(name: "市场", img: "settings", kind: .market, decor: "", real: true)
    ]

    private let decorApps: [MacApp] = [
        MacApp(name: "访达", img: "finder", kind: .decor, decor: "访达", real: false),
        MacApp(name: "邮件", img: "mail", kind: .decor, decor: "邮件", real: false),
        MacApp(name: "日历", img: "calendar", kind: .decor, decor: "日历", real: false),
        MacApp(name: "照片", img: "photos", kind: .decor, decor: "照片", real: false),
        MacApp(name: "终端", img: "terminal", kind: .decor, decor: "终端", real: false),
        MacApp(name: "计算器", img: "calc", kind: .decor, decor: "计算器", real: false)
    ]

    private let railCols = 3

    var body: some View {
        GeometryReader { geo in
            let portrait = DesktopLayoutMode.portrait(verticalSizeClass)
            let m = DesktopMetrics(w: geo.size.width, h: geo.size.height, portrait: portrait)
            let size = geo.size
            // 竖屏单栏：侧栏不占位（会话列表仍可从聊天页的会话入口打开），图标栏在有窗口时让位给最大化窗口
            let sidebarOpen = showSidebar && !portrait
            let sideW = sidebarOpen ? min(max(150, m.s(200)), size.width * 0.34) : 0
            let railVisible = wins.desktopRailVisible(portrait: portrait)
            let railW = railVisible ? iconRailWidth(m) : 0
            let dockClear = m.dockH + m.s(12)
            let topY = m.menuH + m.s(4)
            let work = CGRect(x: sideW + m.s(4),
                              y: topY,
                              width: max(180, size.width - sideW - railW - m.s(10)),
                              height: max(120, size.height - topY - dockClear))

            ZStack(alignment: .topLeading) {
                // 桌面图标（右上，避开菜单栏与 Dock；竖屏没有窗口时居中当主屏）
                if railVisible {
                    iconRail(m: m, size: size, centered: portrait)
                }

                // 窗口
                ForEach(wins) { w in
                    DesktopWindowFrame(
                        window: w,
                        style: .mac,
                        title: titleOf(w),
                        m: m,
                        workArea: work,
                        active: wins.desktopIsActive(w.id),
                        cascade: wins.firstIndex(where: { $0.id == w.id }) ?? 0,
                        onFocus: { wins.desktopFocus(w.id) },
                        onClose: { withAnimation(DesktopMotion.window(reduceMotion)) { wins.desktopClose(w.id) } },
                        onMove: { c in wins.desktopMove(w.id, to: c) },
                        onResize: { sz, c in wins.desktopResize(w.id, to: sz, center: c) },
                        onZoom: { withAnimation(DesktopMotion.window(reduceMotion)) { wins.desktopZoom(w.id) } },
                        onFont: { s in wins.desktopFont(w.id, scale: s) }
                    ) {
                        appContent(w)
                    }
                    .zIndex(wins.desktopZIndex(w.id) + 1)
                    .desktopWindowSlot(active: wins.desktopIsActive(w.id), portrait: portrait)
                    .transition(DesktopMotion.windowTransition(
                        reduceMotion,
                        insertion: .scale(scale: 0.92).combined(with: .opacity),
                        removal: .scale(scale: 0.94).combined(with: .opacity)))
                }

                // 菜单栏 + Dock（永远在窗口之上）
                VStack(spacing: 0) {
                    menuBar(m: m, width: size.width)
                    Spacer(minLength: 0)
                    dockBar(m: m)
                }
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(true)
                .zIndex(500)

                // 会话侧栏 + 开关（横屏专属；竖屏单栏时不占空间）
                if sidebarOpen {
                    sidebar(m: m, size: size)
                        .zIndex(900)
                }
                if !portrait {
                    sidebarToggle(m: m)
                        .zIndex(950)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .coordinateSpace(name: "desktop")
            // 横竖切换：窗口 / 图标栏 / 栏位平滑过渡；减弱动态时退化为短淡化
            .animation(DesktopMotion.layout(reduceMotion), value: portrait)
            .animation(DesktopMotion.window(reduceMotion), value: wins.last?.id)
        }
        .background { wallpaper.ignoresSafeArea() }
        .onReceive(Timer.publish(every: 20, on: .main, in: .common).autoconnect()) { _ in
            now = Date()
        }
    }

    // MARK: 壁纸

    private var wallpaper: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.09, green: 0.14, blue: 0.28),
                         Color(red: 0.22, green: 0.30, blue: 0.55),
                         Color(red: 0.45, green: 0.36, blue: 0.62)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(Color.white.opacity(0.07))
                .frame(width: 500)
                .blur(radius: 90)
                .offset(x: -160, y: -140)
            Circle()
                .fill(Color.cyan.opacity(0.06))
                .frame(width: 420)
                .blur(radius: 80)
                .offset(x: 200, y: 180)
        }
    }

    // MARK: 菜单栏

    private func menuBar(m: DesktopMetrics, width: CGFloat) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: max(6, m.s(12))) {
                HStack(spacing: max(3, m.s(6))) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 11, height: 11)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 11, height: 11)
                    Circle().fill(Color(red: 0.16, green: 0.80, blue: 0.25)).frame(width: 11, height: 11)
                }
                .padding(.trailing, 2)

                Text("Lumo")
                    .font(ThemeFonts.font(.macos, size: m.titleFont, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if width >= 620 {
                    HStack(spacing: max(6, m.s(11))) {
                        ForEach(["文件", "编辑", "查看", "窗口", "帮助"], id: \.self) { t in
                            Text(t)
                                .font(ThemeFonts.font(.macos, size: m.smallFont))
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(1)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: max(5, m.s(10))) {
                Button {
                    DesktopExit.leave()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                            .font(.system(size: max(10, m.smallFont), weight: .semibold))
                        Text("退出桌面")
                            .font(ThemeFonts.font(.macos, size: max(10, m.smallFont), weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, m.s(8))
                    .frame(height: max(22, m.menuH - m.s(10)))
                    .background(Color.white.opacity(0.20), in: Capsule())
                    .overlay {
                        Capsule().stroke(Color.white.opacity(0.30), lineWidth: 0.5)
                    }
                }
                .buttonStyle(.plain)

                if width >= 560 {
                    Image(systemName: "wifi")
                        .font(.system(size: max(10, m.smallFont)))
                    Image(systemName: "battery.75")
                        .font(.system(size: max(10, m.smallFont)))
                }
                Text(now, format: .dateTime.hour().minute())
                    .font(ThemeFonts.font(.macos, size: m.smallFont, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, max(8, m.s(12)))
        .frame(width: width, height: m.menuH)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color.black.opacity(0.32)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.5)
        }
    }

    // MARK: 桌面图标

    private func iconCellWidth(_ side: CGFloat, _ m: DesktopMetrics) -> CGFloat {
        side + m.s(14)
    }

    private func iconSide(_ m: DesktopMetrics) -> CGFloat {
        let avail = max(120, m.h - m.menuH - m.dockH - m.s(18))
        let rows = Int((Double(realApps.count + decorApps.count) / Double(railCols)).rounded(.up))
        return m.iconFit(height: avail, rows: max(rows, 1))
    }

    private func iconRailWidth(_ m: DesktopMetrics) -> CGFloat {
        let cell = iconCellWidth(iconSide(m), m)
        return cell * CGFloat(railCols) + m.s(8) + m.s(10)
    }

    private func iconRail(m: DesktopMetrics, size: CGSize, centered: Bool = false) -> some View {
        let side = iconSide(m)
        let cell = iconCellWidth(side, m)
        let columns = Array(repeating: GridItem(.fixed(cell), spacing: m.s(2)), count: railCols)
        let railW = iconRailWidth(m)
        // 图标中心允许到达的区域（按图标半径内缩，禁止拖到菜单栏 / Dock / 屏幕外）
        let bounds = CGRect(x: m.s(8) + side / 2,
                            y: m.menuH + m.s(8) + side / 2,
                            width: max(20, size.width - m.s(16) - side),
                            height: max(20, size.height - m.menuH - m.dockH - m.s(22) - side))

        return VStack(alignment: .trailing, spacing: m.s(4)) {
            LazyVGrid(columns: columns, spacing: m.s(4)) {
                ForEach(realApps) { a in
                    iconButton(a, side: side, m: m, bounds: bounds)
                }
            }
            Rectangle()
                .fill(Color.white.opacity(0.22))
                .frame(width: railW - m.s(14), height: 0.5)
            LazyVGrid(columns: columns, spacing: m.s(4)) {
                ForEach(decorApps) { a in
                    iconButton(a, side: side, m: m, bounds: bounds)
                }
            }
        }
        .frame(width: railW, alignment: .trailing)
        .padding(.top, m.menuH + m.s(8))
        .padding(.trailing, centered ? 0 : m.s(6))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: centered ? .top : .topTrailing)
    }

    private func iconButton(_ a: MacApp, side: CGFloat, m: DesktopMetrics, bounds: CGRect) -> some View {
        let cell = iconCellWidth(side, m)
        return Button {
            withAnimation(DesktopMotion.window(reduceMotion)) {
                wins.desktopOpen(a.kind, decor: a.decor)
            }
        } label: {
            VStack(spacing: 2) {
                iconImg(a.img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
                Text(a.name)
                    .font(ThemeFonts.font(.macos, size: max(8, m.tinyFont)))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.8), radius: 2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(width: cell - m.s(4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(iconOffsets[a.name] ?? .zero)
        .highPriorityGesture(iconDrag(a.name, bounds: bounds))
        .zIndex(dragIcon == a.name ? 3 : 0)
    }

    private func iconDrag(_ name: String, bounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: CoordinateSpace.named("desktop"))
            .onChanged { v in
                if dragIcon != name {
                    dragIcon = name
                    dragIconBase = iconOffsets[name] ?? .zero
                    dragIconStart = v.startLocation
                }
                let base = dragIconBase ?? .zero
                let start = dragIconStart ?? v.startLocation
                iconOffsets[name] = desktopIconOffset(base: base,
                                                      start: start,
                                                      location: v.location,
                                                      bounds: bounds)
            }
            .onEnded { _ in
                dragIcon = nil
                dragIconBase = nil
                dragIconStart = nil
            }
    }

    private func iconImg(_ name: String) -> Image {
        if let p = Bundle.main.path(forResource: name, ofType: "png", inDirectory: "icons"),
           let ui = UIImage(contentsOfFile: p) {
            return Image(uiImage: ui)
        }
        return Image(systemName: "app.fill")
    }

    // MARK: Dock

    private func dockBar(m: DesktopMetrics) -> some View {
        let dockSize = max(28, min(m.dock, 44))
        return HStack(spacing: max(6, m.gap)) {
            dockIcon("对话", "chat", dockSize: dockSize)
            dockIcon("引擎", "monitor", dockSize: dockSize)
            dockIcon("Python", "terminal", dockSize: dockSize)
            dockIcon("插件", "todo", dockSize: dockSize)
            dockIcon("设置", "settings", dockSize: dockSize)
        }
        .padding(.horizontal, m.s(12))
        .padding(.vertical, m.s(6))
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: m.s(16), style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: m.s(16), style: .continuous).fill(Color.black.opacity(0.22))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: m.s(16), style: .continuous)
                .stroke(Color.white.opacity(0.22), lineWidth: 0.5)
        }
        .padding(.bottom, max(4, m.s(8)))
        .frame(maxWidth: .infinity)
    }

    private func dockIcon(_ title: String, _ img: String, dockSize: CGFloat) -> some View {
        Button {
            withAnimation(DesktopMotion.window(reduceMotion)) {
                wins.desktopOpen(kindForDock(img), decor: "")
            }
        } label: {
            iconImg(img)
                .resizable()
                .scaledToFit()
                .frame(width: dockSize, height: dockSize)
                .clipShape(RoundedRectangle(cornerRadius: dockSize * 0.24, style: .continuous))
                .overlay(alignment: .bottom) {
                    if dockHas(img) {
                        Circle().fill(Color.white).frame(width: 4, height: 4)
                            .offset(y: 5)
                    }
                }
                .frame(minWidth: dockSize + 2, minHeight: dockSize + 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func kindForDock(_ img: String) -> AppWindow.Kind {
        switch img {
        case "chat": return .chat
        case "monitor": return .engine
        case "terminal": return .python
        case "todo": return .plugins
        default: return .settings
        }
    }

    private func dockHas(_ img: String) -> Bool {
        let kind = kindForDock(img)
        return wins.contains { $0.kind == kind }
    }

    // MARK: 侧栏

    private func sidebar(m: DesktopMetrics, size: CGSize) -> some View {
        let w = min(max(150, m.s(200)), size.width * 0.34)
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Text("Lumo")
                        .font(ThemeFonts.font(.macos, size: m.titleFont, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer(minLength: 4)
                    Button {
                        st.newConversation()
                        wins.desktopOpen(.chat)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: max(12, m.smallFont), weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, m.s(10))
                .padding(.top, m.s(8))
                .padding(.bottom, m.s(6))

                Rectangle().fill(Color.white.opacity(0.15)).frame(height: 0.5)

                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(st.conversations.prefix(50)) { c in
                            Button {
                                st.switchTo(c.id)
                                wins.desktopOpen(.chat)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: c.isPinned ? "pin.fill" : "bubble.left")
                                        .font(.system(size: max(9, m.tinyFont)))
                                        .foregroundStyle(c.isPinned ? Color.yellow : Color.white.opacity(0.6))
                                        .frame(width: 14)
                                    Text(c.title)
                                        .font(ThemeFonts.font(.macos, size: max(10, m.smallFont)))
                                        .lineLimit(1)
                                        .foregroundStyle(.white)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, m.s(8))
                                .padding(.vertical, m.s(6))
                                .background(
                                    c.id == st.currentID
                                    ? Color.white.opacity(0.18)
                                    : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.top, 5)
                    .padding(.bottom, m.s(12))
                }
            }
            .frame(width: w)
            .frame(height: size.height)
            .background(.ultraThinMaterial)
            .background(Color.black.opacity(0.35))
            .environment(\.colorScheme, .dark)

            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height, alignment: .leading)
    }

    private func sidebarToggle(m: DesktopMetrics) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button {
                    withAnimation(DesktopMotion.window(reduceMotion)) { showSidebar.toggle() }
                } label: {
                    Image(systemName: showSidebar
                          ? "chevron.left.circle.fill" : "chevron.right.circle.fill")
                        .font(.system(size: max(20, m.s(22))))
                        .foregroundStyle(.white.opacity(0.92))
                        .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, m.s(6))
                Spacer(minLength: 0)
            }
            .padding(.bottom, m.dockH + m.s(8))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    // MARK: 窗口内容

    private func titleOf(_ w: DesktopWindow) -> String {
        switch w.kind {
        case .chat:     return st.conversations.first { $0.id == st.currentID }?.title ?? "对话"
        case .engine:   return "本机引擎"
        case .settings: return "设置"
        case .python:   return "Python"
        case .plugins:  return "插件"
        case .market:   return "DSH 市场"
        case .decor:    return w.decor.isEmpty ? "应用" : w.decor
        }
    }

    @ViewBuilder
    private func appContent(_ w: DesktopWindow) -> some View {
        switch w.kind {
        case .chat:     NavigationStack { ChatView() }
        case .engine:   NavigationStack { EngineView() }
        case .settings: NavigationStack { SettingsHubView() }
        case .python:   NavigationStack { PythonREPLView() }
        case .plugins:  NavigationStack { PluginHubView() }
        case .market:   NavigationStack { DSHMarketView() }
        case .decor:    DecorAppHost(name: w.decor)
        }
    }
}

enum AppWindow {
    enum Kind { case chat, engine, settings, python, plugins, market, decor }
}

@MainActor
final class ShellState: ObservableObject {
    static let shared = ShellState()
    @Published var showSettings = false
}
