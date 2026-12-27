import SwiftUI

// MARK: - 设置总入口
//
// 由 MinisKitApp.swift 抽出到独立文件，方便单独迭代视觉。
// 所有旧入口（模型与密钥、外观、存储、备份、Watch、控制台、编码工具箱、
// 正则、响应式预览、Mock、工作区、API 调试、我的、本机引擎、Python 终端、
// 用量、批量、技能、插件、任务、浏览器、关于）全部保留。
// 新布局：顶部一张主卡（模型与密钥 + 工具箱 → ToolCatalogView()），
// 一张常用页面快捷条（工作区 / 控制台 / 任务 / 工具箱），其余按组收进分组卡，
// 每张卡里的行共用分隔线，避免重复卡片。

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
            VStack(spacing: 16) {
                hero
                // 清晰流畅模式：默认开启，放在最上面做显眼入口，随时可切回原画质
                PrivateRuntimeLinks()
                LumoCrispCard()
                quickGrid

                if ThemeStore.shared.theme == .standard {
                    Button { ThemeStore.shared.theme = .workbench } label: {
                        HStack(spacing:12) {
                            Image(systemName:"rectangle.split.2x1").font(.title3)
                            VStack(alignment:.leading,spacing:3) {
                                Text("电脑工作台").font(.headline).foregroundStyle(.primary)
                                Text("横屏分栏 · 文件预览 · 快速切换").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(); Image(systemName:"arrow.up.right")
                        }.padding(15).lumoCard(radius:16)
                    }.buttonStyle(.plain)
                }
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
                    navRow("lock.shield.fill", [LumoTheme.indigo, LumoTheme.violet],
                           "执行环境和隐私", privacySummary) { ExecutionEnvironmentView() }
                    rowDivider
                    navRow("applewatch", [.green, LumoTheme.cyan],
                           "Apple Watch", watch.state) { WatchSettingsView() }
                }

                group("工具") {
                    navRow("terminal.fill", [.teal, .indigo], "iSH · Alpine Linux", "真机启动自检 · 独立共享目录") { AlpineTerminalView() }
                    rowDivider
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
                    }
                    Group {
                        rowDivider
                        navRow("network", [LumoTheme.indigo, LumoTheme.violet],
                               "Mock 服务", nil) { MockServerView() }
                        rowDivider
                        navRow("doc.text.fill", [.brown, .orange],
                               "工作区", "编辑 · 预览 · 运行") { EditorView() }
                        rowDivider
                        navRow("scroll.fill", [.green, LumoTheme.cyan],
                               "脚本", "scripts/ · py / js / sh 运行 · html / css 预览") { ScriptsView() }
                        rowDivider
                        navRow("ladybug.fill", [.red, .pink], "API 调试", nil) { APIDebugView() }
                    }
                }

                group("扩展") {
                    Group {
                        navRow("person.crop.circle", [.orange, .pink],
                               "我的", "收藏 / 常用语 / 日记 / 习惯") { PersonalView() }
                        rowDivider
                        navRow("cpu.fill", [.teal, LumoTheme.blue],
                               "本机引擎", "bash · Node · Python") { EngineView() }
                        rowDivider
                        navRow("pawprint.fill", [LumoTheme.violet, LumoTheme.blue],
                               "桌宠", "角色 · 语音 · 画中画") { DesktopPetSettingsView() }
                        rowDivider
                        navRow("chevron.left.forwardslash.chevron.right", [.green, LumoTheme.cyan],
                               "Python 终端", "逐行交互") { PythonREPLView() }
                        rowDivider
                        navRow("chart.bar.fill", [.green, LumoTheme.cyan],
                               "用量统计", nil) { UsageView() }
                        rowDivider
                        navRow("square.stack.3d.up.fill", [LumoTheme.indigo, LumoTheme.violet],
                               "批量处理", nil) { BatchView() }
                    }
                    Group {
                        rowDivider
                        navRow("doc.badge.gearshape", [.mint, LumoTheme.cyan],
                               "技能", nil) { SkillsView() }
                        rowDivider
                        navRow("puzzlepiece.extension.fill",
                               [LumoTheme.violet, Color(red: 0.83, green: 0.36, blue: 0.93)],
                               "插件", nil) { PluginHubView() }
                        rowDivider
                        navRow("list.bullet.rectangle", [LumoTheme.cyan, LumoTheme.blue],
                               "任务与子 Agent", "子 Agent / 记忆 / 技能") { TasksView() }
                        rowDivider
                        navRow("globe", [LumoTheme.blue, LumoTheme.violet],
                               "内置浏览器", nil) { BrowserView() }
                    }
                }

                group("关于") {
                    Group {
                        navRow("info.circle.fill", [.gray, Color(white: 0.45)],
                               "关于 Lumo", nil) { AboutView() }
                        rowDivider
                        infoRow("内置工具", "\(ToolRunner.specs.count) 个")
                        rowDivider
                        infoRow("控制台",
                                Console.shared.history.isEmpty ? "内置解释器 · bash" : "内置解释器 · 已用")
                    }
                    Group {
                        rowDivider
                        infoRow("证书有效期", "7 天")
                        rowDivider
                        infoRow("版本", Bundle.main.infoDictionary?["CFBundleShortVersionString"]
                            as? String ?? "1.0")
                        rowDivider
                        infoRow("依赖", "无第三方")
                    }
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

    // MARK: 顶部主卡

    /// 模型与密钥 + 工具箱：一张主卡两行，避免顶部堆两张几乎一样的卡片
    private var hero: some View {
        VStack(spacing: 0) {
            NavigationLink {
                SettingsView()
            } label: {
                HeroRow(symbol: "brain.head.profile",
                        colors: [LumoTheme.blue, LumoTheme.violet],
                        title: "模型与密钥",
                        pill: "AI",
                        pillIcon: "sparkles",
                        detail: ai.current.map { "\($0.name) · \($0.model)" }
                            ?? "未配置，点这里添加模型")
            }
            .buttonStyle(LumoPressStyle(scale: 0.99))
            .accessibilityLabel("模型与密钥")
            .accessibilityHint("打开模型与密钥设置")

            LumoRowDivider(leading: 72)

            NavigationLink {
                ToolCatalogView()
            } label: {
                HeroRow(symbol: "wrench.and.screwdriver.fill",
                        colors: [LumoTheme.blue, LumoTheme.violet],
                        title: "工具箱",
                        pill: "工具目录",
                        pillIcon: "square.grid.2x2.fill",
                        detail: "\(ToolRunner.specs.count) 个内置工具 · 查看说明与参数",
                        chevronTint: LumoTheme.violet)
            }
            .buttonStyle(LumoPressStyle(scale: 0.99))
            .accessibilityLabel("工具箱")
            .accessibilityHint("打开工具目录")
        }
        .lumoCard(radius: 24, tint: LumoTheme.violet)
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(LumoTheme.gradient, lineWidth: 1.0)
                .opacity(scheme == .dark ? 0.62 : 0.42)
        }
        .lumoAppear()
    }

    // MARK: 常用页面快捷条

    private var quickGrid: some View {
        HStack(spacing: 0) {
            quickLink(symbol: "folder.fill",
                      colors: [LumoTheme.blue, LumoTheme.violet],
                      title: "工作区") { EditorView() }
            quickLink(symbol: "terminal.fill",
                      colors: [Color(white: 0.30), Color(white: 0.12)],
                      title: "控制台") { ConsoleView() }
            quickLink(symbol: "square.stack.3d.up.fill",
                      colors: [LumoTheme.indigo, LumoTheme.violet],
                      title: "任务") { TasksView() }
            quickLink(symbol: "wrench.and.screwdriver.fill",
                      colors: [LumoTheme.cyan, LumoTheme.blue],
                      title: "工具箱") { ToolCatalogView() }
        }
        .padding(.vertical, 12)
        .lumoCard(radius: 22)
        .lumoAppear(delay: 0.03)
    }

    private func quickLink<D: View>(symbol: String, colors: [Color], title: String,
                                    @ViewBuilder dest: @escaping () -> D) -> some View {
        NavigationLink {
            dest()
        } label: {
            VStack(spacing: 7) {
                LumoIconTile(symbol: symbol, gradient: colors, size: 34)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(LumoPressStyle(scale: 0.94))
        .accessibilityLabel(title)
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
        LumoRowDivider(leading: 57)
    }

    /// 设置首页的副标题：按真实开关状态显示，不写死。
    private var privacySummary: String {
        let level = ToolAccess.labels.indices.contains(ToolAccess.level)
            ? ToolAccess.labels[ToolAccess.level] : "标准"
        let keep = UserDefaults.standard.bool(forKey: "pref.keepAlive")
        return "\(level)权限 · 后台保活\(keep ? "已开" : "未开") · 权限状态"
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
        HStack(spacing: 12) {
            Text(k)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(v)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }
}

// MARK: - 顶部主卡行

private struct HeroRow: View {
    let symbol: String
    let colors: [Color]
    let title: String
    let pill: String
    let pillIcon: String
    let detail: String
    var chevronTint: Color? = nil

    var body: some View {
        HStack(spacing: 13) {
            LumoIconTile(symbol: symbol, gradient: colors, size: 44)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    LumoPill(text: pill, icon: pillIcon)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(chevronTint ?? Color.secondary.opacity(0.7))
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - 分组行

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
