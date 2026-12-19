import SwiftUI

/// Material You 桌面：大标题 + 圆角卡片 + FAB
@MainActor
struct MaterialDesktop: View {
    @EnvironmentObject private var st: AppState
    @AppStorage("dev.glass") private var glass = 0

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
    @State private var query = ""

    private let apps: [(name: String, sf: String, img: String?, color: Color, kind: AppWindow.Kind, real: Bool)] = [
        ("对话", "bubble.left.and.bubble.right.fill", "chat", Color(red: 0.42, green: 0.36, blue: 0.90), .chat, true),
        ("设置", "gearshape.fill", "settings", Color(red: 0.50, green: 0.50, blue: 0.56), .settings, true),
        ("引擎", "cpu.fill", "monitor", Color(red: 0.10, green: 0.65, blue: 0.65), .engine, true),
        ("Python", "chevron.left.forwardslash.chevron.right", nil, Color(red: 0.25, green: 0.70, blue: 0.40), .python, true),
        ("终端", "terminal.fill", "terminal", Color(red: 0.16, green: 0.18, blue: 0.22), .decor, false),
        ("访达", "folder.fill", "finder", Color(red: 0.22, green: 0.55, blue: 0.95), .decor, false),
        ("日历", "calendar", "calendar", Color(red: 0.90, green: 0.30, blue: 0.28), .decor, false),
        ("照片", "photo.fill", "photos", Color(red: 0.95, green: 0.60, blue: 0.20), .decor, false)
    ]

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ZStack {
                    if glass == 1 {
                        LinearGradient(colors: [Color(red: 0.30, green: 0.34, blue: 0.55),
                                                Color(red: 0.55, green: 0.42, blue: 0.70),
                                                Color(red: 0.20, green: 0.45, blue: 0.62)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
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
                .ignoresSafeArea()

                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Lumo")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(Color(red: 0.18, green: 0.16, blue: 0.30))

                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.secondary)
                            TextField("搜索", text: $query)
                                .font(.system(size: 14))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(Color.white, in: Capsule())
                        .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)

                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4),
                                  spacing: 16) {
                            ForEach(filtered, id: \.name) { a in
                                Button {
                                    withAnimation(.easeInOut(duration: 0.15)) { openWin(a) }
                                } label: {
                                    VStack(spacing: 8) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .fill(LinearGradient(colors: [a.color.opacity(0.95), a.color.opacity(0.72)],
                                                                     startPoint: .top, endPoint: .bottom))
                                            if let img = a.img, let ui = loadIcon(img) {
                                                Image(uiImage: ui).resizable().scaledToFit()
                                                    .frame(width: 34, height: 34)
                                                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                                            } else {
                                                Image(systemName: a.sf)
                                                    .font(.system(size: 20))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                        .frame(width: 54, height: 54)
                                        .shadow(color: a.color.opacity(0.35), radius: 6, y: 3)
                                        Text(a.name)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(Color(red: 0.20, green: 0.18, blue: 0.30))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 16)
                                    .background(a.color.opacity(0.14),
                                                in: RoundedRectangle(cornerRadius: 22))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 18)
                        .padding(.bottom, 90)
                    }

                    Spacer(minLength: 0)
                }

                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { openWin(apps[0]) }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 58, height: 58)
                                .background(Color(red: 0.42, green: 0.36, blue: 0.90), in: Circle())
                                .shadow(color: Color(red: 0.42, green: 0.36, blue: 0.90).opacity(0.45),
                                        radius: 12, y: 6)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 20)
                        .padding(.bottom, 26)
                    }
                }

                ForEach(wins) { w in
                    windowView(w, screen: geo.size)
                }
            }
        }
    }

    private var filtered: [(name: String, sf: String, img: String?, color: Color, kind: AppWindow.Kind, real: Bool)] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return apps }
        return apps.filter { $0.name.lowercased().contains(q) }
    }

    private func loadIcon(_ name: String) -> UIImage? {
        if let p = Bundle.main.path(forResource: name, ofType: "png", inDirectory: "icons") {
            return UIImage(contentsOfFile: p)
        }
        return nil
    }

    private func openWin(_ a: (name: String, sf: String, img: String?, color: Color, kind: AppWindow.Kind, real: Bool)) {
        if a.real {
            if let i = wins.firstIndex(where: { $0.kind == a.kind }) {
                let w = wins.remove(at: i); wins.append(w)
            } else { wins.append(Win(kind: a.kind)) }
        } else {
            if let i = wins.firstIndex(where: { $0.kind == .decor && $0.decor == a.name }) {
                let w = wins.remove(at: i); wins.append(w)
            } else { wins.append(Win(kind: .decor, decor: a.name)) }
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
        let width = winSize.width > 0 ? min(winSize.width, screen.width - m.s(24)) : min(screen.width - 30, 600)
        let height = winSize.height > 0 ? min(winSize.height, screen.height - m.s(40)) : screen.height - 120
        let cx = screen.width / 2 + w.pos.x
        let cy = screen.height / 2 + w.pos.y

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(titleOf(w))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        wins.removeAll { $0.id == w.id }
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.22), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(red: 0.42, green: 0.36, blue: 0.90))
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
        .background(glass == 2 ? AnyShapeStyle(Color.white)
                    : glass == 1 ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.white.opacity(0.82)))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 22, y: 10)
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
                .gesture(DragGesture().onChanged { v in
                    if winSizeBase == nil { winSizeBase = CGSize(width: width, height: height) }
                    let b = winSizeBase ?? CGSize(width: width, height: height)
                    winSize = CGSize(width: max(m.s(260), b.width + v.translation.width),
                                     height: max(m.s(200), b.height + v.translation.height))
                }.onEnded { _ in winSizeBase = nil })
        }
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
