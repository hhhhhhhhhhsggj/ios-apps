import SwiftUI
import UIKit
import Foundation

/// 观察 DevHTTPServer 的不可变快照；不启动服务，只负责把主线程回调转成 @Published。
final class DevServerObserver: ObservableObject {
    @Published var snapshot = DevServerSnapshot()

    init() {
        snapshot = DevHTTPServer.shared.snapshot()
    }

    func refresh() {
        snapshot = DevHTTPServer.shared.snapshot()
    }

    func attach() {
        snapshot = DevHTTPServer.shared.snapshot()
        DevHTTPServer.shared.onChange = { [weak self] value in
            self?.snapshot = value
        }
    }

    func detach() {
        DevHTTPServer.shared.onChange = nil
    }
}

/// 本机开发 HTTP 服务面板：用户点「启动」才监听，默认不启动。
/// 停止服务的单例调用：`DevHTTPServer.shared.stop()`。
@MainActor
struct DevServerView: View {
    @StateObject private var model = DevServerObserver()
    @AppStorage("devserver.port") private var port = 8080
    @AppStorage("devserver.wantsLAN") private var wantsLAN = false
    @State private var lanApproved = false
    @State private var starting = false
    @State private var confirmLAN = false
    @State private var confirmStop = false
    @State private var message = ""

    init() {}

