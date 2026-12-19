import SwiftUI

/// macOS 桌面（干净版）：菜单栏 + 壁纸 + 桌面图标 + 窗口 + Dock
@MainActor
struct MacShell: View {
    @EnvironmentObject private var st: AppState
    @State private var showSidebar = true
    @State private var activeWindow: AppWindow.Kind = .chat
    @State private var windowOpen = true
    @State private var decorName = ""
    @State private var now = Date()
    @State private var screenH: CGFloat = 390
    @State private var screenW: CGFloat = 844
    @State private var winOffset: CGSize = .zero
    @State private var winDragBase: CGSize?
    @State private var zoomed = false
    @State private var winSize: CGSize = .zero
    @State private var winSizeBase: CGSize?
    @State private var iconOffsets: [String: CGSize] = [:]
    @State private var dragIcon: String?
    @State private var dragIconBase: CGSize?

    /// 用 emoji 当图标（iOS 上渲染成彩色，最接近 App 图标）
    /// 桌面真应用（点开对应窗口）
    private let realApps: [(name: String, img: String, kind: AppWindow.Kind)] = [
        ("Lumo", "chat", .chat),
        ("设置", "settings", .settings),
        ("引擎", "monitor", .engine),
        ("Python", "terminal", .python),
        ("插件", "todo", .plugins),
        ("市场", "settings", .market)
    ]

    private let decorApps: [(name: String, icon: String)] = [
        ("访达", "finder"),
        ("邮件", "mail"),
        ("日历", "calendar"),
        ("照片", "photos"),
        ("终端", "terminal"),
        ("计算器", "calc")
    ]

