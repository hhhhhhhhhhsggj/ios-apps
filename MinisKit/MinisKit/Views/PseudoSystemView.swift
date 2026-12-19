import SwiftUI

/// 伪系统桌面：假的主屏，其中 Lumo 是唯一真能用的应用
@MainActor
struct PseudoSystemView: View {
    @EnvironmentObject private var st: AppState
    @State private var launched: String? = nil
    @State private var launchedDecor: String? = nil
    @State private var now = Date()
    @State private var showDock = true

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
                // 真正打开 Lumo
                launchedView
            } else if let d = launchedDecor {
                decorView(d)
            } else {
                home
            }
        }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            now = Date()
        }
    }

    // MARK: 主屏

    private var home: some View {
        ZStack {
            // 壁纸
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.16, blue: 0.32),
                         Color(red: 0.28, green: 0.34, blue: 0.58),
                         Color(red: 0.55, green: 0.42, blue: 0.68)],
                startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // 状态栏
                statusBar

                // 图标网格
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16),
                                         count: 4),
                          spacing: 20) {
                    ForEach(apps) { a in
                        Button {
                            if a.real { launched = a.name }
                            else { launchedDecor = a.name }
                        } label: {
                            appIcon(a)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)

                Spacer()

                // Dock
                dock
            }
        }
        .onAppear {
            // 演示：进桌面时显示一次
            launched = nil
        }
    }

    private var statusBar: some View {
        HStack {
            Text(now, format: .dateTime.hour().minute())
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "cellularbars").font(.system(size: 11))
                Image(systemName: "wifi").font(.system(size: 11))
                Image(systemName: "battery.75").font(.system(size: 12))
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 4)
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

    private func appIcon(_ a: PApp) -> some View {
        VStack(spacing: 5) {
            Group {
            if let ui = imgFor(a.name) {
                Image(uiImage: ui)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                Image(systemName: a.icon)
                    .font(.system(size: 24))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(a.color.gradient,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            }
                .overlay {
                    if a.real {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.white.opacity(0.7), lineWidth: 1.5)
                    }
                }
                .shadow(color: .black.opacity(0.3), radius: 3, y: 2)
            Text(a.name)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 2)
        }
    }

    private var dock: some View {
        HStack(spacing: 22) {
            ForEach(dockApps) { a in
                Button {
                    launchedDecor = a.name
                } label: {
                    Image(systemName: a.icon)
                        .font(.system(size: 20))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(a.color.gradient,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.bottom, 10)
    }

    // MARK: 打开 Lumo

    private var launchedView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    launched = nil
                } label: {
                    Label("桌面", systemImage: "chevron.left")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.plain)
                Spacer()
                Text("Lumo")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                // 占位保持居中
                Text("桌面").font(.system(size: 13)).opacity(0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)

            NavigationStack { ChatView() }
        }
    }

    // MARK: 装饰应用

    private func decorView(_ name: String) -> some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: apps.first { $0.name == name }?.icon ?? "app.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.white.opacity(0.8))
                Text(name)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                Text("这是伪系统里的装饰应用")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                Button {
                    launchedDecor = nil
                } label: {
                    Text("返回桌面")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.15), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
    }
}
