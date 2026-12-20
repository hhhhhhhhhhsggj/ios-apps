import SwiftUI
import UIKit

// MARK: - 控制台
//
// 默认走内置解释器（Console.shared，直接读写 Documents/work，与工作区实时同步）。
// 真 bash（BashKernel / washm WASM）只在菜单里显式打开时才用，作为实验通道保留：
// WASM 有独立的内存文件系统，看不到工作区文件，不适合当默认。
// 输出区、常用命令、历史命令、字号调节、清屏与复制全部保留，
// 布局是一张跟随深浅色的圆角终端窗口，和设置页、任务页同一套蓝紫气质。

@MainActor
struct ConsoleView: View {
    @StateObject private var con = Console.shared
    @ObservedObject private var bash = BashKernel.shared
    @State private var input = ""
    @FocusState private var focused: Bool
    @AppStorage("pref.consoleFont") private var conFont: Double = 12
    /// 显式启用 washm WASM bash（实验）。默认关：WASM 看不到 work/ 里的文件。
    @AppStorage("pref.consoleUseWasmBash") private var useWasmBash: Bool = false
    @Environment(\.colorScheme) private var scheme

    private let quickCommands = ["ls", "pwd", "tree", "cat ", "echo ", "grep ",
                                 "python ", "js ", "curl ", "date", "selftest",
                                 "help", "clear"]

    private var palette: ConsolePalette { ConsolePalette(scheme: scheme) }

    private var canSend: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var recentHistory: [String] {
        Array(con.history.suffix(12).reversed())
    }

    private var statusText: String {
        guard useWasmBash else { return "内置解释器 · work 同步" }
        if bash.ready { return "WASM bash（实验）" }
        return bash.error ?? "WASM bash 启动中…"
    }

    private var statusColor: Color {
        guard useWasmBash else { return Color(red: 0.18, green: 0.76, blue: 0.46) }
        if bash.ready { return .orange }
        return bash.error != nil ? LumoTheme.violet : .orange
    }

