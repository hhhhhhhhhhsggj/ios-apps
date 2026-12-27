//
//  GuestKitTerminal.swift
//  MinisKit · GuestKit（可选私有源码入口）
//
//  本文件由 MinisKit 项目自行编写，随 MinisKit 按其自身许可证发布；不含、不复制
//  SwiptermKit / Swipterm 的任何源码。上游包为 GPL-3.0-or-later 并带附加命名约束
//  （衍生作品不得使用其名称或暗示关联），所以界面一律自称 GuestKit，只在「依赖说明」里
//  为了让你能加对依赖而写出包名。
//
//  对外只有：@MainActor struct GuestKitTerminal: View { init() }，需放在 NavigationStack 下。
//  真实引擎分支（import SwiptermKit && LUMO_GUESTKIT）走 Core/GuestKitSession.swift 里的真会话；
//  其余构建只显示缺依赖说明，不编译任何引擎相关代码。
//
//  终端本体是自写的：屏幕模型在 Core/GuestKitSession.swift（GuestKitVT），这里只负责
//  UIKit 绘制、软键盘 / 硬件键盘输入（Ctrl-C 等控制键）、回看滚动、尺寸同步和粘贴。
//

import SwiftUI
import UIKit

// MARK: - 对外入口

@MainActor struct GuestKitTerminal: View {
    @AppStorage("pref.permLevel") private var permission = 1
    init() {}

    var body: some View {
        #if canImport(SwiptermKit) && LUMO_GUESTKIT
        if permission == 2 {
            GuestKitTerminalLive()
        } else {
            ContentUnavailableView("需要完全权限",systemImage:"lock.shield",description:Text("请先在工具箱调整权限。"))
        }
        #else
        GuestKitDependencyNotice()
        #endif
    }
}

// MARK: - 缺依赖说明（两种构建都有）

struct GuestKitDependencyNotice: View {
    private var snippet: String {
        let info = GuestKitEngineInfo.self
        return """
        packages:
          SwiptermKit:
            url: \(info.packageURL)
            revision: \(info.pinnedRevision)   # 对应 exactVersion: \(info.pinnedVersion)，二选一

        targets:
          MinisKit:
            dependencies:
              - package: SwiptermKit
                product: SwiptermKit
            settings:
              configs:
                Debug:
                  SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) DEBUG LUMO_GUESTKIT"
                Release:
                  SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) LUMO_GUESTKIT"
        """
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("GuestKit 终端未接入真实引擎", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Text(verbatim: GuestKitEngineInfo.requirementSummary)
                    .font(.callout)
                Text("这个构建里没有编译任何虚拟机代码，界面只剩这段说明；没有占位启动、没有降级模拟。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Text("project-guest.yml 里已经写好这一段（普通 project.yml 故意没有）；要在别的工程里加就照抄：")
                    .font(.subheadline.bold())
                Text(verbatim: snippet)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(Color(white: 0.9))

                VStack(alignment: .leading, spacing: 6) {
                    Text("要点").font(.subheadline.bold())
                    Text("· 上游包用 swift-tools-version 6.2，需要支持它的 Xcode（26 及以上）。")
                    Text("· 包自身会通过 SwiftPM 下载预编译的 LibSwipterm.xcframework（并在编译产物里带 initramfs 资源），链接 libarchive、z；交付目录里不放任何二进制。")
                    Text("· 二进制资产随标签指向的 release 走（xcframework 不进仓库）。本实现钉的 0.2.2026122101 的两个资产在 2026-12-25 实测 HTTP 200；若将来被撤下，SwiftPM 解析会失败，此时按 Tests/GuestKit/README.md 的「重新钉版本」流程核对，不要改代码凑合。")
                    Text("· 不加 LUMO_GUESTKIT 时 canImport 成功也不会启用真实引擎；连包都没加时走另一条提示。")
                    Text("· 许可：上游是 GPL-3.0-or-later 加附加命名约束；一旦链接进 App 分发，整个 App 的分发条款要按 GPLv3 兼容方式处理，详见 Tests/GuestKit/README.md。")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(18)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("GuestKit 终端")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if canImport(SwiptermKit) && LUMO_GUESTKIT

import SwiptermKit

// MARK: - 真实引擎分支的界面

@MainActor private struct GuestKitTerminalLive: View {
    @ObservedObject private var session = GuestKitSession.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var focusTicket = 0
    @State private var showsInfo = false
    @State private var showsRootPicker = false
    @State private var importMessage = ""
    @AppStorage(GuestKitConfiguration.autoStartKey) private var autoStart = false

    var body: some View {
        VStack(spacing: 0) {
            statusStrip
            Divider()
            content
        }
        .background(Color(.systemBackground))
        .navigationTitle("GuestKit 终端")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsInfo) {
            GuestKitInfoSheet(session: session)
        }
        .sheet(isPresented: $showsRootPicker) {
            FolderDocumentPicker { url in
                guard let url else { return }
                Task { @MainActor in
                    importMessage = await session.importRoot(from: url)
                }
            }
            .ignoresSafeArea()
        }
        .alert("根镜像导入", isPresented: Binding(get: { !importMessage.isEmpty }, set: { if !$0 { importMessage = "" } })) {
            Button("好", role: .cancel) { importMessage = "" }
        } message: { Text(importMessage) }
        .onDisappear {
            session.detachOutput()
        }
    }

    // MARK: 顶部状态条

    private var statusStrip: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(indicatorColor)
                .frame(width: 8, height: 8)
            Text(verbatim: statusText)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if session.phase.isReady {
                Button {
                    focusTicket += 1
                } label: {
                    Image(systemName: "keyboard")
                }
                .accessibilityLabel("唤起键盘")
            }
            if session.phase.isTransitioning || session.phase.isReady {
                Button(role: .destructive) {
                    Task { await session.shutdown() }
                } label: {
                    Image(systemName: "power")
                }
                .accessibilityLabel("关机")
            }
            Button {
                showsInfo = true
            } label: {
                Image(systemName: "info.circle")
            }
            .accessibilityLabel("引擎信息与启动日志")
        }
        .font(.body)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 0.08, green: 0.09, blue: 0.11))
    }

