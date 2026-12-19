import SwiftUI

/// Windows 桌面（95 / XP）：左侧图标 + 底部任务栏 + 可拖动/缩放的多窗口。
/// 每个窗口独立大小 / 位置 / 字体；窗口始终限制在任务栏之上、安全区内。
@MainActor
struct WinDesktop: View {
    let xp: Bool
    @EnvironmentObject private var st: AppState
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var wins: [DesktopWindow] = []
    @State private var now = Date()
    @State private var iconOffsets: [String: CGSize] = [:]
    @State private var dragIcon: String?
    @State private var dragIconBase: CGSize?
    @State private var dragIconStart: CGPoint?

    private struct WinApp: Identifiable {
        var id: String { name }
        let name: String
        let sf: String
        let img: String?
        let kind: AppWindow.Kind
        let real: Bool
    }

    private let apps: [WinApp] = [
        WinApp(name: "Lumo", sf: "bubble.left.and.bubble.right.fill", img: "lumo", kind: .chat, real: true),
        WinApp(name: "设置", sf: "gearshape.fill", img: "settings", kind: .settings, real: true),
        WinApp(name: "引擎", sf: "cpu.fill", img: "engine", kind: .engine, real: true),
        WinApp(name: "Python", sf: "chevron.left.forwardslash.chevron.right", img: "python", kind: .python, real: true),
        WinApp(name: "插件", sf: "puzzlepiece.extension.fill", img: "todo", kind: .plugins, real: true),
        WinApp(name: "终端", sf: "terminal.fill", img: "terminal", kind: .decor, real: false),
        WinApp(name: "访达", sf: "folder.fill", img: "finder", kind: .decor, real: false),
        WinApp(name: "日历", sf: "calendar", img: "calendar", kind: .decor, real: false),
        WinApp(name: "照片", sf: "photo.fill", img: "photos", kind: .decor, real: false),
        WinApp(name: "计算器", sf: "plus.forwardslash.minus", img: "calc", kind: .decor, real: false)
    ]

    private var winStyle: DesktopWindowStyle { xp ? .winxp : .win95 }
    private var theme: AppTheme { xp ? .winxp : .win95 }