    var body: some View {
        ZStack {
            LumoAuraBackground(intensity: 0.55).ignoresSafeArea()

            window
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 8)
        }
        .navigationTitle("控制台")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if useWasmBash { BashKernel.shared.boot() } }
        .onChange(of: useWasmBash) { _, on in
            if on {
                BashKernel.shared.boot()
                con.append(.output, "[console] 已切到 WASM bash（实验）：它有自己的内存文件系统，看不到 work/ 里的文件")
            } else {
                con.append(.output, "[console] 已切回内置解释器：直接读写 work/，与工作区同步")
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { AlpineTerminalView() } label: { Label("iSH", systemImage:"terminal.fill").labelStyle(.titleOnly) }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { focused = false }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        con.clear()
                    } label: { Label("清屏", systemImage: "trash") }
                    Button {
                        UIPasteboard.general.string = con.lines.map(\.text).joined(separator: "\n")
                    } label: { Label("复制全部", systemImage: "doc.on.doc") }
                    Divider()
                    Toggle(isOn: $useWasmBash) {
                        Label("WASM bash（实验）", systemImage: "shippingbox")
                    }
                    Divider()
                    Button {
                        conFont = max(10, conFont - 1)
                    } label: { Label("缩小字号", systemImage: "textformat.size.smaller") }
                    Button {
                        conFont = min(18, conFont + 1)
                    } label: { Label("放大字号", systemImage: "textformat.size.larger") }
                    Button {
                        conFont = 12
                    } label: { Label("默认字号", systemImage: "textformat.size") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15, weight: .medium))
                }
                .accessibilityLabel("控制台菜单")
            }
        }
    }

    // MARK: 终端窗口

    private var window: some View {
        VStack(spacing: 0) {
            header
            transcript
            quickBar
            inputBar
        }
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(palette.window)
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(LinearGradient(
                            colors: [LumoTheme.indigo.opacity(scheme == .dark ? 0.18 : 0.06),
                                     Color.clear],
                            startPoint: .top, endPoint: .center))
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(LinearGradient(
                    colors: [LumoTheme.indigo.opacity(scheme == .dark ? 0.38 : 0.20),
                             Color.primary.opacity(0.06)],
                    startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8)
        }
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.42 : 0.10),
                radius: 16, x: 0, y: 8)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)

            Text(statusText)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.output.opacity(0.88))
                .lineLimit(1)

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(.system(size: 9, weight: .semibold))
                Text(con.cwd)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .foregroundStyle(palette.output.opacity(0.62))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(palette.bar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.stroke).frame(height: 0.6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(statusText)，当前目录 \(con.cwd)")
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(con.lines) { l in
                        Text(l.text.isEmpty ? " " : l.text)
                            .font(.system(size: conFont, design: .monospaced))
                            .foregroundStyle(color(l.kind))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .id(l.id)
                    }
                    Color.clear.frame(height: 1).id("lumo.console.end")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(palette.window)
            .onChange(of: con.lines.count) { _, _ in
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo("lumo.console.end", anchor: .bottom)
                }
            }
            .onAppear {
                proxy.scrollTo("lumo.console.end", anchor: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var quickBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(quickCommands, id: \.self) { k in
                    Button {
                        insert(k)
                    } label: {
                        Text(k.trimmingCharacters(in: .whitespaces))
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.output.opacity(0.86))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(palette.chip, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(palette.stroke, lineWidth: 0.6)
                            }
                    }
                    .buttonStyle(LumoPressStyle(scale: 0.94))
                    .accessibilityLabel("插入命令 \(k.trimmingCharacters(in: .whitespaces))")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .background(palette.bar)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.stroke).frame(height: 0.6)
        }
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            Text("$")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.prompt)

            TextField("命令…", text: $input)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(palette.output)
                .tint(palette.accent)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.send)
                .focused($focused)
                .onSubmit { submit() }

            if !recentHistory.isEmpty {
                Menu {
                    ForEach(recentHistory.indices, id: \.self) { i in
                        Button(recentHistory[i]) {
                            input = recentHistory[i]
                            focused = true
                        }
                    }
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.output.opacity(0.58))
                        .frame(width: 28, height: 30)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("历史命令")
            }

            Button {
                submit()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background {
                        Circle().fill(LumoTheme.solidGradient)
                            .opacity(canSend ? 1 : 0.38)
                    }
            }
            .buttonStyle(LumoPressStyle(scale: 0.90))
            .disabled(!canSend)
            .accessibilityLabel("执行命令")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.bar)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.stroke).frame(height: 0.6)
        }
    }

    // MARK: 输出颜色

    private func color(_ k: ConsoleLine.Kind) -> Color {
        switch k {
        case .input:  return palette.prompt
        case .output: return palette.output
        case .error:  return palette.error
        }
    }

    // MARK: 执行

    private func insert(_ k: String) {
        if k.hasSuffix(" ") {
            if !input.isEmpty && !input.hasSuffix(" ") { input += " " }
            input += k
        } else if input.isEmpty || input.hasSuffix(" ") {
            input += k
        } else {
            input = k
        }
        focused = true
    }

    private func submit() {
        let cmd = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        input = ""
        con.append(.input, "\(con.cwd) $ \(cmd)")
        Task {
            var out = ""
            if useWasmBash {
                // 显式选择的 washm WASM bash（实验）
                out = await BashKernel.shared.run(cmd)
            } else {
                // 内置解释器：直接读写 work/，命令不支持时明确返回 error:
                out = await con.exec(cmd)
            }
            guard !out.isEmpty else { return }
            let isError = out.hasPrefix("error:") || out.hasPrefix("selftest: 失败")
            con.append(isError ? .error : .output, out)
        }
    }
}

// MARK: - 终端配色（深浅色双值）

/// 终端窗口配色：深色是蓝黑玻璃，浅色是淡紫白纸，输入/输出/报错都保证对比度
private struct ConsolePalette {
    let scheme: ColorScheme

    var window: Color {
        scheme == .dark
            ? Color(red: 0.058, green: 0.064, blue: 0.094)
            : Color(red: 0.988, green: 0.988, blue: 1.000)
    }

    var bar: Color {
        scheme == .dark
            ? Color(red: 0.094, green: 0.102, blue: 0.140)
            : Color(red: 0.945, green: 0.945, blue: 0.972)
    }

    var stroke: Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
    }

    var chip: Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    /// 提示符（输入命令）
    var prompt: Color {
        scheme == .dark
            ? Color(red: 0.478, green: 0.898, blue: 0.596)
            : Color(red: 0.075, green: 0.520, blue: 0.329)
    }

    /// 普通输出
    var output: Color {
        scheme == .dark
            ? Color(red: 0.847, green: 0.871, blue: 0.902)
            : Color(red: 0.165, green: 0.184, blue: 0.227)
    }

    /// 报错
    var error: Color {
        scheme == .dark
            ? Color(red: 1.000, green: 0.518, blue: 0.478)
            : Color(red: 0.780, green: 0.153, blue: 0.188)
    }

    var accent: Color { LumoTheme.indigo }
}
