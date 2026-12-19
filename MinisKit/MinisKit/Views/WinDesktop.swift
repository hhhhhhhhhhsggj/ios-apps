import SwiftUI

/// Windows 桌面（95 / XP）：左侧竖排图标 + 底部任务栏
@MainActor
struct WinDesktop: View {
    let xp: Bool
    @EnvironmentObject private var st: AppState

    struct Win: Identifiable {
        let id = UUID()
        var kind: AppWindow.Kind
        var decor: String = ""
        var pos: CGPoint = .zero
    }
    @State private var wins: [Win] = []
    @State private var dragBase: CGPoint?
    @State private var winSize: CGSize = .zero
    @State private var winSizeBase: CGSize?
    @State private var screenH: CGFloat = 390
    @State private var screenW: CGFloat = 844

    private let apps: [(name: String, sf: String, img: String?, kind: AppWindow.Kind, real: Bool)] = [
        ("Lumo", "bubble.left.and.bubble.right.fill", "lumo", .chat, true),
        ("设置", "gearshape.fill", "settings", .settings, true),
        ("引擎", "cpu.fill", "engine", .engine, true),
        ("Python", "chevron.left.forwardslash.chevron.right", "python", .python, true),
        ("终端", "terminal.fill", "terminal", .decor, false),
        ("访达", "folder.fill", "finder", .decor, false),
        ("日历", "calendar", "calendar", .decor, false),
        ("照片", "photo.fill", "photos", .decor, false)
    ]