    var body: some View {
        GeometryReader { geo in
            let portrait = DesktopLayoutMode.portrait(verticalSizeClass)
            let m = DesktopMetrics(w: geo.size.width, h: geo.size.height, portrait: portrait)
            let side = iconSide(m)
            // 竖屏有窗口时图标栏让位，窗口铺满任务栏以上的安全区
            let railVisible = wins.desktopRailVisible(portrait: portrait)
            let railW = railVisible ? (side + m.s(26)) * 2 + m.s(10) : 0
            let inset = m.s(4)
            let work = CGRect(x: railW + inset,
                              y: inset,
                              width: max(180, geo.size.width - railW - inset * 2),
                              height: max(120, geo.size.height - m.taskbarH - m.s(10)))
            let iconBounds = CGRect(x: m.s(6) + side / 2,
                                    y: m.s(6) + side / 2,
                                    width: max(20, geo.size.width - m.s(12) - side),
                                    height: max(20, geo.size.height - m.taskbarH - m.s(14) - side))

            ZStack(alignment: .topLeading) {
                if railVisible {
                    // 竖屏没有窗口时图标栏居中当主屏，横屏保持左上角
                    iconGrid(m: m, side: side, bounds: iconBounds, centered: portrait)
                }

                ForEach(wins) { w in
                    DesktopWindowFrame(
                        window: w,
                        style: winStyle,
                        title: titleOf(w),
                        m: m,
                        workArea: work,
                        active: wins.desktopIsActive(w.id),
                        cascade: wins.firstIndex(where: { $0.id == w.id }) ?? 0,
                        onFocus: { wins.desktopFocus(w.id) },
                        onClose: { withAnimation(DesktopMotion.window(reduceMotion)) { wins.desktopClose(w.id) } },
                        onMove: { c in wins.desktopMove(w.id, to: c) },
                        onResize: { sz, c in wins.desktopResize(w.id, to: sz, center: c) },
                        onZoom: { wins.desktopZoom(w.id) },
                        onFont: { s in wins.desktopFont(w.id, scale: s) }
                    ) {
                        appContent(w)
                    }
                    .zIndex(wins.desktopZIndex(w.id) + 1)
                    .desktopWindowSlot(active: wins.desktopIsActive(w.id), portrait: portrait)
                    .transition(DesktopMotion.windowTransition(
                        reduceMotion, insertion: .scale(scale: 0.94).combined(with: .opacity)))
                }

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    taskbar(m: m, width: geo.size.width)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
                .zIndex(600)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .coordinateSpace(name: "desktop")
            .animation(DesktopMotion.layout(reduceMotion), value: portrait)
            .animation(DesktopMotion.window(reduceMotion), value: wins.last?.id)
        }
        .background { wallpaper.ignoresSafeArea() }
        .onReceive(Timer.publish(every: 20, on: .main, in: .common).autoconnect()) { _ in
            now = Date()
        }
    }

    // MARK: 背景

    private var wallpaper: some View {
        GeometryReader { g in
            ZStack {
                if xp {
                    LinearGradient(colors: [Color(red: 0.30, green: 0.55, blue: 0.95),
                                            Color(red: 0.62, green: 0.80, blue: 0.98)],
                                   startPoint: .top, endPoint: .bottom)
                    Ellipse()
                        .fill(LinearGradient(colors: [Color(red: 0.35, green: 0.70, blue: 0.25),
                                                      Color(red: 0.15, green: 0.50, blue: 0.15)],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(width: g.size.width * 1.6, height: g.size.height * 0.95)
                        .position(x: g.size.width / 2, y: g.size.height * 0.98)
                } else {
                    Color(red: 0.0, green: 0.50, blue: 0.50)   // 95 经典 teal
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }

    // MARK: 图标

    private func iconSide(_ m: DesktopMetrics) -> CGFloat {
        let avail = max(120, m.h - m.taskbarH - m.s(16))
        let rows = Int((Double(apps.count) / 2.0).rounded(.up))
        return m.iconFit(height: avail, rows: max(rows, 1))
    }

    private func iconGrid(m: DesktopMetrics, side: CGFloat, bounds: CGRect, centered: Bool = false) -> some View {
        let cell = side + m.s(26)
        let columns = [GridItem(.fixed(cell), spacing: m.s(2)),
                       GridItem(.fixed(cell), spacing: m.s(2))]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: m.s(4)) {
            ForEach(apps) { a in
                Button {
                    withAnimation(DesktopMotion.window(reduceMotion)) {
                        open(a)
                    }
                } label: {
                    iconCell(a, m: m, side: side)
                }
                .buttonStyle(.plain)
                .offset(iconOffsets[a.name] ?? .zero)
                .highPriorityGesture(iconDrag(a.name, bounds: bounds))
                .zIndex(dragIcon == a.name ? 2 : 0)
            }
        }
        .frame(width: cell * 2 + m.s(2), alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: centered ? .top : .topLeading)
        .padding(.top, m.s(6))
        .padding(.leading, centered ? 0 : m.s(6))
    }

    private func iconCell(_ a: WinApp, m: DesktopMetrics, side: CGFloat) -> some View {
        VStack(spacing: 3) {
            if let img = a.img, let ui = loadIcon(img) {
                Image(uiImage: ui).resizable().scaledToFit()
                    .frame(width: side, height: side)
            } else {
                Image(systemName: a.sf)
                    .font(.system(size: side * 0.45))
                    .foregroundStyle(.white)
                    .frame(width: side, height: side)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
            }
            Text(a.name)
                .font(ThemeFonts.font(theme, size: max(8, m.tinyFont)))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.85), radius: 2)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(width: side + m.s(22))
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func loadIcon(_ name: String) -> UIImage? {
        let pfx = xp ? "winxp_" : "win95_"
        let cands = [pfx + name, name]
        for c in cands {
            if let p = Bundle.main.path(forResource: c, ofType: "png", inDirectory: "icons") {
                return UIImage(contentsOfFile: p)
            }
        }
        return nil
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

    // MARK: 任务栏

    private func taskbar(m: DesktopMetrics, width: CGFloat) -> some View {
        HStack(spacing: m.s(5)) {
            // 开始
            HStack(spacing: 4) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: max(9, m.smallFont)))
                Text("开始")
                    .font(ThemeFonts.font(theme, size: m.smallFont, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(xp ? Color.white : Color.black)
            .padding(.horizontal, m.s(8))
            .frame(height: max(22, m.taskbarH - m.s(8)))
            .background(startBG, in: RoundedRectangle(cornerRadius: xp ? 6 : 0, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: xp ? 6 : 0, style: .continuous)
                    .stroke(xp ? Color.white.opacity(0.55) : Color.white, lineWidth: 1)
            }

            // 任务按钮（横向可滚动，窗口多了不会把退出按钮挤掉）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: m.s(3)) {
                    ForEach(wins) { w in
                        taskButton(w, m: m)
                    }
                }
                .padding(.vertical, 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                DesktopExit.leave()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: max(9, m.smallFont)))
                    Text("退出桌面")
                        .font(ThemeFonts.font(theme, size: max(9, m.smallFont), weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(xp ? Color.white : Color.black)
                .padding(.horizontal, m.s(6))
                .frame(height: max(22, m.taskbarH - m.s(10)))
                .background(xp ? Color.white.opacity(0.24) : Color(white: 0.87),
                            in: RoundedRectangle(cornerRadius: xp ? 4 : 0, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: xp ? 4 : 0, style: .continuous)
                        .stroke(Color.white.opacity(0.45), lineWidth: 0.6)
                }
            }
            .buttonStyle(.plain)

            Text(now, format: .dateTime.hour().minute())
                .font(ThemeFonts.font(theme, size: max(9, m.smallFont), weight: .medium))
                .foregroundStyle(xp ? Color.white : Color.black)
                .lineLimit(1)
                .padding(.horizontal, m.s(5))
        }
        .padding(.horizontal, m.s(5))
        .frame(width: width, height: m.taskbarH)
        .background(taskbarBG)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.35)).frame(height: 1)
        }
    }

    private func taskButton(_ w: DesktopWindow, m: DesktopMetrics) -> some View {
        let active = wins.desktopIsActive(w.id)
        let r: CGFloat = xp ? 4 : 0
        return Button {
            withAnimation(DesktopMotion.window(reduceMotion)) { wins.desktopFocus(w.id) }
        } label: {
            Text(titleOf(w))
                .font(ThemeFonts.font(theme, size: max(9, m.tinyFont), weight: active ? .bold : .regular))
                .foregroundStyle(xp ? Color.white : Color.black)
                .lineLimit(1)
                .padding(.horizontal, m.s(7))
                .frame(maxWidth: max(64, m.s(84)), minHeight: max(20, m.taskbarH - m.s(10)) - 2, alignment: .leading)
                .background(fillColor(active: active),
                            in: RoundedRectangle(cornerRadius: r, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: r, style: .continuous)
                        .stroke(Color.white.opacity(0.35), lineWidth: 0.6)
                }
        }
        .buttonStyle(.plain)
    }

    private var startBG: AnyShapeStyle {
        if xp {
            return AnyShapeStyle(LinearGradient(colors: [Color(red: 0.45, green: 0.80, blue: 0.35),
                                                          Color(red: 0.25, green: 0.65, blue: 0.20)],
                                                startPoint: .top, endPoint: .bottom))
        }
        return AnyShapeStyle(Color(white: 0.80))
    }

    private var taskbarBG: AnyShapeStyle {
        if xp {
            return AnyShapeStyle(LinearGradient(colors: [Color(red: 0.16, green: 0.40, blue: 0.85),
                                                          Color(red: 0.08, green: 0.25, blue: 0.65)],
                                                startPoint: .top, endPoint: .bottom))
        }
        return AnyShapeStyle(Color(white: 0.78))
    }

    private func fillColor(active: Bool) -> Color {
        if xp { return Color.white.opacity(active ? 0.42 : 0.22) }
        return Color(white: active ? 0.88 : 0.78)
    }

    // MARK: 窗口

    private func open(_ a: WinApp) {
        wins.desktopOpen(a.real ? a.kind : .decor, decor: a.real ? "" : a.name)
    }

    private func titleOf(_ w: DesktopWindow) -> String {
        switch w.kind {
        case .chat: return st.conversations.first { $0.id == st.currentID }?.title ?? "对话"
        case .engine: return "本机引擎"
        case .settings: return "设置"
        case .python: return "Python"
        case .plugins: return "插件"
        case .market: return "DSH 市场"
        case .decor: return w.decor.isEmpty ? "应用" : w.decor
        }
    }

    @ViewBuilder
    private func appContent(_ w: DesktopWindow) -> some View {
        switch w.kind {
        case .chat: NavigationStack { ChatView() }
        case .engine: NavigationStack { EngineView() }
        case .python: NavigationStack { PythonREPLView() }
        case .settings: NavigationStack { SettingsHubView() }
        case .plugins: NavigationStack { PluginHubView() }
        case .market: NavigationStack { DSHMarketView() }
        case .decor: DecorAppHost(name: w.decor)
        }
    }
}
