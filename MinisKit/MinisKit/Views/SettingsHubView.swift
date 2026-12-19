import SwiftUI

// MARK: - 设置总入口
//
// 由 MinisKitApp.swift 抽出到独立文件，方便单独迭代视觉；
// 所有旧入口（模型与密钥、外观、存储、备份、Watch、控制台、编码工具箱、
// 正则、响应式预览、Mock、文件编辑、API 调试、我的、本机引擎、Python 终端、
// 用量、批量、技能、插件、任务、浏览器、关于）全部保留。
// 新增：顶部显眼位置的「工具箱」→ ToolCatalogView()（用 NavigationLink 推入）。

@MainActor
struct SettingsHubView: View {
    @EnvironmentObject var ai: AppState
    @EnvironmentObject var sideload: SideloadStore
    @ObservedObject private var watch = PhoneWatchBridge.shared
    @ObservedObject private var bash = BashKernel.shared
    @ObservedObject private var dsh = DSHMarket.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                modelCard
                toolboxCard

                group("通用") {
                    navRow("paintpalette.fill", [.pink, LumoTheme.violet],
                           "外观与壁纸", nil) { PreferencesView() }
                    rowDivider
                    navRow("internaldrive.fill", [.gray, Color(white: 0.35)],
                           "存储与清理", nil) { StorageView() }
                    rowDivider
                    navRow("externaldrive.badge.timemachine", [LumoTheme.cyan, LumoTheme.blue],
                           "备份与恢复", nil) { BackupView() }
                    rowDivider
                    navRow("applewatch", [.green, LumoTheme.cyan],
                           "Apple Watch", watch.state) { WatchSettingsView() }
                }

                group("工具") {
                    // ViewBuilder 单块上限 10 个，分两组写
                    Group {
                        navRow("terminal.fill", [Color(white: 0.22), Color(white: 0.08)],
                               "控制台", bash.ready ? "bash 已就绪" : "启动中…") { ConsoleView() }
                        rowDivider
                        navRow("shippingbox.fill", [.orange, .pink],
                               "编码工具箱", "Base64 / JWT / 哈希") { CodecToolView() }
                        rowDivider
                        navRow("textformat.abc", [LumoTheme.blue, LumoTheme.indigo],
                               "正则测试", nil) { RegexToolView() }
                        rowDivider
                        navRow("rectangle.on.rectangle", [.teal, LumoTheme.cyan],
                               "响应式预览", nil) { ResponsivePreviewView() }
                        rowDivider
                        navRow("network", [LumoTheme.indigo, LumoTheme.violet],
                               "Mock 服务", nil) { MockServerView() }
                    }
                    Group {
                        rowDivider
                        navRow("doc.text.fill", [.brown, .orange], "文件编辑", nil) { EditorView() }
                        rowDivider
                        navRow("ladybug.fill", [.red, .pink], "API 调试", nil) { APIDebugView() }
                    }
                }

                group("扩展") {
                    Group {
                        navRow("person.crop.circle", [.orange, .pink],
                               "我的（收藏/常用语/日记/习惯）", nil) { PersonalView() }
                        rowDivider
                        navRow("cpu.fill", [.teal, LumoTheme.blue],
                               "本机引擎", "bash · Node · Python") { EngineView() }
                        rowDivider
                        navRow("chevron.left.forwardslash.chevron.right", [.green, LumoTheme.cyan],
                               "Python 终端", "逐行交互") { PythonREPLView() }
                        rowDivider
                        navRow("chart.bar.fill", [.green, LumoTheme.cyan],
                               "用量统计", nil) { UsageView() }
                    }
                    Group {
                        rowDivider
                        navRow("square.stack.3d.up.fill", [LumoTheme.indigo, LumoTheme.violet],
                               "批量处理", nil) { BatchView() }
                        rowDivider
                        navRow("doc.badge.gearshape", [.mint, LumoTheme.cyan],
                               "技能", nil) { SkillsView() }
                        rowDivider
                        navRow("puzzlepiece.extension.fill", [LumoTheme.violet, Color(red: 0.83, green: 0.36, blue: 0.93)],
                               "插件", nil) { PluginHubView() }
                    }
                    Group {
                        rowDivider
                        navRow("list.bullet.rectangle", [LumoTheme.cyan, LumoTheme.blue],
                               "任务与子 Agent", nil) { TasksView() }
                        rowDivider
                        navRow("globe", [LumoTheme.blue, LumoTheme.violet],
                               "内置浏览器", nil) { BrowserView() }
                    }
                }

