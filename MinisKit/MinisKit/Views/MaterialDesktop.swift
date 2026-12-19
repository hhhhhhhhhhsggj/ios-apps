import SwiftUI

/// Material You 桌面：大标题 + 圆角卡片 + FAB；每个窗口独立大小 / 位置 / 字体。
@MainActor
struct MaterialDesktop: View {
    @EnvironmentObject private var st: AppState
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("dev.glass") private var glass = 0
    @State private var wins: [DesktopWindow] = []
    @State private var query = ""

    private struct MApp: Identifiable {
        var id: String { name }
        let name: String
        let sf: String
        let img: String?
        let color: Color
        let kind: AppWindow.Kind
        let real: Bool
    }

    private let apps: [MApp] = [
        MApp(name: "对话", sf: "bubble.left.and.bubble.right.fill", img: "chat", color: Color(red: 0.42, green: 0.36, blue: 0.90), kind: .chat, real: true),
        MApp(name: "设置", sf: "gearshape.fill", img: "settings", color: Color(red: 0.50, green: 0.50, blue: 0.56), kind: .settings, real: true),
        MApp(name: "引擎", sf: "cpu.fill", img: "monitor", color: Color(red: 0.10, green: 0.65, blue: 0.65), kind: .engine, real: true),
        MApp(name: "Python", sf: "chevron.left.forwardslash.chevron.right", img: nil, color: Color(red: 0.25, green: 0.70, blue: 0.40), kind: .python, real: true),
        MApp(name: "终端", sf: "terminal.fill", img: "terminal", color: Color(red: 0.16, green: 0.18, blue: 0.22), kind: .decor, real: false),
        MApp(name: "访达", sf: "folder.fill", img: "finder", color: Color(red: 0.22, green: 0.55, blue: 0.95), kind: .decor, real: false),
        MApp(name: "日历", sf: "calendar", img: "calendar", color: Color(red: 0.90, green: 0.30, blue: 0.28), kind: .decor, real: false),
        MApp(name: "照片", sf: "photo.fill", img: "photos", color: Color(red: 0.95, green: 0.60, blue: 0.20), kind: .decor, real: false)
    ]

    private var ink: Color {
        glass == 1 ? Color.white : Color(red: 0.18, green: 0.16, blue: 0.30)
    }

    private var inkDim: Color {
        glass == 1 ? Color.white.opacity(0.75) : Color(red: 0.38, green: 0.36, blue: 0.52)
    }

