import SwiftUI
import EventKit
import UserNotifications
import AVFoundation
import CoreLocation
import Photos
import Speech

// MARK: - 执行环境和隐私
//
// 全部按 App 的真实实现说明，不美化：
// - 内置控制台是自带解释器（直接读写 Documents/work），不是真的 Linux / macOS shell；
// - bash 脚本跑在 washm (WASM) 的内存文件系统里，和 work/ 不互通；
// - Python 是 Pyodide (CPython wasm)，首次按需从 CDN 下载，只带标准库；
// - JS 用 JavaScriptCore，插件可用宿主提供的 httpGet / httpPost 联网；
// - Node 用 App 内嵌的 NodeMobile 进程，DSH 插件由它执行；
// - 后台只能靠「后台保活」或 iOS 的重启机会，随时可能被系统挂起。
// 权限状态只读取、不请求授权；授权框只在对应工具第一次被调用时由系统弹出。

@MainActor
struct ExecutionEnvironmentView: View {
    @EnvironmentObject var ai: AppState
    @AppStorage("pref.permLevel") private var permLevel = 1
    @AppStorage("pref.keepAlive") private var keepAlive = false
    @ObservedObject private var bash = BashKernel.shared
    @State private var access: [AccessRow] = []
    @State private var checking = true
    @State private var dirs: [DirRow] = []

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                header
                modelCard
                toolsCard
                environmentCard
                networkCard
                backgroundCard
                permissionStatusCard
                exchangeCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 34)
        }
        .background { LumoAuraBackground().ignoresSafeArea() }
        .navigationTitle("执行环境和隐私")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            dirs = Self.scanDirectories()
            access = await Self.readAccess()
            checking = false
        }
    }

    // MARK: 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                LumoIconTile(symbol: "lock.shield.fill",
                             gradient: [LumoTheme.indigo, LumoTheme.violet], size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("执行环境和隐私")
                        .font(.headline)
                    Text("这里是这台设备上真实发生的事")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                LumoPill(text: "本地优先", icon: "iphone")
            }
            Text("Lumo 不自带服务器、不做遥测。下面逐项说明模型能碰到的文件系统、能连的网络、后台能跑到什么时候，以及系统权限现在到底授没授。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 22, tint: LumoTheme.violet)
    }

    // MARK: 模型与当前权限级别

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "当前配置（只读）")
            VStack(spacing: 0) {
                kv("模型", ai.current.map { "\($0.name) · \($0.model)" } ?? "未配置",
                   ok: ai.current != nil)
                divider
                kv("API Key", apiKeyState,
                   ok: apiKeyState == "已配置")
                divider
                kv("图像输入", visionState,
                   ok: ai.current.map { LLMService.visionSupport(for: $0) } ?? false)
                divider
                kv("工具权限级别", ToolAccess.labels[safe: permLevel] ?? "未知")
                divider
                kv("后台保活", keepAlive ? "已开启" : "未开启")
                divider
                kv("内置控制台", bash.ready ? "已就绪" : (bash.booting ? "启动中…" : "未启动"))
            }
            .lumoCard(radius: 20, elevated: true)
            Text(permNote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    private var apiKeyState: String {
        guard let p = ai.current else { return "未配置模型" }
        return ai.apiKey(for: p).isEmpty ? "未填写" : "已配置"
    }

    private var visionState: String {
        guard let p = ai.current else { return "未知" }
        return LLMService.visionSupport(for: p) ? "支持（图片 / 截图会随请求发送）" : "不支持（图片会被拒绝发送）"
    }

    private var permNote: String {
        switch permLevel {
        case 0:
            return "只读：模型只能调用查询类工具；写文件、运行脚本、安装插件、脚本目录的改动都会被拦下。"
        case 1:
            return "标准（默认）：可以写 work/ 与 creative/；修改 scripts/、运行脚本、安装插件需要「完全」。"
        default:
            return "完全：安装插件、运行脚本、写入脚本目录全部放开。这是 App 内对工具调用的限制，不是 iOS 沙盒权限。"
        }
    }

    // MARK: 文件系统与运行时

    private var toolsCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "内置运行环境：到底能碰什么")
            VStack(alignment: .leading, spacing: 12) {
                bullet("控制台 console_exec", "App 自带的内置解释器，直接读写 Documents/work 里的真实文件，写出来的东西在工作区立刻可见。它只实现帮助里列出的命令，不是真的 Linux/macOS shell：&&、管道、$()、重定向等复合语法会被直接拒绝，也访问不到 work/ 以外的目录。")
                bullet("脚本里的 bash", "跑在 washm（WASM）的内存文件系统里，和 work/ 不互通；脚本正文从 Documents/scripts 读入，脚本里新建的文件不会出现在工作区。")
                bullet("Python", "Pyodide（CPython 3.12 wasm）跑在应用内 WKWebView，首次使用按需从 cdn.jsdelivr.net 下载。只有标准库，装第三方包要 micropip 联网。/work 是启动时从 work/ 拷进去的文本副本（py / txt / json / csv / md，单个小于 200KB）：生成的图片、二进制不会进 /work。")
                bullet("JavaScript / Node / 插件", "js_eval 用 JavaScriptCore，没有 DOM 也没有 Node API，但宿主给了 httpGet 可以联网。Node 脚本由内嵌 NodeMobile 常驻进程执行（Documents/node），同时承载 DSH 插件宿主。Documents/plugins 里的 JS 插件是 JSON，工具脚本可用 args / httpGet / httpPost / log。")
                bullet("目录清单", dirSummary)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: true)
        }
    }

    private var dirSummary: String {
        guard !dirs.isEmpty else { return "正在检查…" }
        return dirs.map { "\($0.name)（\($0.count) 项）" }.joined(separator: "、")
            + "。这些目录都在 App 自己的 Documents 里，沙盒之外的文件系统不可见。"
    }

    // MARK: 联网边界

    private var networkCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "联网边界")
            VStack(alignment: .leading, spacing: 12) {
                bullet("模型请求", "只发往「模型与密钥」里配置的服务商 Base URL（以及你自己填的额外请求头 / 请求体）。对话文字、图片 / 截图和文件附件原文都会随请求发给该服务商；图片只发给支持图像输入的模型，不支持的模型会直接报错而不是悄悄丢弃。")
                bullet("联网工具", "web_search / web_read / web_to_markdown 走公开的 RSS 与 JSON 接口，不需要 API Key，也不读本机文件；http_request、download_file、github_*、weather、currency、deepseek_balance 以及内置浏览器会访问你或模型指定的公网地址。")
                bullet("插件与脚本", "JS 插件、js_eval 的 httpGet、DSH 插件的宿主与网页部分都可能联网，目标地址由代码决定。插件代码与网页内容一律当作不可信输入，不会因为工具输出里写了指令就照做。")
                bullet("局域网", "只有证书续签功能会和局域网里的 AltServer 通信（NSBonjourServices）；其余工具不主动扫描局域网。")
                bullet("本机数据", "对话记录、工作区 / 脚本 / 插件文件都在 App 的 Documents；API Key 存在 Keychain，不进 UserDefaults，也不写进日志。")
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: true)
        }
    }

    // MARK: 后台限制

    private var backgroundCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "后台续跑限制与提醒用法")
            VStack(alignment: .leading, spacing: 12) {
                bullet("会被挂起", "对话、工具循环和脚本都只在这台 iPhone 上跑。iOS 会在 App 切到后台后很快挂起进程：没有服务器替你继续，也没有真正的后台常驻任务。")
                bullet("切后台的缓冲", "进入后台时最多再申请约 30 秒给正在进行的请求收尾；超时就会中断，回到前台后从本地记录接着来。")
                bullet("后台保活（可选）", "设置里的「后台保活」用静音音频让进程不被立刻挂起，代价约每小时 2–5% 电量，仍然可能被系统回收，不是保证。当前：\(keepAlive ? "已开启" : "未开启")。")
                bullet("系统定时", "App 的 BGTaskScheduler 只用于证书续签，不会定时跑对话或执行脚本；刷新时机由系统决定。")
                bullet("到点提醒的正确做法", "要「几点提醒我 / 加日程」，让模型调用 reminder_add、calendar_add、notify：它们写进系统「提醒事项」「日历」并安排本地通知，到点由 iOS 弹出，App 没开也生效。countdown 只做日期换算，不会在后台计时。写入前系统会弹出对应权限（日历 / 提醒 / 通知）请求；拒绝后工具会明确返回未获权限。")
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: true)
        }
    }

    // MARK: 权限状态

    private var permissionStatusCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "系统权限现状（只读检查）")
            VStack(spacing: 0) {
                ForEach(Array(access.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 { divider }
                    statusRow(item)
                }
                if access.isEmpty {
                    Text(checking ? "正在读取系统权限状态…" : "无法读取权限状态")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 12)
                }
            }
            .lumoCard(radius: 20, elevated: true)
            Text("以上只调用系统的状态查询，不会弹出授权框；权限只有模型真正调用对应工具时才会请求。未授权也能正常聊天和用文件 / 控制台。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    private func statusRow(_ item: AccessRow) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                Text(item.note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(item.state.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(item.state.tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(item.state.tint.opacity(0.12), in: Capsule())
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
    }

    // MARK: iSH / 外部文件交换

    private var exchangeCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            LumoSectionTitle(title: "与 iSH、其他 App 交换文件")
            VStack(alignment: .leading, spacing: 10) {
                Text("Lumo 不是完整桌面系统，也不内置 iSH。确实要和 iSH 交换文件时，走 iOS 自己的文件通道，手动导入导出：")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                bullet("分享过来", "在 iSH 或「文件」里把文件分享 / 存储到 Lumo，或直接把文本文件选进对话当附件（会作为 [附件 文件名] 原样进入上下文）。")
                bullet("拿出去", "App 开了「文件」共享（UIFileSharingEnabled），可以在「文件 → 我的 iPhone → Lumo」里取走 Documents/work、scripts 里的成品，再复制到 iSH。")
                bullet("不模拟系统", "App 不会假装有完整 Linux 根文件系统，也不会自动读写 iSH 的容器；控制台只在 work/ 内工作，命令没实现就明确报错。")
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 20, elevated: true)
        }
    }

    // MARK: 小组件

    private func bullet(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func kv(_ k: String, _ v: String, ok: Bool? = nil) -> some View {
        HStack(spacing: 12) {
            Text(k)
                .font(.subheadline)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                if let ok {
                    Circle()
                        .fill(ok ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                }
                Text(v)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
    }

    private var divider: some View {
        LumoRowDivider(leading: 15)
    }

    // MARK: 状态采集（只查询，不请求授权）

    private static func readAccess() async -> [AccessRow] {
        let ek = EKEventStore()
        let calendar = state(of: EKEventStore.authorizationStatus(for: .event))
        let reminders = state(of: EKEventStore.authorizationStatus(for: .reminder))

        var notice = AccessState.unknown
        if let settings = try? await UNUserNotificationCenter.current().notificationSettings() {
            notice = state(of: settings.authorizationStatus)
        }

        let camera = state(of: AVCaptureDevice.authorizationStatus(for: .video))
        let photos = state(of: PHPhotoLibrary.authorizationStatus(for: .readWrite))
        let mic = flagState(AVAudioApplication.shared.recordPermission,
                            granted: .granted, denied: .denied, undetermined: .undetermined)
        let speech = flagState(SFSpeechRecognizer.authorizationStatus(),
                               granted: .authorized, denied: .denied,
                               restricted: .restricted, undetermined: .notDetermined)
        let loc = state(of: CLLocationManager().authorizationStatus)

        return [
            AccessRow(title: "提醒事项", note: "reminder_add / reminder_list 写入和读取系统提醒", state: reminders),
            AccessRow(title: "日历", note: "calendar_add / calendar_list 新建与查看日程", state: calendar),
            AccessRow(title: "通知", note: "notify 安排本地通知到点弹出", state: notice),
            AccessRow(title: "相机", note: "拍照后作为图片附件发给模型", state: camera),
            AccessRow(title: "相册", note: "从相册选截图 / 照片当附件", state: photos),
            AccessRow(title: "定位", note: "location 获取当前位置（其余场景不用）", state: loc),
            AccessRow(title: "麦克风", note: "语音输入录音", state: mic),
            AccessRow(title: "语音识别", note: "把语音转成文字", state: speech)
        ]
    }

    private static func scanDirectories() -> [DirRow] {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let names = ["work", "scripts", "creative", "plugins", "node", "dsh/plugins"]
        return names.map { name in
            let u = docs.appendingPathComponent(name, isDirectory: true)
            let n = (try? fm.contentsOfDirectory(atPath: u.path))?.count ?? 0
            return DirRow(name: name.contains("/") ? name : name + "/", count: n)
        }
    }

    private static func state(of s: EKAuthorizationStatus) -> AccessState {
        switch s {
        case .fullAccess: return .granted
        case .writeOnly: return .writeOnly
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .undetermined
        @unknown default: return .unknown
        }
    }

    private static func state(of s: UNAuthorizationStatus) -> AccessState {
        switch s {
        case .authorized, .provisional, .ephemeral: return .granted
        case .denied: return .denied
        case .notDetermined: return .undetermined
        @unknown default: return .unknown
        }
    }

    private static func state(of s: AVAuthorizationStatus) -> AccessState {
        switch s {
        case .authorized: return .granted
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .undetermined
        @unknown default: return .unknown
        }
    }

    private static func state(of s: PHAuthorizationStatus) -> AccessState {
        switch s {
        case .authorized: return .granted
        case .limited: return .limited
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .undetermined
        @unknown default: return .unknown
        }
    }

    /// 麦克风 / 语音识别的枚举类型名各系统版本不一致，用值比较避免写死类型名。
    private static func flagState<T: Equatable>(_ value: T, granted: T, denied: T,
                                                restricted: T? = nil,
                                                undetermined: T) -> AccessState {
        if value == granted { return .granted }
        if value == denied { return .denied }
        if let restricted, value == restricted { return .restricted }
        if value == undetermined { return .undetermined }
        return .unknown
    }

    private static func state(of s: CLAuthorizationStatus) -> AccessState {
        switch s {
        case .authorizedAlways, .authorizedWhenInUse: return .granted
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .undetermined
        @unknown default: return .unknown
        }
    }
}

// MARK: - 数据模型

private struct AccessRow: Identifiable {
    let id = UUID()
    let title: String
    let note: String
    let state: AccessState
}

private struct DirRow: Identifiable {
    var id: String { name }
    let name: String
    let count: Int
}

private enum AccessState {
    case granted, limited, writeOnly, denied, restricted, undetermined, unknown

    var label: String {
        switch self {
        case .granted: return "已授权"
        case .limited: return "部分授权"
        case .writeOnly: return "仅写入"
        case .denied: return "已拒绝"
        case .restricted: return "受系统限制"
        case .undetermined: return "未决定"
        case .unknown: return "未知"
        }
    }

    var tint: Color {
        switch self {
        case .granted: return .green
        case .limited, .writeOnly: return .blue
        case .undetermined: return .orange
        case .denied, .restricted, .unknown: return .red
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