                group("其他") {
                    navRow("info.circle.fill", [.gray, Color(white: 0.45)],
                           "关于 Lumo", nil) { AboutView() }
                }

                group("关于") {
                    infoRow("工具", "\(ToolRunner.specs.count) 个")
                    rowDivider
                    infoRow("控制台",
                            "\(Console.shared.history.count > 0 ? "内置 · 已用" : "内置")")
                    rowDivider
                    infoRow("证书有效期", "7 天")
                    rowDivider
                    infoRow("版本", Bundle.main.infoDictionary?["CFBundleShortVersionString"]
                        as? String ?? "1.0")
                    rowDivider
                    infoRow("依赖", "无第三方")
                }

                footer
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 34)
        }
        .background {
            LumoAuraBackground().ignoresSafeArea()
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: 顶部卡片

    /// 模型与密钥：旧入口，升级为光感主卡
    private var modelCard: some View {
        NavigationLink {
            SettingsView()
        } label: {
            HStack(spacing: 13) {
                LumoIconTile(symbol: "brain.head.profile",
                             gradient: [LumoTheme.blue, LumoTheme.violet], size: 46)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("模型与密钥")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        LumoPill(text: "AI", icon: "sparkles")
                    }
                    Text(ai.current.map { "\($0.name) · \($0.model)" } ?? "未配置，点这里添加模型")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 24, tint: LumoTheme.violet)
        }
        .buttonStyle(LumoPressStyle(scale: 0.985))
        .accessibilityLabel("模型与密钥")
        .accessibilityHint("打开模型与密钥设置")
        .lumoAppear()
    }

    /// 工具箱：显眼位置的独立入口 → ToolCatalogView()
    private var toolboxCard: some View {
        NavigationLink {
            ToolCatalogView()
        } label: {
            HStack(spacing: 13) {
                LumoIconTile(symbol: "wrench.and.screwdriver.fill",
                             gradient: [LumoTheme.blue, LumoTheme.violet], size: 46)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("工具箱")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        LumoPill(text: "工具目录", icon: "square.grid.2x2.fill")
                    }
                    Text("\(ToolRunner.specs.count) 个内置工具 · 查看说明与参数")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LumoTheme.violet.opacity(0.75))
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 24, tint: LumoTheme.violet)
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(LumoTheme.gradient,
                                  lineWidth: 1.1)
                    .opacity(scheme == .dark ? 0.75 : 0.55)
            }
        }
        .buttonStyle(LumoPressStyle(scale: 0.985))
        .accessibilityLabel("工具箱")
        .accessibilityHint("打开工具目录")
        .lumoAppear(delay: 0.04)
    }

    private var footer: some View {
        VStack(spacing: 4) {
            Text("Lumo · 本机 AI 工作台")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text("无第三方依赖 · 数据都在本机")
                .font(.system(size: 10))
                .foregroundStyle(.quaternary)
        }
        .padding(.top, 8)
        .lumoAppear(delay: 0.12)
    }

    // MARK: 分组与行

    private func group<Content: View>(_ title: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: title)
            VStack(spacing: 0) {
                content()
            }
            .lumoCard(radius: 22, elevated: true)
            .lumoAppear(delay: 0.08)
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(scheme == .dark ? 0.09 : 0.065))
            .frame(height: 0.6)
            .padding(.leading, 57)
    }

    private func navRow<D: View>(_ sys: String, _ colors: [Color], _ title: String,
                                 _ sub: String? = nil,
                                 @ViewBuilder dest: @escaping () -> D) -> some View {
        NavigationLink {
            dest()
        } label: {
            HubRowLabel(symbol: sys, colors: colors, title: title, sub: sub)
        }
        .buttonStyle(LumoPressStyle(scale: 0.99))
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
                .font(.subheadline)
            Spacer()
            Text(v)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }
}

// MARK: - 行内容

private struct HubRowLabel: View {
    let symbol: String
    let colors: [Color]
    let title: String
    let sub: String?

    var body: some View {
        HStack(spacing: 12) {
            LumoIconTile(symbol: symbol, gradient: colors, size: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let sub, !sub.isEmpty {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}