    private var indicatorColor: Color {
        switch session.phase {
        case .ready: return session.shell == .running ? .green : .yellow
        case .failed: return .red
        case .preparing, .booting: return .orange
        case .idle, .stopped, .unavailable: return .gray
        }
    }

    private var statusText: String {
        switch session.phase {
        case .idle:
            return "未启动"
        case .preparing:
            return "定位根镜像…"
        case .booting(let step):
            return step
        case .ready:
            switch session.shell {
            case .running:
                return session.isSuspendedInBackground ? "已暂停（后台）" : "已连接"
            case .exited(let description): return "会话已结束（\(description)）"
            case .none: return "已就绪"
            }
        case .stopped(let message):
            return message
        case .failed(let message):
            return "启动失败：" + message.split(separator: "\n").first.map(String.init).orEmpty
        case .unavailable(let message):
            return message
        }
    }

    // MARK: 主体

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .ready:
            ZStack(alignment: .bottom) {
                GuestKitSurfaceView(session: session, focusTicket: focusTicket)
                if case let .exited(description) = session.shell {
                    shellExitedBanner(description)
                }
            }
        case .idle:
            startPanel
        case .preparing, .booting:
            bootPanel
        case .stopped(let message):
            messagePanel(
                title: "已关机",
                message: message,
                actionTitle: "重新启动",
                action: { session.start() }
            )
        case .failed(let message):
            messagePanel(
                title: "启动失败",
                message: message,
                actionTitle: "重试",
                action: { session.start() }
            )
        case .unavailable(let message):
            messagePanel(title: "未接入引擎", message: message, actionTitle: nil, action: nil)
        }
    }

    private func shellExitedBanner(_ description: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal")
            Text(verbatim: "登录会话已结束（\(description)）")
                .font(.caption)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("重新打开") { session.reopenShell() }
                .font(.caption.bold())
                .buttonStyle(.borderedProminent)
            Button("关机", role: .destructive) {
                Task { await session.shutdown() }
            }
            .font(.caption)
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var startPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("GuestKit 增强终端", systemImage: "cpu")
                    .font(.headline)
                    .foregroundStyle(Color(uiColor: .label))
                Text("内置 ARM64 Linux · 默认解释执行，支持可选 JIT。")
                    .font(.callout)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))

                GuestJITOptions(session: session)
                Toggle("打开应用后自动启动 Linux", isOn: $autoStart)
                    .tint(LumoTheme.violet)
                    .disabled(session.phase.isTransitioning)
                infoCard("内置 Linux 镜像", "首次启动会从 App 资源自动安装 Alpine 3.21.3 根镜像并使用原生 ARM64 内核；你也可以通过下方按钮导入自己的完整镜像目录。")
                infoCard("根镜像目录", GuestKitRootLocator.defaultRoot.path)
                infoCard("引擎要求", "根目录包含 swipterm.json（version = 2）和可写 root.ext4。App 内置 Alpine 镜像使用随 GuestKit 引擎链接的原生 ARM64 内核，通常不需要镜像内再装内核；也可以导入自己的完整根目录。不能直接选择裸 ext4 文件或单独的 Image。")
                infoCard("资源与上限", "\(GuestKitConfiguration.resourcePolicyNote) 本 App 自己的上限：回看 \(GuestKitVT.scrollbackLimit) 行、单次启动日志 32 KiB、挂起输出 64 KiB、就绪等待 \(session.configuration.readyTimeoutSeconds) 秒。")
                infoCard("启动方式", "不运行镜像自带的 init，由客户机代理直接开登录会话（最稳）；账户 \(session.configuration.userName)。若镜像本身可正常开机，可在配置里改成运行 /sbin/init。")
                infoCard("前台 / 后台", "退到后台先冻结 vCPU（不丢会话）；超过 \(session.configuration.backgroundStopSeconds) 秒还在后台就自动关机释放内存，回前台即恢复。")
                infoCard("卸载", "「引擎信息」面板里可以一键卸载：先关机，再删除本 App 沙盒 GuestKit 目录里的根镜像，并清空日志。")

                Button {
                    showsRootPicker = true
                } label: {
                    Label("导入根镜像目录", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(session.phase.isTransitioning || session.isEngineRunning)

                Button {
                    session.start()
                } label: {
                    Label("启动引擎", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Text("不下载镜像、不写客户机文件系统、不做调试/配对/注入，也不管理本 App 之外的进程。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(18)
        }
    }

    private var bootPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ProgressView()
                if case let .booting(step) = session.phase {
                    Text(verbatim: step).font(.callout)
                } else {
                    Text("正在定位根镜像…").font(.callout)
                }
            }
            ScrollView {
                Text(verbatim: session.bootLog.isEmpty ? "等待引擎输出…" : session.bootLog)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(white: 0.82))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .padding(10)
            .background(Color(red: 0.09, green: 0.10, blue: 0.12), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(16)
    }

    private func messagePanel(title: String, message: String, actionTitle: String?, action: (() -> Void)?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(verbatim: title).font(.headline)
                Text(verbatim: message)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let actionTitle, let action {
                    Button(action: action) {
                        Label(actionTitle, systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                if !session.bootLog.isEmpty {
                    Text("启动日志").font(.subheadline.bold())
                    Text(verbatim: session.bootLog)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(white: 0.8))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                        .background(Color(red: 0.09, green: 0.10, blue: 0.12), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(18)
        }
    }

    private func infoCard(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(.caption.bold())
                .foregroundStyle(Color(uiColor: .secondaryLabel))
            Text(verbatim: detail)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color(uiColor: .label))
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
    }
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}

@MainActor private struct GuestJITOptions: View {
    @ObservedObject var session: GuestKitSession
    @AppStorage("guestkit.preferJIT") private var preferred = false
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle("使用 JIT 加速", isOn: Binding(get: { preferred }, set: { value in
                preferred = value
                session.requestJIT(value)
            }))
            Text(session.jitStatus).font(.callout.bold()).textSelection(.enabled)
            if preferred {
                Text("开关只记录偏好。请先用兼容的外部应用为本次 Lumo 进程开启 JIT，再点下方按钮。重开 Lumo 可能需要重新授权。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("检查并启用 JIT") { session.requestJIT(true) }.buttonStyle(.bordered)
            }
        }.disabled(session.preparingJIT || session.phase.isTransitioning || session.commandRunning)
    }
}

// MARK: - 信息面板

@MainActor private struct GuestKitInfoSheet: View {
    @ObservedObject var session: GuestKitSession
    @Environment(\.dismiss) private var dismiss
    @State private var copiesAll = false
    @State private var showsUninstallConfirm = false
    @State private var showsUninstallResult = false
    @State private var uninstallMessage = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    row("引擎状态", GuestKitEngineInfo.requirementSummary)
                    row("阶段", phaseText)
                    row("根镜像里的内核", session.installedKernels.isEmpty ? "—（未启动，或引擎没列出）" : session.installedKernels.joined(separator: "、"))
                    row("根镜像", session.rootPath ?? "—")
                    row("上游包", "\(GuestKitEngineInfo.packageURL)\n@ \(GuestKitEngineInfo.pinnedVersion)（\(GuestKitEngineInfo.pinnedRevision)）")
                    row("内存 / vCPU", GuestKitConfiguration.resourcePolicyNote)
                    row("本 App 自己的上限", "回看 \(GuestKitVT.scrollbackLimit) 行、启动日志 32 KiB、未接管输出 64 KiB、就绪等待 \(session.configuration.readyTimeoutSeconds) 秒")
                    row("初始化方式", session.configuration.initMode == .system ? "运行镜像 /sbin/init" : "不运行镜像 init（直接登录）")
                    row("后台策略", "退到后台：suspend 冻住 vCPU；超过 \(session.configuration.backgroundStopSeconds) 秒仍在后台：自动关机释放内存。回前台恢复。")
                    GuestJITOptions(session: session)
                    Toggle("打开应用后自动启动 Linux", isOn: Binding(get: { UserDefaults.standard.bool(forKey: GuestKitConfiguration.autoStartKey) }, set: { UserDefaults.standard.set($0, forKey: GuestKitConfiguration.autoStartKey) }))
                    row("许可", "上游包为 GPL-3.0-or-later 并带附加命名约束；本界面只做事实性引用。")

                    if !session.searchedRoots.isEmpty {
                        Text("查过的根目录")
                            .font(.subheadline.bold())
                        Text(verbatim: GuestKitRootLocator.report(
                            candidates: session.searchedRoots.map { URL(fileURLWithPath: $0, isDirectory: true) },
                            installed: { LinuxRootImage.isInstalled(at: $0) }
                        ))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                    }

                    Text("卸载根镜像")
                        .font(.subheadline.bold())
                    Text(verbatim: uninstallExplanation)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(role: .destructive) {
                        showsUninstallConfirm = true
                    } label: {
                        Label("卸载根镜像并释放引擎", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .disabled(session.phase.isTransitioning)

                    HStack {
                        Text("启动日志").font(.subheadline.bold())
                        Spacer()
                        Button("复制日志") {
                            UIPasteboard.general.string = session.bootLog
                            copiesAll = true
                        }
                        .font(.caption)
                    }
                    Text(verbatim: session.bootLog.isEmpty ? "（还没有日志）" : session.bootLog)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(18)
            }
            .navigationTitle("GuestKit 引擎信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("已复制", isPresented: $copiesAll) {
                Button("好", role: .cancel) {}
            }
            .confirmationDialog("确定卸载根镜像？", isPresented: $showsUninstallConfirm, titleVisibility: .visible) {
                Button("卸载（先关机再删除目录）", role: .destructive) {
                    Task { @MainActor in
                        uninstallMessage = await session.uninstallRoot() ?? "已卸载根镜像，引擎已关机释放。"
                        showsUninstallResult = true
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删除本 App 沙盒 GuestKit 目录内的根镜像，不可撤销。")
            }
            .alert("卸载结果", isPresented: $showsUninstallResult) {
                Button("好", role: .cancel) {}
            } message: {
                Text(verbatim: uninstallMessage)
            }
        }
    }

    /// 卸载说明里的路径串单独算好，避免在 SwiftUI 的本地化字符串插值里再套字符串字面量。
    private var uninstallExplanation: String {
        let targets = GuestKitRootLocator.canonicalRoots.map { $0.path }.joined(separator: " 与 ")
        return "会先关机，再删除本 App 沙盒里 " + targets + " 中已存在的目录，并清空本页状态与日志。环境变量或 UserDefaults 指向的外部路径不会删。删除前请确认里面没有你还要保留的数据；本操作不可撤销。"
    }

    private var phaseText: String {
        switch session.phase {
        case .idle: return "未启动"
        case .preparing: return "定位根镜像"
        case .booting(let step): return step
        case .ready: return session.shell == .running ? "运行中" : "已就绪（会话未运行）"
        case .stopped(let message): return "已停止：\(message)"
        case .failed(let message): return "失败：\(message)"
        case .unavailable(let message): return message
        }
    }

    private func row(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text(verbatim: detail)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - SwiftUI ↔ UIKit 桥

private struct GuestKitSurfaceView: UIViewRepresentable {
    @ObservedObject var session: GuestKitSession
    let focusTicket: Int

    final class Coordinator {
        var lastFocusTicket = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> GuestKitTerminalSurface {
        let surface = GuestKitTerminalSurface()
        surface.onInput = { [weak session] data in session?.send(data) }
        surface.onResize = { [weak session] columns, rows in
            session?.resize(columns: Int(columns), rows: Int(rows))
        }
        surface.onInterrupt = { [weak session] in session?.interrupt() }
        return surface
    }

    func updateUIView(_ surface: GuestKitTerminalSurface, context: Context) {
        // 界面每次刷新都重新挂一次输出回调：顺便把没接管前的挂起输出补上（有上限）。
        session.attachOutput { [weak surface] data in surface?.feed(data) }
        if context.coordinator.lastFocusTicket != focusTicket {
            context.coordinator.lastFocusTicket = focusTicket
            if focusTicket > 0, !surface.isFirstResponder {
                surface.becomeFirstResponder()
            }
        }
    }

    static func dismantleUIView(_ surface: GuestKitTerminalSurface, coordinator: Coordinator) {
        GuestKitSession.shared.detachOutput()
    }
}

// MARK: - UIKit 终端视图

/// 自写终端视图：Core/GuestKitSession.swift 的 GuestKitVT 负责解析，这里负责绘制和输入。
/// 输入路径：
///   · 软键盘：UIKeyInput.insertText / deleteBackward（"Ctrl" 键锁存后把下一个字符转控制字节）。
///   · 硬件键盘：pressesBegan 里识别 Esc/Tab/方向键/Home/End/PageUp/PageDown，Ctrl+字母转 0x01–0x1A，
///     Alt 作 ESC 前缀；Cmd 组合键不拦截，留给系统（粘贴等）。
///   · 快捷键条：Esc、Tab、Ctrl、⌃C、⌃D、⌃Z、⌃L、方向键、粘贴（有 bracketed paste 时自动包起来）。
final class GuestKitTerminalSurface: UIView, UIKeyInput {
    let vt = GuestKitVT(columns: 80, rows: 24)

    /// 回写给客户机的字节（键盘、按钮、DSR/DA 应答都走这里）。
    var onInput: ((Data) -> Void)?
    /// 中断键（⌃C 按钮）走会话的 interrupt()：先写 0x03 到客户机 PTY，必要时再补 SIGINT。
    /// 为 nil 时退回直接写 0x03。
    var onInterrupt: (() -> Void)?
    /// 终端尺寸变化（列、行），由会话同步给客户机 PTY。
    var onResize: ((UInt16, UInt16) -> Void)?

    // UIKeyInput 继承 UITextInputTraits，这些是可选项：关掉自动大写和纠错，终端才不乱改输入。
    @objc var autocapitalizationType: UITextAutocapitalizationType = .none
    @objc var autocorrectionType: UITextAutocorrectionType = .no
    @objc var spellCheckingType: UITextSpellCheckingType = .no

    private let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private lazy var boldFont = UIFont.monospacedSystemFont(ofSize: 12, weight: .bold)
    private var cellSize = CGSize(width: 7.2, height: 15)
    private var metricsComputed = false
    private let textInsets = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
    private var scrollOffset = 0
    private var panStartOffset = 0
    private var ctrlLatched = false
    private weak var ctrlButton: UIButton?
    private lazy var keyBar: UIView = self.makeKeyBar()
    private var pendingFeed = Data()
    private var feedScheduled = false

    // MARK: 生命周期

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Self.defaultBackground
        isOpaque = true
        contentMode = .redraw
        isMultipleTouchEnabled = false
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        vt.onResponse = { [weak self] data in self?.emit(data) }
    }

    required init?(coder: NSCoder) {
        fatalError("GuestKitTerminalSurface 只在代码里创建")
    }

    override var canBecomeFirstResponder: Bool { true }
    override var inputAccessoryView: UIView? { keyBar }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateMetricsIfNeeded()
        let width = bounds.width - textInsets.left - textInsets.right
        let height = bounds.height - textInsets.top - textInsets.bottom
        guard width > 0, height > 0 else { return }
        let columns = min(
            max(Int(width / cellSize.width), GuestKitConfiguration.columnRange.lowerBound),
            GuestKitConfiguration.columnRange.upperBound
        )
        let rows = min(
            max(Int(height / cellSize.height), GuestKitConfiguration.rowRange.lowerBound),
            GuestKitConfiguration.rowRange.upperBound
        )
        if columns != vt.columns || rows != vt.rows {
            vt.resize(columns: columns, rows: rows)
            onResize?(UInt16(columns), UInt16(rows))
            setNeedsDisplay()
        }
    }

    private func updateMetricsIfNeeded() {
        guard !metricsComputed else { return }
        metricsComputed = true
        let sample = NSAttributedString(string: "M", attributes: [.font: font])
        let advance = ceil(sample.size().width)
        cellSize = CGSize(width: max(advance, 5), height: ceil(font.lineHeight) + 1)
    }

    private var visibleRows: Int {
        max(1, Int((bounds.height - textInsets.top - textInsets.bottom) / cellSize.height))
    }

    // MARK: 引擎输出

    func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        pendingFeed.append(data)
        // 高频日志只在下一次主线程 runloop 合并绘制，避免每个 stdout 包都触发完整终端重绘。
        guard !feedScheduled else { return }
        feedScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let batch = self.pendingFeed
            self.pendingFeed = Data()
            self.feedScheduled = false
            self.vt.feed(batch)
            self.setNeedsDisplay()
        }
    }

    // MARK: 绘制

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(Self.defaultBackground.cgColor)
        context.fill(bounds)

        let viewRows = visibleRows
        let total = vt.totalLines
        let maxOffset = max(0, total - viewRows)
        let offset = min(max(scrollOffset, 0), maxOffset)
        let firstLine = total - viewRows - offset
        let cursorLine = vt.scrollback.count + vt.cursorRow

        for viewRow in 0..<viewRows {
            let lineIndex = firstLine + viewRow
            guard let cells = vt.line(at: lineIndex) else { continue }
            let y = textInsets.top + CGFloat(viewRow) * cellSize.height
            let showsCursor = offset == 0 && vt.cursorVisible && lineIndex == cursorLine
            drawLine(cells, origin: CGPoint(x: textInsets.left, y: y), showsCursor: showsCursor)
        }
    }

    private func drawLine(_ cells: [GuestKitCell], origin: CGPoint, showsCursor: Bool) {
        var end = cells.count
        while end > 0 && cells[end - 1].isBlank { end -= 1 }
        if showsCursor { end = max(end, min(vt.cursorColumn + 1, cells.count)) }

        var column = 0
        while column < end {
            let cell = cells[column]
            if cell.isContinuation {
                column += 1
                continue
            }
            let attributes = cell.attributes
            let startColumn = column
            var cursor = column
            var text = ""
            while cursor < end {
                let next = cells[cursor]
                if next.isContinuation || next.attributes != attributes { break }
                guard let scalar = next.scalar else {
                    text.append(" ")
                    cursor += 1
                    continue
                }
                if guestKitScalarWidth(scalar) != 1 { break }
                text.unicodeScalars.append(scalar)
                cursor += 1
            }
            if !text.isEmpty {
                drawText(text, attributes: attributes, at: CGPoint(x: origin.x + CGFloat(startColumn) * cellSize.width, y: origin.y))
                column = cursor
                continue
            }
            if let scalar = cell.scalar {
                var single = ""
                single.unicodeScalars.append(scalar)
                drawText(single, attributes: attributes, at: CGPoint(x: origin.x + CGFloat(column) * cellSize.width, y: origin.y))
                column += max(1, guestKitScalarWidth(scalar))
            } else {
                column += 1
            }
        }

        if showsCursor {
            let columnIndex = min(max(vt.cursorColumn, 0), max(cells.count - 1, 0))
            let x = origin.x + CGFloat(columnIndex) * cellSize.width
            context()?.setFillColor(Self.cursorColor.cgColor)
            context()?.fill(CGRect(x: x, y: origin.y + cellSize.height - 2, width: cellSize.width, height: 2))
        }
    }

    private func context() -> CGContext? {
        UIGraphicsGetCurrentContext()
    }

    private func drawText(_ text: String, attributes: GuestKitAttributes, at point: CGPoint) {
        let resolved = resolve(attributes)
        let string = NSAttributedString(string: text, attributes: [
            .font: resolved.font,
            .foregroundColor: resolved.foreground,
            .backgroundColor: resolved.background,
        ])
        string.draw(at: point)
    }

    private func resolve(_ attributes: GuestKitAttributes) -> (font: UIFont, foreground: UIColor, background: UIColor) {
        var foreground = color(attributes.foreground, isForeground: true)
        var background = color(attributes.background, isForeground: false)
        if attributes.reversed { swap(&foreground, &background) }
        if attributes.dim { foreground = foreground.withAlphaComponent(0.55) }
        return (attributes.bold ? boldFont : font, foreground, background)
    }

    private func color(_ color: GuestKitColor, isForeground: Bool) -> UIColor {
        switch color.kind {
        case .default:
            return isForeground ? Self.defaultForeground : Self.defaultBackground
        case .palette(let index):
            return index < 16 ? Self.palette[Int(index)] : Self.extendedColor(index)
        case .rgb(let red, let green, let blue):
            return UIColor(
                red: CGFloat(red) / 255,
                green: CGFloat(green) / 255,
                blue: CGFloat(blue) / 255,
                alpha: 1
            )
        }
    }

    private static func extendedColor(_ index: UInt8) -> UIColor {
        if index < 232 {
            let value = Int(index) - 16
            let steps: [CGFloat] = [0, 95, 135, 175, 215, 255]
            return UIColor(
                red: steps[(value / 36) % 6] / 255,
                green: steps[(value / 6) % 6] / 255,
                blue: steps[value % 6] / 255,
                alpha: 1
            )
        }
        let level = CGFloat(8 + (Int(index) - 232) * 10) / 255
        return UIColor(red: level, green: level, blue: level, alpha: 1)
    }

    private static let defaultForeground = UIColor(red: 0.84, green: 0.88, blue: 0.86, alpha: 1)
    private static let defaultBackground = UIColor(red: 0.055, green: 0.063, blue: 0.078, alpha: 1)
    private static let cursorColor = UIColor(red: 0.98, green: 0.84, blue: 0.45, alpha: 0.9)
    private static let palette: [UIColor] = [
        UIColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1),
        UIColor(red: 0.88, green: 0.35, blue: 0.36, alpha: 1),
        UIColor(red: 0.42, green: 0.78, blue: 0.45, alpha: 1),
        UIColor(red: 0.88, green: 0.72, blue: 0.36, alpha: 1),
        UIColor(red: 0.42, green: 0.62, blue: 0.90, alpha: 1),
        UIColor(red: 0.76, green: 0.50, blue: 0.86, alpha: 1),
        UIColor(red: 0.38, green: 0.78, blue: 0.82, alpha: 1),
        UIColor(red: 0.80, green: 0.84, blue: 0.88, alpha: 1),
        UIColor(red: 0.35, green: 0.37, blue: 0.42, alpha: 1),
        UIColor(red: 0.96, green: 0.45, blue: 0.46, alpha: 1),
        UIColor(red: 0.52, green: 0.88, blue: 0.55, alpha: 1),
        UIColor(red: 0.96, green: 0.82, blue: 0.46, alpha: 1),
        UIColor(red: 0.52, green: 0.72, blue: 0.98, alpha: 1),
        UIColor(red: 0.86, green: 0.60, blue: 0.96, alpha: 1),
        UIColor(red: 0.48, green: 0.88, blue: 0.92, alpha: 1),
        UIColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 1),
    ]

    // MARK: 手势

    @objc private func handleTap() {
        if !isFirstResponder { becomeFirstResponder() }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            panStartOffset = scrollOffset
        case .changed:
            let translation = gesture.translation(in: self).y
            scrollOffset = panStartOffset + Int(translation / cellSize.height)
            setNeedsDisplay()
        default:
            let maxOffset = max(0, vt.totalLines - visibleRows)
            scrollOffset = min(max(scrollOffset, 0), maxOffset)
            setNeedsDisplay()
        }
    }

    // MARK: UIKeyInput（软键盘）

    var hasText: Bool { true }

    func insertText(_ text: String) {
        guard !text.isEmpty else { return }
        scrollOffset = 0
        if ctrlLatched {
            setCtrlLatched(false)
            if let scalar = text.unicodeScalars.first, let byte = Self.controlByte(for: scalar) {
                emit(Data([byte]))
                return
            }
        }
        emit(Data(text.utf8))
    }

    func deleteBackward() {
        scrollOffset = 0
        if ctrlLatched { setCtrlLatched(false) }
        emit(Data([0x7F]))
    }

    // MARK: 硬件键盘

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            if handle(key: key) { handled = true }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    private func handle(key: UIKey) -> Bool {
        let flags = key.modifierFlags
        let control = flags.contains(.control)
        let alternate = flags.contains(.alternate)

        switch key.keyCode {
        case .keyboardEscape:
            emit(Data([0x1B]))
            return true
        case .keyboardTab:
            emit(Data([0x09]))
            return true
        case .keyboardReturnOrEnter:
            emit(Data([0x0D]))
            return true
        case .keyboardDeleteOrBackspace:
            emit(Data([0x7F]))
            return true
        case .keyboardDeleteForward:
            emitEscape("[3~")
            return true
        case .keyboardUpArrow:
            emitCursor("A")
            return true
        case .keyboardDownArrow:
            emitCursor("B")
            return true
        case .keyboardRightArrow:
            emitCursor("C")
            return true
        case .keyboardLeftArrow:
            emitCursor("D")
            return true
        case .keyboardHome:
            emitEscape("[H")
            return true
        case .keyboardEnd:
            emitEscape("[F")
            return true
        case .keyboardPageUp:
            emitEscape("[5~")
            return true
        case .keyboardPageDown:
            emitEscape("[6~")
            return true
        default:
            break
        }

        let plain = key.charactersIgnoringModifiers ?? key.characters ?? ""
        guard !plain.isEmpty else { return false }
        if control, let scalar = plain.unicodeScalars.first, let byte = Self.controlByte(for: scalar) {
            // Ctrl-C = 0x03，Ctrl-D = 0x04 …… 交给客户机的行规程处理信号。
            emit(Data([byte]))
            return true
        }
        // Cmd 组合（粘贴等）交给系统常规路径；先排除，避免被当成 Alt 前缀发出去。
        if flags.contains(.command) { return false }
        if alternate {
            emit(Data([0x1B]) + Data(plain.utf8))
            return true
        }
        let characters = key.characters
        if !characters.isEmpty {
            // 普通硬件键（含 Shift 后的字符）直接发送，不再回传给系统，避免重复插入。
            scrollOffset = 0
            emit(Data(characters.utf8))
            return true
        }
        return false
    }

    private func emitCursor(_ final: String) {
        if vt.applicationCursorKeys {
            emit(Data("\u{1B}O\(final)".utf8))
        } else {
            emit(Data("\u{1B}[\(final)".utf8))
        }
    }

    private func emitEscape(_ sequence: String) {
        emit(Data("\u{1B}\(sequence)".utf8))
    }

    private func emit(_ data: Data) {
        scrollOffset = 0
        onInput?(data)
        setNeedsDisplay()
    }

    /// 把字符映射成控制字节（Ctrl 锁存键、硬件 Ctrl+字母共用）。
    static func controlByte(for scalar: Unicode.Scalar) -> UInt8? {
        let value = scalar.value
        if value >= 0x61 && value <= 0x7A { return UInt8(value - 0x60) }  // a–z → 0x01–0x1A
        if value >= 0x41 && value <= 0x5A { return UInt8(value - 0x40) }  // A–Z → 0x01–0x1A
        switch value {
        case 0x40, 0x20, 0x32: return 0x00   // @ 空格 2 → NUL
        case 0x5B: return 0x1B               // [
        case 0x5C: return 0x1C               // \
        case 0x5D: return 0x1D               // ]
        case 0x5E, 0x36: return 0x1E         // ^ 6
        case 0x5F, 0x2D: return 0x1F         // _ -
        case 0x3F: return 0x7F               // ?
        default: return nil
        }
    }

    // MARK: 快捷键条

    private func setCtrlLatched(_ latched: Bool) {
        ctrlLatched = latched
        ctrlButton?.configuration?.baseBackgroundColor = latched
            ? UIColor(red: 0.85, green: 0.52, blue: 0.18, alpha: 1)
            : UIColor(white: 0.22, alpha: 1)
    }

    private func makeKeyBar() -> UIView {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: max(bounds.width, 320), height: 48))
        container.autoresizingMask = [.flexibleWidth]
        container.backgroundColor = UIColor(red: 0.09, green: 0.10, blue: 0.12, alpha: 1)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])

        func add(_ title: String, highlighted: Bool = false, action: @escaping () -> Void) -> UIButton {
            let button = makeKeyButton(title, action: action)
            if highlighted {
                button.configuration?.baseBackgroundColor = UIColor(red: 0.85, green: 0.52, blue: 0.18, alpha: 1)
            }
            stack.addArrangedSubview(button)
            return button
        }

        _ = add("Esc") { [weak self] in self?.emit(Data([0x1B])) }
        _ = add("Tab") { [weak self] in self?.emit(Data([0x09])) }
        ctrlButton = add("Ctrl") { [weak self] in
            guard let self else { return }
            self.setCtrlLatched(!self.ctrlLatched)
        }
        _ = add("⌃C") { [weak self] in
            guard let self else { return }
            if let interrupt = self.onInterrupt {
                self.scrollOffset = 0
                interrupt()
                self.setNeedsDisplay()
            } else {
                self.emit(Data([0x03]))
            }
        }
        _ = add("⌃D") { [weak self] in self?.emit(Data([0x04])) }
        _ = add("⌃Z") { [weak self] in self?.emit(Data([0x1A])) }
        _ = add("⌃L") { [weak self] in self?.emit(Data([0x0C])) }
        _ = add("←") { [weak self] in self?.emitCursor("D") }
        _ = add("↑") { [weak self] in self?.emitCursor("A") }
        _ = add("↓") { [weak self] in self?.emitCursor("B") }
        _ = add("→") { [weak self] in self?.emitCursor("C") }
        _ = add("粘贴") { [weak self] in self?.pasteFromPasteboard() }
        return container
    }

    private func makeKeyButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.title = title
        configuration.baseBackgroundColor = UIColor(white: 0.22, alpha: 1)
        configuration.baseForegroundColor = UIColor(white: 0.93, alpha: 1)
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .medium)
            return outgoing
        }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    private func pasteFromPasteboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
        var payload = Data(text.utf8)
        if vt.bracketedPaste {
            payload = Data("\u{1B}[200~".utf8) + payload + Data("\u{1B}[201~".utf8)
        }
        emit(payload)
    }
}

#endif
