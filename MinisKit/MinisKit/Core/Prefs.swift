import SwiftUI
import Combine
import PhotosUI

/// -1 不限工具轮数；0 仍发送正常的无工具请求。到达上限后只作一次无工具收尾。
enum ToolRounds {
    static let steps = [0, 5, 8, -1]
    static func normalize(_ value: Int) -> Int {
        switch value {
        case 0: return 0
        case 1...5: return 5
        case 6...8: return 8
        default: return -1
        }
    }
    static var configured: Int {
        let d = UserDefaults.standard
        if d.bool(forKey: "dev.noTools") { return 0 }
        return normalize(d.object(forKey: "pref.maxRounds") as? Int ?? -1)
    }
    static func label(_ n: Int) -> String { n < 0 ? "无限制" : String(n) }
    static func canCall(_ completed: Int, limit: Int) -> Bool { limit < 0 || completed < limit }
}

@MainActor
struct ToolRoundPicker: View {
    @ObservedObject private var prefs = Prefs.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("最大工具轮数")
            Picker("最大工具轮数", selection: $prefs.maxRounds) {
                ForEach(ToolRounds.steps, id: \.self) { n in Text(ToolRounds.label(n)).tag(n) }
            }.pickerStyle(.segmented)
        }
    }
}

/// 用户可调偏好，存 UserDefaults
@MainActor
final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let d = UserDefaults.standard

    /// 0 跟随系统 / 1 浅色 / 2 深色
    @Published var appearance: Int {
        didSet { d.set(appearance, forKey: "pref.appearance") }
    }
    @Published var chatFontSize: Double {
        didSet { d.set(chatFontSize, forKey: "pref.chatFont") }
    }
    @Published var codeFontSize: Double {
        didSet { d.set(codeFontSize, forKey: "pref.codeFont") }
    }
    @Published var maxRounds: Int {
        didSet { d.set(maxRounds, forKey: "pref.maxRounds") }
    }
    /// 模型调用 open_url 时是否自动弹窗
    @Published var autoOpenWeb: Bool {
        didSet { d.set(autoOpenWeb, forKey: "pref.autoWeb") }
    }
    /// 发送消息后是否自动收起键盘
    @Published var dismissAfterSend: Bool {
        didSet { d.set(dismissAfterSend, forKey: "pref.dismissAfterSend") }
    }
    /// 后台保活（静音音频）
    @Published var keepAlive: Bool {
        didSet {
            d.set(keepAlive, forKey: "pref.keepAlive")
            Task { @MainActor in
                if keepAlive { KeepAlive.shared.start() }
                else { KeepAlive.shared.stop() }
            }
        }
    }
    /// 控制台字号
    @Published var consoleFontSize: Double {
        didSet { d.set(consoleFontSize, forKey: "pref.consoleFont") }
    }

    init() {
        appearance = d.object(forKey: "pref.appearance") as? Int ?? 0
        chatFontSize = d.object(forKey: "pref.chatFont") as? Double ?? 16
        codeFontSize = d.object(forKey: "pref.codeFont") as? Double ?? 12.5
        let savedRounds = ToolRounds.configured
        maxRounds = savedRounds
        d.set(savedRounds, forKey: "pref.maxRounds")
        for key in ["dev.maxRounds", "dev.noTools", "dev.singleRound"] { d.removeObject(forKey: key) }
        autoOpenWeb = d.object(forKey: "pref.autoWeb") as? Bool ?? true
        dismissAfterSend = d.object(forKey: "pref.dismissAfterSend") as? Bool ?? true
        consoleFontSize = d.object(forKey: "pref.consoleFont") as? Double ?? 12
        keepAlive = d.object(forKey: "pref.keepAlive") as? Bool ?? false
    }

    var colorScheme: ColorScheme? {
        switch appearance {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }

    func resetAll() {
        appearance = 0
        chatFontSize = 16
        codeFontSize = 12.5
        maxRounds = -1
        autoOpenWeb = true
        dismissAfterSend = true
        consoleFontSize = 12
        keepAlive = false
    }
}

// MARK: - 偏好设置页

@MainActor
struct PreferencesView: View {
    @ObservedObject private var prefs = Prefs.shared
    @ObservedObject private var wallpaper = Wallpaper.shared
    @ObservedObject private var themeStore = ThemeStore.shared
    @State private var previewWallpaper = false
    @State private var wallItem: PhotosPickerItem?
    @EnvironmentObject private var ai: AppState
    @EnvironmentObject private var sideload: SideloadStore

    @State private var confirmClearChat = false
    @State private var confirmClearWork = false
    @State private var workSize = ""