    var body: some View {
        GeometryReader { geo in
            ZStack {
                background

                // 左侧图标（2 列网格，按屏高缩放）
                VStack(alignment: .leading, spacing: 4) {
                    LazyVGrid(columns: [GridItem(.fixed(iconSide + m.s(26))), GridItem(.fixed(iconSide + m.s(26)))], spacing: 4) {
                        ForEach(apps, id: \.name) { a in
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    openWin(a)
                                }
                            } label: {
                                iconCell(a)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.leading, m.s(10))
                .padding(.top, m.s(10))

                // 任务栏
                VStack {
                    Spacer()
                    taskbar
                }

                // 窗口
                ForEach(wins) { w in
                    windowView(w, screen: geo.size)
                }
            }
            .onAppear { screenH = geo.size.height; screenW = geo.size.width }
            .onChange(of: geo.size.height) { _, v in screenH = v }
            .onChange(of: geo.size.width) { _, v in screenW = v }
        }
    }

    // MARK: 背景

    private var background: some View {
        Group {
            if xp {
                // XP 蓝天 + 草地
                ZStack {
                    LinearGradient(colors: [Color(red: 0.30, green: 0.55, blue: 0.95),
                                            Color(red: 0.62, green: 0.80, blue: 0.98)],
                                   startPoint: .top, endPoint: .bottom)
                    Ellipse()
                        .fill(LinearGradient(colors: [Color(red: 0.35, green: 0.70, blue: 0.25),
                                                       Color(red: 0.15, green: 0.50, blue: 0.15)],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(width: 1200, height: 420)
                        .offset(y: 360)
                }
            } else {
                Color(red: 0.0, green: 0.50, blue: 0.50)   // 95 经典 teal
            }
        }
        .ignoresSafeArea()
    }

    // MARK: 图标

    private var m: DesktopMetrics { DesktopMetrics(w: screenW, h: screenH) }
    private var iconSide: CGFloat { m.iconFit(rows: 4) }

    private func iconCell(_ a: (name: String, sf: String, img: String?, kind: AppWindow.Kind, real: Bool)) -> some View {
        VStack(spacing: 3) {
            if let img = a.img, let ui = loadIcon(img) {
                Image(uiImage: ui).resizable().scaledToFit().frame(width: iconSide, height: iconSide)
            } else {
                Image(systemName: a.sf)
                    .font(.system(size: iconSide * 0.45))
                    .foregroundStyle(.white)
                    .frame(width: iconSide, height: iconSide)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
            }
            Text(a.name)
                .font(.system(size: m.tinyFont))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.8), radius: 2)
        }
        .frame(width: iconSide + 18)
        .padding(.vertical, 3)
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

    // MARK: 任务栏

    private var taskbar: some View {
        HStack(spacing: 6) {
            // 开始
            HStack(spacing: 4) {
                Image(systemName: "square.grid.2x2.fill").font(.system(size: 10))
                Text("开始").font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(xp ? .white : .black)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(
                xp
                ? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.45, green: 0.80, blue: 0.35),
                                                         Color(red: 0.25, green: 0.65, blue: 0.20)],
                                               startPoint: .top, endPoint: .bottom))
                : AnyShapeStyle(Color(white: 0.78)),
                in: RoundedRectangle(cornerRadius: xp ? 6 : 0))

            // 任务按钮
            ForEach(wins) { w in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        wins.removeAll { $0.id == w.id }
                        wins.append(w)
                    }
                } label: {
                    Text(titleOf(w))
                        .font(.system(size: 10))
                        .foregroundStyle(xp ? .white : .black)
                        .lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(xp ? Color.white.opacity(0.25) : Color(white: 0.78),
                                    in: RoundedRectangle(cornerRadius: xp ? 4 : 0))
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Button {
                ThemeStore.shared.theme = .standard
            } label: {
                Label("退出桌面", systemImage: "rectangle.portrait.and.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(xp ? .white : .black)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(xp ? Color.white.opacity(0.25) : Color(white: 0.86),
                                in: RoundedRectangle(cornerRadius: xp ? 4 : 0))
            }
            .buttonStyle(.plain)

            Text(Date(), style: .time)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(xp ? .white : .black)
                .padding(.horizontal, 8)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            xp
            ? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.16, green: 0.40, blue: 0.85),
                                                     Color(red: 0.08, green: 0.25, blue: 0.65)],
                                           startPoint: .top, endPoint: .bottom))
            : AnyShapeStyle(Color(white: 0.78)),
            in: Rectangle())
        .padding(.bottom, 20)
    }

    // MARK: 窗口

    private func openWin(_ a: (name: String, sf: String, img: String?, kind: AppWindow.Kind, real: Bool)) {
        if a.real {
            if let i = wins.firstIndex(where: { $0.kind == a.kind }) {
                let w = wins.remove(at: i); wins.append(w)
            } else {
                wins.append(Win(kind: a.kind))
            }
        } else {
            if let i = wins.firstIndex(where: { $0.kind == .decor && $0.decor == a.name }) {
                let w = wins.remove(at: i); wins.append(w)
            } else {
                wins.append(Win(kind: .decor, decor: a.name))
            }
        }
    }

    private func titleOf(_ w: Win) -> String {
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

    private func windowView(_ w: Win, screen: CGSize) -> some View {
        let m = DesktopMetrics(w: screen.width, h: screen.height)
        let width = winSize.width > 0 ? min(winSize.width, screen.width - m.s(24)) : min(screen.width - 40, 600)
        let height = winSize.height > 0 ? min(winSize.height, screen.height - m.s(40)) : screen.height - 120
        let cx = screen.width / 2 + w.pos.x
        let cy = screen.height / 2 + w.pos.y

        return VStack(spacing: 0) {
            // 标题栏
            HStack(spacing: 6) {
                Text(titleOf(w))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        wins.removeAll { $0.id == w.id }
                    }
                } label: {
                    Text("×")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 20, height: 18)
                        .background(Color(white: 0.78))
                        .overlay(Rectangle().stroke(Color.gray.opacity(0.6), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                AnyShapeStyle(xp
                    ? LinearGradient(colors: [Color(red: 0.12, green: 0.35, blue: 0.85),
                                              Color(red: 0.35, green: 0.60, blue: 0.98)],
                                     startPoint: .leading, endPoint: .trailing)
                    : LinearGradient(colors: [Color(red: 0.0, green: 0.0, blue: 0.65),
                                              Color(red: 0.0, green: 0.0, blue: 0.85)],
                                     startPoint: .leading, endPoint: .trailing)))
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { v in
                        if dragBase == nil { dragBase = w.pos }
                        let base = dragBase ?? .zero
                        if let i = wins.firstIndex(where: { $0.id == w.id }) {
                            wins[i].pos = CGPoint(x: base.x + v.translation.width,
                                                  y: base.y + v.translation.height)
                        }
                    }
                    .onEnded { _ in dragBase = nil }
            )

            content(w)
        }
        .frame(width: width, height: height)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: xp ? 6 : 0, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(xp ? .white : .black)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
                .gesture(DragGesture().onChanged { v in
                    if winSizeBase == nil { winSizeBase = CGSize(width: width, height: height) }
                    let b = winSizeBase ?? CGSize(width: width, height: height)
                    winSize = CGSize(width: max(m.s(260), b.width + v.translation.width),
                                     height: max(m.s(200), b.height + v.translation.height))
                }.onEnded { _ in winSizeBase = nil })
        }
        .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
        .position(x: cx, y: cy)
        .zIndex(Double(wins.firstIndex { $0.id == w.id } ?? 0))
    }

    @ViewBuilder
    private func content(_ w: Win) -> some View {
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