    var body: some View {
        List {
            Section {
                NavigationLink { MCPServerView() } label: {
                    Label("外部 Agent · MCP 服务", systemImage:"point.3.connected.trianglepath.dotted")
                }
            }
            statusSection
            configSection
            if model.snapshot.isRunning {
                addressSection
                apiSection
                logSection
            }
            securitySection
        }
        .navigationTitle("本机开发服务")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            model.attach()
            if let error = model.snapshot.lastError, !error.isEmpty {
                message = error
            }
        }
        .onDisappear {
            model.detach()
        }
        .confirmationDialog("开启局域网访问？", isPresented: $confirmLAN, titleVisibility: .visible) {
            Button("确认开启（每次启动均需确认）") {
                wantsLAN = true
                lanApproved = true
                startNow(allowLAN: true)
            }
            Button("取消（保持仅本机）", role: .cancel) {
                wantsLAN = false
                lanApproved = false
            }
        } message: {
            Text("会在 Wi-Fi 等本地接口监听，同一网络下任何拿到令牌的设备都能访问 work/Sites 与本机 API（状态仅内存）。明文 HTTP，公共 Wi-Fi 下请勿开启。")
        }
        .alert("停止服务？", isPresented: $confirmStop) {
            Button("停止", role: .destructive) { stopNow() }
            Button("继续运行", role: .cancel) {}
        } message: {
            Text("正在进行的连接会被关闭，局域网令牌立即失效。")
        }
    }

    // MARK: 状态

    private var snapshot: DevServerSnapshot { model.snapshot }

    private var statusDetail: String {
        if snapshot.isRunning {
            if snapshot.lanEnabled {
                let count = snapshot.lanURLs.count
                return count > 0 ? "局域网 · \(count) 个私有地址 · 令牌保护" : "局域网 · 仅检测到回环地址 · 令牌保护"
            }
            return "运行中 · 仅本机 127.0.0.1"
        }
        if wantsLAN {
            return lanApproved ? "未监听 · 下次启动使用局域网" : "未监听 · 下次启动需确认局域网"
        }
        return "未监听 · 仅本机模式"
    }

    private var indicatorColor: Color {
        if snapshot.isRunning { return snapshot.lanEnabled ? .orange : .green }
        return Color.secondary.opacity(0.4)
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.system(.footnote, design: .monospaced))
        }
    }

    private var statusSection: some View {
        Section {
            HStack(spacing: 10) {
                Circle().fill(indicatorColor).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.isRunning ? "运行中" : "已停止").font(.subheadline)
                    Text(statusDetail).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button(starting ? "正在启动…" : (snapshot.isRunning ? "停止" : "启动")) { tapMain() }.disabled(starting)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .font(.footnote)
            }
            if snapshot.isRunning {
                infoRow("仅限本机", snapshot.lanEnabled ? "否（局域网已确认）" : "是")
                infoRow("并发连接", "\(snapshot.activeConnections) / \(snapshot.maxConcurrency)")
                infoRow("累计请求", "\(snapshot.totalRequests)")
                infoRow("已发送", ByteCountFormatter.string(fromByteCount: Int64(snapshot.bytesSent), countStyle: .file))
                infoRow("文件响应", "\(snapshot.streamedFiles) 个（分块 \(snapshot.chunkedFiles)）")
                if let started = snapshot.startedAt {
                    infoRow("启动时间", started.formatted(date: .omitted, time: .standard))
                }
            }
            if let issue = snapshot.listenerIssue, !issue.isEmpty {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(snapshot.isRunning ? Color.secondary : Color.red)
            } else if let error = snapshot.lastError, !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if snapshot.portConflict {
                Text("端口被占用：请更换端口，或先停止占用该端口的服务。当前没有启动监听，不会假装连接成功。")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("服务状态")
        } footer: {
            Text("默认不启动，只有点「启动」才会监听。离开本页不会自动停止；切到后台或锁屏后 iOS 可能暂停服务。")
        }
    }

    // MARK: 启动设置

    private var localOnlyBinding: Binding<Bool> {
        Binding(
            get: { !wantsLAN },
            set: { onlyLocal in
                if onlyLocal {
                    wantsLAN = false
                    lanApproved = false
                } else {
                    confirmLAN = true
                }
            }
        )
    }

    private var configSection: some View {
        Section {
            HStack {
                Text("端口")
                Spacer()
                TextField("8080", value: $port, format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 88)
                    .disabled(snapshot.isRunning || starting)
            }
            Toggle("仅限本机访问（127.0.0.1）", isOn: localOnlyBinding)
                .disabled(snapshot.isRunning || starting)
            if wantsLAN {
                Label("已确认局域网：下次启动将使用局域网模式并生成一次性令牌；停止后再次启动需重新确认。", systemImage: "wifi.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("监听设置")
        } footer: {
            Text("端口范围 1024–65535（默认 8080，0 表示自动分配）。运行中修改端口需先停止。局域网模式每次启动都重新确认并重新生成令牌。")
        }
    }

    // MARK: 访问地址

    private var addressSection: some View {
        Section {
            if let local = snapshot.localURL {
                addressRow(title: "本机地址", value: local)
                Button {
                    let path = "http://127.0.0.1:\(snapshot.port)/"
                    message = "正在打开首页…"
                    Task { @MainActor in
                        let result = await BrowserBus.shared.navigate(path, reveal: true)
                        message = result.hasPrefix("error:") ? result : "已请求打开本站首页"
                    }
                } label: { Label("在 Lumo 打开首页",systemImage:"safari") }.buttonStyle(.borderless)
                Text("未创建 work/Sites/index.html 时显示 Lumo 介绍页；创建后优先展示你的文件。内置页也可通过 /lumo-home 访问。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(snapshot.lanURLs, id: \.self) { url in
                addressRow(title: "局域网地址（需令牌）", value: url)
            }
            if snapshot.lanEnabled {
                if let token = snapshot.token, !token.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("访问令牌（仅本次运行有效，不写入日志）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text(token)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = token
                                message = "已复制访问令牌"
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    if let base = snapshot.lanURLs.first {
                        Button {
                            UIPasteboard.general.string = base + "/?token=" + token
                            message = "已复制局域网带令牌链接"
                        } label: {
                            Label("复制局域网带令牌链接", systemImage: "link")
                        }
                        Button {
                            UIPasteboard.general.string = "http://127.0.0.1:\(snapshot.port)/?token=" + token
                            message = "已复制本机带令牌链接"
                        } label: {
                            Label("复制本机带令牌链接", systemImage: "link")
                        }
                    } else {
                        Text("未检测到 Wi-Fi 等本地接口的私有 IPv4 地址，当前只有 127.0.0.1 可达。请连接 Wi-Fi 后重新启动服务。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            } else {
                Text("限本机模式：只有本机 127.0.0.1 可访问，不需要令牌。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("访问地址")
        } footer: {
            Text("局域网首次访问：浏览器打开 http://<本机IP>:<端口>/?token=<令牌>，校验通过后写入 HttpOnly 会话 Cookie 并跳转到不带令牌的地址；curl 等客户端用请求头 X-DevServer-Token 或 Authorization: Bearer <令牌>。")
        }
    }

    private func addressRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(value)
                    .font(.system(size: 13, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                Button {
                    UIPasteboard.general.string = value
                    message = "已复制地址"
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    // MARK: 接口与用法

    private var localCurlExample: String {
        let base = snapshot.localURL ?? "http://127.0.0.1:\(snapshot.port)"
        return "curl \(base)/api/health\ncurl \(base)/api/files\ncurl -I \(base)/index.html\nopen \(base)/"
    }

    private func lanCurlExample(token: String) -> String {
        let base = snapshot.lanURLs.first ?? "http://<本机IP>:\(snapshot.port)"
        return "curl -H \"X-DevServer-Token: \(token)\" \(base)/api/health\nopen \"\(base)/?token=\(token)\""
    }

    private var apiSection: some View {
        Section {
            Text("静态站点只读来自「文件」里的 work/Sites/ 文件夹。把 index.html、CSS、JS、图片放进去；/ 返回 index.html，目录自动补斜杠但不列文件清单，不跟随符号链接。")
                .font(.caption)
            Text("GET    /api/health  真实运行状态（端口、绑定、连接数、流量）\nGET    /api/files   work/Sites 实时文件清单\nGET    /api/state   内存里的动态状态（仅内存，不落盘）\nPOST   /api/state   合并 JSON 对象里的键（PUT 全量替换 / PATCH 只改已存在键 / DELETE 清空）\nPOST   /api/echo    回显方法、请求头名与 ≤16KB 的 JSON 请求体（PUT / PATCH / DELETE 同理）\nOPTIONS *           预检：只对本机回环源回显 CORS，不用 *，不下发凭据\nGET    /            work/Sites/index.html（未提供时显示 Lumo 介绍）\n静态站点只允许 GET / HEAD / OPTIONS；请求体上限 16KB，只收 application/json 对象")
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
            VStack(alignment: .leading, spacing: 4) {
                Text("Minis 用法（本机）").font(.caption).foregroundStyle(.secondary)
                Text(localCurlExample)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
            }
            if snapshot.lanEnabled, let token = snapshot.token, !token.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Minis 用法（局域网）").font(.caption).foregroundStyle(.secondary)
                    Text(lanCurlExample(token: token))
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        } header: {
            Text("站点与接口")
        } footer: {
            Text("静态站点只读；交互式接口只解析有上限的 JSON 请求体并把状态留在内存里；不提供命令执行、文件写入、凭据读写接口，不发送 CORS 通配头，不提供公网绑定或端口映射。")
        }
    }

    // MARK: 日志

    private var recentLogs: [DevServerLogEntry] {
        Array(snapshot.logs.reversed().prefix(100))
    }

    private func logStatusColor(_ status: Int) -> Color {
        if status >= 200 && status < 400 { return .green }
        if status == 0 || status >= 500 { return .red }
        return .orange
    }

    private func timeText(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .standard)
    }

    private var logSection: some View {
        Section {
            if recentLogs.isEmpty {
                Text("暂无请求").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(recentLogs) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(entry.method)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.14), in: Capsule())
                            Text(entry.path)
                                .font(.system(size: 12, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(entry.status == 0 ? "—" : "\(entry.status)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(logStatusColor(entry.status))
                        }
                        HStack(spacing: 8) {
                            Text(timeText(entry.time))
                            Text("\(entry.ms) ms")
                            Text(ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
                            if !entry.note.isEmpty {
                                Text(entry.note).lineLimit(1)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 1)
                }
            }
        } header: {
            HStack {
                Text("请求日志（\(snapshot.logs.count)）")
                Spacer()
                Button("清空") {
                    DevHTTPServer.shared.clearLogs()
                    model.refresh()
                }
                .font(.caption)
                .disabled(snapshot.logs.isEmpty)
            }
        } footer: {
            Text("日志仅存内存（最近 200 条），只记录方法、路径、状态码、字节数与耗时；不记录查询参数、请求头、Cookie、令牌或文件绝对路径。")
        }
    }

    // MARK: 安全边界

    private var securitySection: some View {
        Section {
            Label("静态站点只读：仅 work/Sites/ 内的普通文件", systemImage: "lock.doc")
                .font(.footnote)
            Label("交互式接口只解析 ≤16KB 的 JSON，状态只在内存里", systemImage: "lock.rotation")
                .font(.footnote)
            Label("拒绝路径越界、编码绕过、隐藏文件与符号链接", systemImage: "lock.shield")
                .font(.footnote)
            Label("无命令执行、无任意写入、无凭据读写", systemImage: "xmark.shield")
                .font(.footnote)
            Label("无 CORS *、无公网绑定、仅私有来源地址", systemImage: "network.slash")
                .font(.footnote)
        } header: {
            Text("安全边界")
        } footer: {
            Text("局域网模式使用每次启动随机生成的 128 位令牌（常量时间比较、HttpOnly + SameSite Cookie）、Host 白名单与私有 IP 校验；仅适合可信 Wi-Fi。与侧载 IPA 安装使用的本地安装服务完全独立，互不影响。")
        }
    }

    // MARK: 操作

    private func tapMain() {
        message = ""
        if snapshot.isRunning {
            confirmStop = true
        } else {
            startFlow()
        }
    }

    private func startFlow() {
        guard port == 0 || (1024...65535).contains(port) else {
            message = "端口需在 1024–65535 之间（默认 8080）"
            return
        }
        if wantsLAN && !lanApproved {
            confirmLAN = true
            return
        }
        startNow(allowLAN: wantsLAN && lanApproved)
    }

    private func startNow(allowLAN: Bool) {
        guard !starting else { return }
        starting = true; message = ""; lanApproved = false
        let portValue = port
        Task { @MainActor in
            defer { starting = false; model.refresh() }
            do {
                let actual = try await Task.detached(priority: .userInitiated) {
                    let exposure: DevServerExposure = allowLAN ? .lan(confirmed: true) : .loopbackOnly
                    // 重启时会在内部等待旧 listener 真正释放端口，再绑定新端口。
                    return try DevHTTPServer.shared.start(port: portValue, exposure: exposure)
                }.value
                message = allowLAN ? "已启动：局域网模式，端口 \(actual)" : "已启动：仅本机 127.0.0.1:\(actual)"
            } catch let error as DevServerError {
                switch error {
                case .portInUse(let busyPort):
                    message = "端口 \(busyPort) 已被占用：请更换端口（例如 8090），或先停止占用该端口的服务后重试。"
                case .timedOut:
                    message = "启动超时：上次监听的端口可能还没释放，请稍等一两秒重试，或更换端口。"
                default:
                    message = error.localizedDescription
                }
            } catch { message = error.localizedDescription }
        }
    }

    private func stopNow() {
        DevHTTPServer.shared.stop()
        lanApproved = false
        model.refresh()
        message = "已停止"
    }
}