    var body: some View {
        Form {
            Section("壁纸预览") {
                Button { previewWallpaper = true } label: { Label("全屏预览 · 纯壁纸 / 对话效果", systemImage: "viewfinder") }
                    .disabled(wallpaper.image == nil && wallpaper.style == "none")
                    .fullScreenCover(isPresented: $previewWallpaper) { WallpaperPreview() }
            }
            PaletteSettings()
            Section("主题") {
                Picker("界面主题", selection: Binding(
                    get: { themeStore.theme },
                    set: { themeStore.theme = $0 }
                )) {
                    ForEach(AppTheme.allCases) { t in
                        VStack(alignment: .leading) {
                            Text(t.label)
                            Text(t.hint).font(.caption2)
                        }.tag(t)
                    }
                }

                Picker("外观", selection: $prefs.appearance) {
                    Text("跟随系统").tag(0)
                    Text("浅色").tag(1)
                    Text("深色").tag(2)
                }
                .pickerStyle(.segmented)
            }

            Section {
                Picker("动态壁纸", selection: Binding(
                    get: { LiveStyle(rawValue: wallpaper.style) ?? .none },
                    set: { wallpaper.style = $0.rawValue }
                )) {
                    ForEach(LiveStyle.allCases) { s in
                        Label(s.label, systemImage: s.icon).tag(s)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("动态效果")
            } footer: {
                Text("会持续刷新画面，比较耗电。选一个喜欢的；要静态图就用下面的壁纸。")
            }

            Section {
                Button {
                    FilePick.pick([.movie, .gif, .image]) { u in
                        guard let u else { return }
                        _ = wallpaper.setCustom(from: u)
                    }
                } label: {
                    Label("导入 GIF / 视频壁纸", systemImage: "film")
                }

                if let f = wallpaper.customFile {
                    HStack {
                        Text(f.lastPathComponent)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("移除", role: .destructive) {
                            wallpaper.removeCustom()
                        }
                        .font(.footnote)
                    }
                }
            } header: {
                Text("自定义动态壁纸")
            } footer: {
                Text("支持 GIF、MP4、MOV。文件会复制到 App 内，切到后台自动暂停。")
            }

            Section {
                PhotosPicker(selection: $wallItem, matching: .images) {
                    Label(wallpaper.image == nil ? "选择壁纸" : "换一张壁纸",
                          systemImage: "photo.on.rectangle.angled")
                }
                .onChange(of: wallItem) { _, item in
                    guard let item = item else { return }
                    Task {
                        if let d = try? await item.loadTransferable(type: Data.self),
                           let img = UIImage(data: d) {
                            await MainActor.run { wallpaper.style = "none"; wallpaper.set(img) }
                        }
                        await MainActor.run { wallItem = nil }
                    }
                }

                if let img = wallpaper.image {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 150)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onTapGesture { previewWallpaper = true }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("缩放").font(.caption)
                            Spacer()
                            Text(String(format: "%.0f%%", wallpaper.scale * 100))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $wallpaper.scale, in: 0.6...1.6, step: 0.05)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("遮罩").font(.caption)
                            Spacer()
                            Text(String(format: "%.0f%%", wallpaper.dim * 100))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $wallpaper.dim, in: 0...0.95, step: 0.05)
                    }

                    HStack(spacing: 8) {
                        Circle().fill(wallpaper.accent).frame(width: 18, height: 18)
                        Text("提取的主题色").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("移除", role: .destructive) { wallpaper.remove() }
                            .font(.footnote)
                    }
                }
            } header: {
                Text("对话背景")
            } footer: {
                Text("选一张图，App 会自动提取主色作为主题色，并根据明暗调整遮罩。")
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("对话字号")
                        Spacer()
                        Text("\(Int(prefs.chatFontSize)) pt")
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $prefs.chatFontSize, in: 13...22, step: 1)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("控制台字号")
                        Spacer()
                        Text(String(format: "%.1f pt", prefs.consoleFontSize))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $prefs.consoleFontSize, in: 10...18, step: 0.5)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("代码字号")
                        Spacer()
                        Text(String(format: "%.1f pt", prefs.codeFontSize))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $prefs.codeFontSize, in: 10...20, step: 0.5)
                }
            } header: {
                Text("字号")
            }

            Section {
                ToolRoundPicker()
                Toggle("模型打开网页时自动弹窗", isOn: $prefs.autoOpenWeb)
                Toggle("发送后自动收起键盘", isOn: $prefs.dismissAfterSend)
                Toggle("后台保活（播放静音音频）", isOn: $prefs.keepAlive)
            } header: {
                Text("对话行为")
            } footer: {
                Text("""
                0 表示只聊天。5 / 8 轮后自动总结，多个并列调用算一轮。无限制会持续消耗额度，可手动停止。

                后台保活通过播放静音音频让 App 在后台不被挂起，代价是每小时约 2–5% 电量。AI 跑长任务时再开。
                """)
            }

            Section {
                Button(role: .destructive) {
                    confirmClearChat = true
                } label: {
                    Label("清空对话记录", systemImage: "trash")
                }

                Button(role: .destructive) {
                    confirmClearWork = true
                } label: {
                    HStack {
                        Label("清空工作区文件", systemImage: "folder.badge.minus")
                        Spacer()
                        Text(workSize).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("数据")
            }

            Section {
                Button("恢复默认设置") {
                    prefs.resetAll()
                }
            }
        }
        .navigationTitle("偏好设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { measureWork() }
        .alert("清空对话记录？", isPresented: $confirmClearChat) {
            Button("清空", role: .destructive) { ai.clearChat() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清除聊天内容，不影响模型配置与文件。")
        }
        .alert("清空工作区？", isPresented: $confirmClearWork) {
            Button("清空", role: .destructive) { clearWork() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除 work/ 下所有文件，包括生成的网页。不可恢复。")
        }
    }

    private func measureWork() {
        let root = ToolRunnerWorkRoot.url
        var total = 0
        if let en = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in en {
                total += (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            }
        }
        workSize = total > 1024
            ? String(format: "%.1f KB", Double(total) / 1024)
            : "\(total) B"
    }

    private func clearWork() {
        let fm = FileManager.default
        let root = ToolRunnerWorkRoot.url
        if let items = try? fm.contentsOfDirectory(at: root,
                                                   includingPropertiesForKeys: nil) {
            for i in items { try? fm.removeItem(at: i) }
        }
        measureWork()
        ai.append(.system("工作区已清空"))
    }
}