    var body: some View {
        GeometryReader { geo in
            // 竖屏单栏：保留主题和已打开的窗口，前台窗口铺满；顶部细条常驻「退出桌面」入口
            let portrait = DesktopLayoutMode.portrait(verticalSizeClass)
            let m = DesktopMetrics(w: geo.size.width, h: geo.size.height, portrait: portrait)
            let inset = m.s(6)
            let hasWindow = !wins.isEmpty
            let barH: CGFloat = (portrait && hasWindow) ? max(36, m.s(38)) : 0
            let work = CGRect(x: inset,
                              y: barH + inset,
                              width: max(180, geo.size.width - inset * 2),
                              height: max(120, geo.size.height - barH - inset * 2))
            let cols = portrait ? 4 : max(4, min(6, Int(geo.size.width / 140)))

            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    header(m: m, width: geo.size.width)
                    ScrollView(.vertical, showsIndicators: false) {
                        grid(m: m, cols: cols)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)

                if !(portrait && hasWindow) {
                    fab(m: m)
                }

                if barH > 0 {
                    portraitBar(m: m, height: barH)
                        .zIndex(500)
                }

                ForEach(wins) { w in
                    DesktopWindowFrame(
                        window: w,
                        style: .material,
                        title: titleOf(w),
                        m: m,
                        workArea: work,
                        active: wins.desktopIsActive(w.id),
                        glass: glass,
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
                    .zIndex(wins.desktopZIndex(w.id) + 2)
                    .desktopWindowSlot(active: wins.desktopIsActive(w.id), portrait: portrait)
                    .transition(DesktopMotion.windowTransition(
                        reduceMotion, insertion: .scale(scale: 0.95).combined(with: .opacity)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(name: "desktop")
            .animation(DesktopMotion.layout(reduceMotion), value: portrait)
            .animation(DesktopMotion.window(reduceMotion), value: wins.last?.id)
        }
        .background { wallpaper.ignoresSafeArea() }
    }

    // MARK: 背景

    private var wallpaper: some View {
        ZStack {
            if glass == 1 {
                LinearGradient(colors: [Color(red: 0.30, green: 0.34, blue: 0.55),
                                        Color(red: 0.55, green: 0.42, blue: 0.70),
                                        Color(red: 0.20, green: 0.45, blue: 0.62)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Rectangle().fill(.ultraThinMaterial)
            } else {
                LinearGradient(colors: [Color(red: 0.96, green: 0.95, blue: 1.0),
                                        Color(red: 0.91, green: 0.89, blue: 1.0)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            if glass == 0 {
                Circle().fill(Color(red: 0.55, green: 0.45, blue: 1.0).opacity(0.35))
                    .frame(width: 260, height: 260).blur(radius: 70).offset(x: -140, y: -110)
                Circle().fill(Color(red: 0.35, green: 0.75, blue: 0.95).opacity(0.28))
                    .frame(width: 240, height: 240).blur(radius: 70).offset(x: 150, y: 120)
                Circle().fill(Color.white.opacity(0.5))
                    .frame(width: 180, height: 180).blur(radius: 50).offset(x: -60, y: -150)
            }
        }
    }

    // MARK: 竖屏细条（窗口铺满时仍能一键退出桌面）

    private func portraitBar(m: DesktopMetrics, height: CGFloat) -> some View {
        HStack(spacing: m.s(8)) {
            Text("Lumo")
                .font(ThemeFonts.font(.material, size: max(15, m.s(17)), weight: .bold))
                .foregroundStyle(ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                DesktopExit.leave()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: max(10, m.smallFont), weight: .semibold))
                    Text("退出桌面")
                        .font(ThemeFonts.font(.material, size: max(10, m.smallFont), weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(glass == 1 ? Color.white : Color(red: 0.35, green: 0.28, blue: 0.78))
                .padding(.horizontal, m.s(10))
                .frame(height: max(26, height - m.s(10)))
                .background(glass == 1 ? Color.white.opacity(0.22) : Color.white.opacity(0.85),
                            in: Capsule())
                .shadow(color: Color.black.opacity(0.08), radius: 4, y: 2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, m.s(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
    }

    // MARK: 顶栏

    private func header(m: DesktopMetrics, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: max(6, m.s(8))) {
            HStack(spacing: m.s(8)) {
                Text("Lumo")
                    .font(ThemeFonts.font(.material, size: max(22, m.s(30)), weight: .bold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    DesktopExit.leave()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                            .font(.system(size: max(10, m.smallFont), weight: .semibold))
                        Text("退出桌面")
                            .font(ThemeFonts.font(.material, size: max(10, m.smallFont), weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(glass == 1 ? Color.white : Color(red: 0.35, green: 0.28, blue: 0.78))
                    .padding(.horizontal, m.s(10))
                    .frame(height: max(28, m.s(32)))
                    .background(glass == 1 ? Color.white.opacity(0.22) : Color.white.opacity(0.85),
                                in: Capsule())
                    .shadow(color: Color.black.opacity(0.08), radius: 4, y: 2)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: m.s(8)) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: max(12, m.smallFont)))
                    .foregroundStyle(inkDim)
                TextField("搜索", text: $query)
                    .font(ThemeFonts.font(.material, size: m.bodyFont))
                    .foregroundStyle(Color(red: 0.16, green: 0.15, blue: 0.24))
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: max(13, m.smallFont)))
                            .foregroundStyle(Color(red: 0.55, green: 0.53, blue: 0.68))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, m.s(14))
            .frame(height: max(34, m.s(38)))
            .background(Color.white, in: Capsule())
            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
        }
        .padding(.horizontal, m.s(16))
        .padding(.top, max(8, m.s(12)))
        .padding(.bottom, max(4, m.s(6)))
        .frame(width: width, alignment: .leading)
    }

    // MARK: 图标网格

    private var filtered: [MApp] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return apps }
        return apps.filter { $0.name.lowercased().contains(q) }
    }

    private func grid(m: DesktopMetrics, cols: Int) -> some View {
        let tile = max(38, min(m.s(54), 54))
        let fabClear = max(66, m.s(76))
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: m.s(10)), count: cols),
                         spacing: m.s(12)) {
            ForEach(filtered) { a in
                Button {
                    withAnimation(DesktopMotion.window(reduceMotion)) { open(a) }
                } label: {
                    VStack(spacing: max(5, m.s(7))) {
                        ZStack {
                            RoundedRectangle(cornerRadius: max(10, m.s(13)), style: .continuous)
                                .fill(LinearGradient(colors: [a.color.opacity(0.95), a.color.opacity(0.72)],
                                                     startPoint: .top, endPoint: .bottom))
                            if let img = a.img, let ui = loadIcon(img) {
                                Image(uiImage: ui).resizable().scaledToFit()
                                    .frame(width: tile * 0.62, height: tile * 0.62)
                                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                            } else {
                                Image(systemName: a.sf)
                                    .font(.system(size: tile * 0.38))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: tile, height: tile)
                        .shadow(color: a.color.opacity(0.35), radius: 6, y: 3)
                        Text(a.name)
                            .font(ThemeFonts.font(.material, size: max(10, m.s(11)), weight: .medium))
                            .foregroundStyle(ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, max(8, m.s(12)))
                    .background(glass == 1 ? Color.white.opacity(0.40) : a.color.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: max(16, m.s(20)), style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, m.s(16))
        .padding(.top, max(4, m.s(8)))
        .padding(.bottom, fabClear)
    }

    private func loadIcon(_ name: String) -> UIImage? {
        if let p = Bundle.main.path(forResource: name, ofType: "png", inDirectory: "icons") {
            return UIImage(contentsOfFile: p)
        }
        return nil
    }

    // MARK: FAB

    private func fab(m: DesktopMetrics) -> some View {
        let side = max(46, m.s(54))
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Button {
                    withAnimation(DesktopMotion.window(reduceMotion)) { open(apps[0]) }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: max(18, m.s(22)), weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: side, height: side)
                        .background(Color(red: 0.42, green: 0.36, blue: 0.90), in: Circle())
                        .shadow(color: Color(red: 0.42, green: 0.36, blue: 0.90).opacity(0.45),
                                radius: 10, y: 5)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(m.s(16))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .zIndex(1)
    }

    // MARK: 窗口

    private func open(_ a: MApp) {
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
