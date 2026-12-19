import SwiftUI

/// 伪系统桌面：假的主屏，其中 Lumo 是唯一真能用的应用。
/// 横屏自适应：图标列数 / 大小随安全区变化，Dock 参与布局（不覆盖图标），状态栏可退出桌面。
@MainActor
struct PseudoSystemView: View {
    @EnvironmentObject private var st: AppState
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var launched: String? = nil
    @State private var launchedDecor: String? = nil
    @State private var now = Date()

    /// 图标网格（第一行第一个是 Lumo）
    private let apps: [PApp] = [
        PApp(name: "Lumo", icon: "sparkles", color: .purple, real: true),
        PApp(name: "设置", icon: "gearshape.fill", color: .gray),
        PApp(name: "照片", icon: "photo.fill", color: .orange),
        PApp(name: "时钟", icon: "clock.fill", color: .black),
        PApp(name: "计算器", icon: "plus.forwardslash.minus", color: .gray),
        PApp(name: "备忘录", icon: "note.text", color: .yellow),
        PApp(name: "天气", icon: "cloud.sun.fill", color: .cyan),
        PApp(name: "音乐", icon: "music.note", color: .pink),
        PApp(name: "邮件", icon: "envelope.fill", color: .blue),
        PApp(name: "地图", icon: "map.fill", color: .green),
        PApp(name: "相机", icon: "camera.fill", color: .gray),
        PApp(name: "日历", icon: "calendar", color: .red)
    ]

    private let dockApps: [PApp] = [
        PApp(name: "电话", icon: "phone.fill", color: .green),
        PApp(name: "信息", icon: "message.fill", color: .green),
        PApp(name: "浏览器", icon: "safari.fill", color: .blue),
        PApp(name: "音乐", icon: "music.note", color: .pink)
    ]

    private struct PApp: Identifiable {
        var id: String { name }
        let name: String
        let icon: String
        let color: Color
        var real: Bool = false
    }