    var body: some View {
        ZStack {
            wallpaper

            VStack(spacing: 0) {
                menuBar
                Spacer()
                dock
            }

            HStack {
                Spacer()
                desktopIcons
            }
            .padding(.trailing, 14)
            .padding(.top, 30)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            if windowOpen {
                windowLayer
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.92).combined(with: .opacity),
                        removal: .scale(scale: 0.94).combined(with: .opacity)))
            }

            VStack {
                Spacer()
                HStack {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showSidebar.toggle() }
                    } label: {
                        Image(systemName: showSidebar
                              ? "chevron.left.circle.fill" : "chevron.right.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.white.opacity(0.9))
                            .shadow(radius: 3)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 8)
                    .padding(.bottom, 46)
                    Spacer()
                }
            }

            if showSidebar {
                sidebarOverlay
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .onReceive(Timer.publish(every: 20, on: .main, in: .common).autoconnect()) { _ in
            now = Date()
        }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { screenH = g.size.height; screenW = g.size.width }
                .onChange(of: g.size.height) { _, v in screenH = v }
                .onChange(of: g.size.width) { _, v in screenW = v }
        })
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
        .ignoresSafeArea()
    }

    // MARK: 菜单栏

    private var menuBar: some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 11, height: 11)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 11, height: 11)
                    Circle().fill(Color(red: 0.16, green: 0.80, blue: 0.25)).frame(width: 11, height: 11)
                }
                .padding(.trailing, 4)

                Text("Lumo")
                    .font(ThemeFonts.font(.macos, size: m.titleFont, weight: .bold))
                    .foregroundStyle(.white)

                ForEach(["文件", "编辑", "查看", "窗口", "帮助"], id: \.self) { t in
                    Text(t)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }

            Spacer()

            HStack(spacing: 12) {
                Button {
                    ThemeStore.shared.theme = .standard
                } label: {
                    Label("退出桌面", systemImage: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.white.opacity(0.18), in: Capsule())
                }
                .buttonStyle(.plain)

                Image(systemName: "wifi")
                    .font(.system(size: 12))
                Image(systemName: "battery.75")
                    .font(.system(size: 12))
                Text(now, format: .dateTime.hour().minute())
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial.opacity(0.85))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5)
        }
    }

    // MARK: 桌面图标

    private var desktopIcons: some View {
        VStack(alignment: .trailing, spacing: 3) {
            LazyVGrid(columns: [GridItem(.fixed(iconSize + 16)), GridItem(.fixed(iconSize + 16))], spacing: 2) {
                ForEach(realApps, id: \.name) { a in
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            activeWindow = a.kind
                            windowOpen = true
                        }
                    } label: {
                        VStack(spacing: 2) {
                            iconImg(a.img)
                                .resizable()
                                .scaledToFit()
                                .frame(width: iconSize, height: iconSize)
                                .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
                            Text(a.name)
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.95))
                                .shadow(color: .black.opacity(0.7), radius: 2)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .offset(iconOffsets[a.name] ?? .zero)
                    .simultaneousGesture(iconDrag(a.name))
                    .zIndex(dragIcon == a.name ? 1 : 0)
                }
            }
            Rectangle().fill(Color.white.opacity(0.2)).frame(height: 0.5)
            LazyVGrid(columns: [GridItem(.fixed(iconSize + 16)), GridItem(.fixed(iconSize + 16))], spacing: 4) {
                ForEach(decorApps, id: \.name) { a in
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            decorName = a.name
                            activeWindow = .decor
                            windowOpen = true
                        }
                    } label: {
                        VStack(spacing: 2) {
                            iconImg(a.icon)
                                .resizable()
                                .scaledToFit()
                                .frame(width: iconSize, height: iconSize)
                                .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
                            Text(a.name)
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.95))
                                .shadow(color: .black.opacity(0.7), radius: 2)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .offset(iconOffsets[a.name] ?? .zero)
                    .simultaneousGesture(iconDrag(a.name))
                    .zIndex(dragIcon == a.name ? 1 : 0)
                }
            }
        }
    }

    private func iconDrag(_ name: String) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { v in
                if dragIcon != name {
                    dragIcon = name
                    dragIconBase = iconOffsets[name] ?? .zero
                }
                let b = dragIconBase ?? .zero
                iconOffsets[name] = CGSize(width: b.width + v.translation.width, height: b.height + v.translation.height)
            }
            .onEnded { _ in dragIcon = nil; dragIconBase = nil }
    }

    private var m: DesktopMetrics { DesktopMetrics(w: screenW, h: screenH) }
    private var iconSize: CGFloat { m.iconFit(rows: 6) }
    private var dockSize: CGFloat { m.dock }

    private func iconImg(_ name: String) -> Image {
        if let p = Bundle.main.path(forResource: name, ofType: "png", inDirectory: "icons"),
           let ui = UIImage(contentsOfFile: p) {
            return Image(uiImage: ui)
        }
        return Image(systemName: "app.fill")
    }

    // MARK: 窗口

    private var windowLayer: some View {
        GeometryReader { geo in
            let m = DesktopMetrics(w: geo.size.width, h: geo.size.height)
            let sideW: CGFloat = showSidebar ? 200 : 0
            let maxW = geo.size.width - sideW - m.s(24)
            let defW = zoomed ? maxW : min(maxW, m.s(620))
            let defH = zoomed ? geo.size.height - m.s(40) : geo.size.height - m.s(86)
            let w = winSize.width > 0 ? min(winSize.width, maxW) : defW
            let h = winSize.height > 0 ? min(winSize.height, geo.size.height - m.s(40)) : defH
            let baseX = sideW + maxW / 2
            let baseY = geo.size.height / 2 + m.s(6)
            let cx = min(max(baseX + winOffset.width, sideW + w / 2 + 4), geo.size.width - w / 2 - 4)
            let cy = min(max(baseY + winOffset.height, w > 0 ? h / 2 + m.s(28) : h / 2 + 4), geo.size.height - h / 2 + m.s(10))

            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 11, height: 11)
                        .onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { windowOpen = false } }
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 11, height: 11)
                        .onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { windowOpen = false } }
                    Circle().fill(Color(red: 0.16, green: 0.80, blue: 0.25)).frame(width: 11, height: 11)
                        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { zoomed.toggle() } }

                    Spacer()

                    Text(windowTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer()

                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(white: 0.96))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { v in
                            if winDragBase == nil { winDragBase = winOffset }
                            let b = winDragBase ?? .zero
                            if !zoomed {
                                winOffset = CGSize(width: b.width + v.translation.width,
                                                   height: b.height + v.translation.height)
                            }
                        }
                        .onEnded { _ in winDragBase = nil }
                )

                Divider()

                content(for: activeWindow)
            }
            .frame(width: max(w, 260), height: max(h, 200))
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.black.opacity(0.12), lineWidth: 0.6)
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary.opacity(0.7))
                    .frame(width: 26, height: 22)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture()
                            .onChanged { v in
                                if winSizeBase == nil { winSizeBase = CGSize(width: w, height: h) }
                                let b = winSizeBase ?? CGSize(width: w, height: h)
                                winSize = CGSize(width: max(m.s(260), b.width + v.translation.width),
                                                 height: max(m.s(200), b.height + v.translation.height))
                            }
                            .onEnded { _ in winSizeBase = nil }
                    )
            }
            .shadow(color: .black.opacity(0.38), radius: 22, x: 0, y: 10)
            .position(x: cx, y: cy)
        }
    }

    private var windowTitle: String {
        switch activeWindow {
        case .chat:     return st.conversations.first { $0.id == st.currentID }?.title ?? "对话"
        case .engine:   return "本机引擎"
        case .settings: return "设置"
        case .python:   return "Python"
        case .plugins:  return "插件"
        case .market:   return "DSH 市场"
        case .decor:    return decorName.isEmpty ? "应用" : decorName
        }
    }

    @ViewBuilder
    private func content(for k: AppWindow.Kind) -> some View {
        switch k {
        case .chat:     NavigationStack { ChatView() }
        case .engine:   NavigationStack { EngineView() }
        case .settings: NavigationStack { SettingsHubView() }
        case .python:   NavigationStack { PythonREPLView() }
        case .plugins:  NavigationStack { PluginHubView() }
        case .market:   NavigationStack { DSHMarketView() }
        case .decor:    decorView
        }
    }

    @ViewBuilder
    private var decorView: some View {
        DecorAppHost(name: decorName)
    }

    // MARK: 侧栏

    private var sidebarOverlay: some View {
        HStack {
            VStack(spacing: 0) {
                HStack {
                    Text("Lumo")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button {
                        st.newConversation()
                        activeWindow = .chat
                        windowOpen = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.top, 34)
                .padding(.bottom, 8)

                Divider().overlay(Color.white.opacity(0.15))

                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(st.conversations.prefix(50)) { c in
                            Button {
                                st.switchTo(c.id)
                                activeWindow = .chat
                                windowOpen = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: c.isPinned ? "pin.fill" : "bubble.left")
                                        .font(.system(size: 10))
                                        .foregroundStyle(c.isPinned ? .yellow : .white.opacity(0.6))
                                        .frame(width: 14)
                                    Text(c.title)
                                        .font(.system(size: 12))
                                        .lineLimit(1)
                                        .foregroundStyle(.white)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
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
                }
            }
            .frame(width: 200)
            .background(.ultraThinMaterial)
            .environment(\.colorScheme, .dark)

            Spacer()
        }
        .ignoresSafeArea()
    }

    // MARK: Dock

    private var dock: some View {
        HStack(spacing: m.gap) {
            dockIcon("对话", "chat", .blue, .chat)
            dockIcon("引擎", "monitor", .teal, .engine)
            dockIcon("Python", "terminal", .green, .python)
            dockIcon("插件", "todo", .purple, .plugins)
            dockIcon("设置", "settings", .gray, .settings)
        }
        .padding(.horizontal, m.s(14))
        .padding(.vertical, m.s(7))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: m.s(18), style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.22), lineWidth: 0.5)
        }
        .padding(.bottom, 12)
    }

    private func dockIcon(_ title: String, _ img: String,
                          _ color: Color, _ kind: AppWindow.Kind) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                activeWindow = kind
                windowOpen = true
            }
        } label: {
            iconImg(img)
                .resizable()
                .scaledToFit()
                .frame(width: dockSize, height: dockSize)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottom) {
                    if activeWindow == kind {
                        Circle().fill(Color.white).frame(width: 4, height: 4)
                            .offset(y: 6)
                    }
                }
        }
        .buttonStyle(.plain)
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
