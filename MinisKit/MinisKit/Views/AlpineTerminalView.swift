import SwiftUI

@MainActor struct AlpineTerminalView: View {
    @ObservedObject private var linux = AlpineSession.shared
    @AppStorage("pref.permLevel") private var permission = 1
    @State private var input = ""
    @State private var notice = ""
    @State private var showDetails = false
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                Circle().fill(linux.verified ? Color.green : Color.orange).frame(width:8,height:8)
                Text(linux.status).font(.caption).lineLimit(1)
                Spacer()
                Button { showDetails = true } label: { Image(systemName:"info.circle") }.accessibilityLabel("环境与限制")
                if linux.busy {
                    Button("中断",role:.destructive) { linux.stop() }
                } else {
                    Button("自检") { Task { _ = await linux.run("uname -m; cat /etc/alpine-release; pwd; apk --version",timeout:30) } }.disabled(permission != 2)
                }
            }.padding(12)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment:.leading,spacing:8) {
                        if linux.transcript.isEmpty {
                            Text("Alpine Linux  /  aarch64").bold()
                            Text("共享目录 /work = 工作区的 Alpine/ 文件夹。\n输入命令可启动 ash 交互会话。输入 exit 结束。")
                                .foregroundStyle(Color(white:0.83))
                        }
                        Text(verbatim:linux.transcript).textSelection(.enabled)
                        Color.clear.frame(height:1).id("end")
                    }.font(.system(size:13,design:.monospaced)).foregroundStyle(Color(red:0.76,green:0.94,blue:0.83))
                        .padding(14).frame(maxWidth:.infinity,alignment:.leading)
                }.background(Color(red:0.065,green:0.075,blue:0.095))
                 .onChange(of:linux.transcript) { _,_ in reader.scrollTo("end",anchor:.bottom) }
                 .scrollDismissesKeyboard(.interactively)
            }
            if permission != 2 { Text("请在工具箱切换到完全权限后再运行。") .font(.footnote).padding(6) }
            if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.orange) }
            HStack {
                TextField(linux.interactive ? "输入命令或回答程序" : "输入命令，例如 ls -la",text:$input,axis:.vertical)
                    .font(.system(.callout,design:.monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled().lineLimit(1...4).focused($focus)
                Button { submit() } label: { Image(systemName:"return").frame(width:42,height:38) }.accessibilityLabel("发送一行")
                    .disabled(permission != 2 || (linux.busy && !linux.interactive))
            }.padding(.horizontal,14).padding(.vertical,6)
        }
        .navigationTitle("iSH · Alpine").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) {
                Menu {
                    Button("清空显示") { linux.clear() }
                    Button("复制终端输出") { UIPasteboard.general.string = linux.transcript }
                    Button("收起键盘") { focus = false }
                } label: { Image(systemName:"ellipsis.circle") }
            }
        }
        .alert("实验终端", isPresented:$showDetails) { Button("知道了") {} } message: {
            Text("iSH 在应用内模拟 ARM64 Linux。ash 使用管道，不是完整 PTY；仅提供一个前台会话，最长 1 小时。交互会话退出前 AI 无法同时占用。联网与安装软件取决于网络和仓库。只运行可信命令，Linux 内的修改不经过工作区自动快照。系统可能在后台暂停任务。")
        }
    }
    private func submit() {
        guard permission == 2 else { return }
        notice = ""
        if linux.interactive {
            let line = input
            Task { @MainActor in
                // 写入排在后台队列上（不卡主线程），结果再回来更新界面。
                if await linux.send(line) { input = "" } else { notice = "未能写入，请稍后重试或会话已结束；单次最多 4095 字节。" }
            }
            return
        }
        guard !linux.busy, !input.isEmpty, input.utf8.count <= 4095 else { notice = "请输入 1–4095 字节的命令"; return }
        let first = input; input = ""
        Task {
            _ = await linux.run(first + "\nexec /bin/ash -i", interactive:true, timeout:3600)
        }
    }
}