    var body: some View {
        ZStack {
            if let name = launched {
                launchedView(name: name)
                    .transition(.opacity)
            } else if let d = launchedDecor {
                decorView(d)
                    .transition(.opacity)
            } else {
                home
                    .transition(.opacity)
            }
        }
        // 横竖切换 / 主屏 ↔ 应用：交叉淡化，减弱动态时更短；不重建视图，已打开的应用状态保持不变
        .animation(DesktopMotion.window(reduceMotion), value: launched)
        .animation(DesktopMotion.window(reduceMotion), value: launchedDecor)
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            now = Date()
        }
    }

    // MARK: 主屏

    private var home: some View {
        GeometryReader { geo in
            let portrait = DesktopLayoutMode.portrait(verticalSizeClass)
            let m = DesktopMetrics(w: geo.size.width, h: geo.size.height, portrait: portrait)
            let cols = geo.size.width >= 760 ? 6 : (geo.size.width >= 540 ? 5 : 4)
            let rows = max(1, Int((Double(apps.count) / Double(cols)).rounded(.up)))
            let statusH = max(24, m.s(28))
            let dockH = max(52, m.s(62))
            let avail = max(80, geo.size.height - statusH - dockH - m.s(24))
            let side = m.iconFit(height: avail, rows: rows)
            let dockSide = max(30, min(m.s(40), dockH - m.s(20)))

            VStack(spacing: 0) {
                statusBar(m: m, height: statusH)

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: m.s(8)), count: cols),
                              spacing: max(8, m.s(12))) {
                        ForEach(apps) { a in
                            Button {
                                if a.real { launched = a.name }
                                else { launchedDecor = a.name }
                            } label: {
                                appIcon(a, side: side, m: m)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, m.s(16))
                    .padding(.vertical, m.s(8))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                dock(m: m, side: dockSide, height: dockH)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background { wallpaper.ignoresSafeArea() }
        // 不再在 onAppear 里重置 launched：横竖切换、前后台回来都保留已打开的应用
        .animation(DesktopMotion.layout(reduceMotion), value: DesktopLayoutMode.portrait(verticalSizeClass))
    }

    private var wallpaper: some View {
        LinearGradient(
            colors: [Color(red: 0.10, green: 0.16, blue: 0.32),
                     Color(red: 0.28, green: 0.34, blue: 0.58),
                     Color(red: 0.55, green: 0.42, blue: 0.68)],
            startPoint: .top, endPoint: .bottom)
    }

    private func statusBar(m: DesktopMetrics, height: CGFloat) -> some View {
        HStack(spacing: m.s(8)) {
            Text(now, format: .dateTime.hour().minute())
                .font(ThemeFonts.font(.pseudo, size: max(11, m.titleFont), weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: max(4, m.s(6))) {
                Image(systemName: "cellularbars").font(.system(size: max(10, m.smallFont)))
                Image(systemName: "wifi").font(.system(size: max(10, m.smallFont)))
                Image(systemName: "battery.75").font(.system(size: max(11, m.titleFont)))
            }
            .foregroundStyle(.white)

            Button {
                DesktopExit.leave()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: max(10, m.smallFont), weight: .semibold))
                    Text("退出桌面")
                        .font(ThemeFonts.font(.pseudo, size: max(9, m.smallFont), weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, m.s(8))
                .frame(height: max(22, height - m.s(8)))
                .background(Color.white.opacity(0.20), in: Capsule())
                .overlay { Capsule().stroke(Color.white.opacity(0.30), lineWidth: 0.5) }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, m.s(14))
        .frame(height: height)
    }

    private func imgFor(_ name: String) -> UIImage? {
        let map: [String: String] = [
            "Lumo": "chat", "设置": "settings", "照片": "photos", "时钟": "clock",
            "计算器": "calc2", "备忘录": "notes2", "音乐": "music", "邮件": "mail",
            "地图": "maps", "相机": "camera", "日历": "calendar"
        ]
        guard let n = map[name],
              let p = Bundle.main.path(forResource: n, ofType: "png", inDirectory: "icons")
        else { return nil }
        return UIImage(contentsOfFile: p)
    }

    private func appIcon(_ a: PApp, side: CGFloat, m: DesktopMetrics) -> some View {
        let radius = max(10, side * 0.30)
        return VStack(spacing: max(3, m.s(4))) {
            Group {
                if let ui = imgFor(a.name) {
                    Image(uiImage: ui)
                        .resizable()
                        .scaledToFit()
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                } else {
                    Image(systemName: a.icon)
                        .font(.system(size: side * 0.5))
                        .foregroundStyle(.white)
                        .frame(width: side, height: side)
                        .background(a.color.gradient,
                                    in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                }
            }
            .overlay {
                if a.real {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(Color.white.opacity(0.7), lineWidth: 1.5)
                }
            }
            .shadow(color: .black.opacity(0.3), radius: 3, y: 2)
            Text(a.name)
                .font(ThemeFonts.font(.pseudo, size: max(8, m.tinyFont), weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.65), radius: 2)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private func dock(m: DesktopMetrics, side: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: max(10, m.s(20))) {
            ForEach(dockApps) { a in
                Button {
                    launchedDecor = a.name
                } label: {
                    Image(systemName: a.icon)
                        .font(.system(size: side * 0.46))
                        .foregroundStyle(.white)
                        .frame(width: side, height: side)
                        .background(a.color.gradient,
                                    in: RoundedRectangle(cornerRadius: side * 0.26, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(a.name)
            }
        }
        .padding(.horizontal, max(14, m.s(20)))
        .frame(height: height)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: height * 0.34, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: height * 0.34, style: .continuous).fill(Color.black.opacity(0.18))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: height * 0.34, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 0.5)
        }
        .padding(.bottom, max(4, m.s(8)))
    }

    // MARK: 打开 Lumo

    private func launchedView(name: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    launched = nil
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("桌面")
                    }
                    .font(ThemeFonts.font(.pseudo, size: 13, weight: .medium))
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                Text(name)
                    .font(ThemeFonts.font(.pseudo, size: 13, weight: .semibold))
                Spacer()
                Button {
                    DesktopExit.leave()
                } label: {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("退出桌面")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.bar)

            NavigationStack { ChatView() }
        }
    }

    // MARK: 装饰应用

    private func decorView(_ name: String) -> some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: apps.first { $0.name == name }?.icon ?? "app.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(.white.opacity(0.85))
                Text(name)
                    .font(ThemeFonts.font(.pseudo, size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                Text("这是伪系统里的装饰应用")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                Button {
                    launchedDecor = nil
                } label: {
                    Text("返回桌面")
                        .font(ThemeFonts.font(.pseudo, size: 13, weight: .medium))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.18), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(20)
        }
    }
}
