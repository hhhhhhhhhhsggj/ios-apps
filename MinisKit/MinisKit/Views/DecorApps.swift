import SwiftUI
import UIKit

/// 桌面「装饰应用」的轻量真功能：时钟 / 计算器 / 日历 / 记事 / 文件 / 终端
struct DecorAppHost: View {
    let name: String

    var body: some View {
        switch name {
        case "时钟": ClockApp()
        case "计算器": CalculatorApp()
        case "日历": CalendarApp()
        case "备忘录", "记事": NotesApp()
        case "访达", "文件": FilesApp()
        case "终端", "Terminal": TerminalApp()
        case "控制台": NavigationStack { ConsoleView() }
        default: DecorPlaceholder(name: name)
        }
    }
}

// MARK: - 终端（桌面窗口专用，无导航栏，深色高对比）

/// Windows / macOS 桌面里的「终端」：直接占满窗口内容区。
/// 之前的实现把 ConsoleView 包在 NavigationStack 里，横屏小窗口下导航栏和工具栏
/// 会吃掉一大截高度、标题栏深浅色冲突，输入行也被挤掉；这里改成自带极简终端。
@MainActor
struct TerminalApp: View {
    @StateObject private var con = Console.shared
    @ObservedObject private var bash = BashKernel.shared
    @State private var input = ""
    @FocusState private var focused: Bool
    @State private var fontStep = 0

    private let bg = Color(red: 0.055, green: 0.063, blue: 0.086)
    private let barBG = Color(red: 0.086, green: 0.098, blue: 0.125)
    private let green = Color(red: 0.45, green: 0.93, blue: 0.52)
    private let ink = Color(red: 0.90, green: 0.93, blue: 0.95)

    private var fontSize: CGFloat {
        let sizes: [CGFloat] = [11, 12, 14, 16]
        let i = min(max(fontStep, 0), sizes.count - 1)
        return sizes[i]
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部状态行（自带，不依赖导航栏）
            HStack(spacing: 6) {
                Circle()
                    .fill(bash.ready ? Color.green : Color.orange)
                    .frame(width: 6, height: 6)
                Text("console")
                    .font(ThemeFonts.mono(11, weight: .bold))
                    .foregroundStyle(green)
                Text(con.cwd)
                    .font(ThemeFonts.mono(11))
                    .foregroundStyle(ink.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 4)
                Button {
                    fontStep = (fontStep + 1) % 4
                } label: {
                    Text("Aa")
                        .font(ThemeFonts.mono(11, weight: .bold))
                        .foregroundStyle(ink)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                Button {
                    con.clear()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(ink.opacity(0.8))
                        .frame(width: 26, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .background(barBG)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(con.lines) { l in
                            Text(l.text.isEmpty ? " " : l.text)
                                .font(ThemeFonts.mono(fontSize))
                                .foregroundStyle(color(l.kind))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .id(l.id)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                }
                .onChange(of: con.lines.count) { _, _ in
                    withAnimation { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 1)

            // 输入行：固定在窗口底部，键盘弹出时跟着内容区上移
            HStack(spacing: 4) {
                Text("$")
                    .font(ThemeFonts.mono(fontSize, weight: .bold))
                    .foregroundStyle(green)
                TextField("命令…", text: $input)
                    .font(ThemeFonts.mono(fontSize))
                    .foregroundStyle(ink)
                    .tint(green)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.send)
                    .focused($focused)
                    .onSubmit { submit() }
                Button {
                    submit()
                } label: {
                    Image(systemName: "return")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ink)
                        .frame(width: 30, height: 24)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(barBG)
        }
        .background(bg)
        .environment(\.colorScheme, .dark)
        .onAppear { BashKernel.shared.boot() }
    }

    private func color(_ k: ConsoleLine.Kind) -> Color {
        switch k {
        case .input:  return green
        case .output: return ink
        case .error:  return Color(red: 1.00, green: 0.48, blue: 0.45)
        }
    }

    private func submit() {
        let cmd = input.trimmingCharacters(in: .whitespaces)
        guard !cmd.isEmpty else { return }
        input = ""
        if cmd == "clear" {
            con.clear()
            return
        }
        con.append(.input, "\(con.cwd) $ \(cmd)")
        Task {
            // 优先真 bash，出错则回退内置解释器
            var out = await BashKernel.shared.run(cmd)
            if out.hasPrefix("error:") {
                let fallback = await con.exec(cmd)
                if !fallback.isEmpty { out = fallback }
            }
            if !out.isEmpty { con.append(.output, out) }
        }
    }
}

// MARK: - 时钟

@MainActor
struct ClockApp: View {
    @State private var now = Date()

    var body: some View {
        GeometryReader { g in
            let fs = min(g.size.height * 0.34, g.size.width * 0.22, 64)
            VStack(spacing: 6) {
                Text(now, style: .time)
                    .font(.system(size: max(22, fs), weight: .thin, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                Text(now, style: .date)
                    .font(ThemeFonts.font(.macos, size: max(11, fs * 0.26)))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(.horizontal, 10)
            .frame(width: g.size.width, height: g.size.height)
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            now = Date()
        }
    }
}

// MARK: - 计算器

@MainActor
struct CalculatorApp: View {
    @State private var expr = ""
    @State private var result = ""

    private let keys: [[String]] = [
        ["7", "8", "9", "÷"],
        ["4", "5", "6", "×"],
        ["1", "2", "3", "-"],
        ["C", "0", "=", "+"]
    ]

    var body: some View {
        VStack(spacing: 8) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(expr.isEmpty ? "0" : expr)
                    .font(.system(size: 26, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                if !result.isEmpty {
                    Text("= " + result)
                        .font(.system(size: 17, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 12)

            GeometryReader { g in
                let rowH = max(28, (g.size.height - 18) / 4)
                VStack(spacing: 6) {
                    ForEach(0..<4, id: \.self) { r in
                        HStack(spacing: 6) {
                            ForEach(0..<4, id: \.self) { c in
                                let k = keys[r][c]
                                Button {
                                    tap(k)
                                } label: {
                                    Text(k)
                                        .font(.system(size: min(20, max(13, rowH * 0.45)), weight: .medium))
                                        .foregroundStyle(.primary)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: rowH)
                                        .background(Color(.secondarySystemBackground),
                                                    in: RoundedRectangle(cornerRadius: 9))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(width: g.size.width, height: g.size.height, alignment: .top)
            }
            .padding(.horizontal, 8)
        }
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    private func tap(_ k: String) {
        switch k {
        case "C":
            expr = ""; result = ""
        case "=":
            result = calc(expr)
        default:
            expr += k
        }
    }

    private func calc(_ s: String) -> String {
        guard !s.isEmpty else { return "" }
        let norm = s.replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "-", with: "+-")
        var total = 0.0
        for part in norm.split(separator: "+") {
            let p = String(part)
            var prod = 1.0
            let factors = p.split(separator: "*")
            if factors.isEmpty { continue }
            for f in factors {
                var divs = f.split(separator: "/")
                if divs.isEmpty { continue }
                prod *= Double(divs.removeFirst()) ?? 0
                for d in divs {
                    let v = Double(d) ?? 1
                    if v == 0 { return "错误" }
                    prod /= v
                }
            }
            total += prod
        }
        if total == total.rounded() { return String(Int(total)) }
        return String(format: "%.4f", total)
    }
}

// MARK: - 日历

@MainActor
struct CalendarApp: View {
    @State private var month = Date()

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button { shift(-1) } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 30, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                Text(month, format: .dateTime.year().month())
                    .font(ThemeFonts.font(.macos, size: 15, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Button { shift(1) } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 30, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)

            ScrollView(.vertical, showsIndicators: false) {
                let cells = monthCells()
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 4) {
                    ForEach(["日", "一", "二", "三", "四", "五", "六"], id: \.self) { w in
                        Text(w).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    ForEach(0..<cells.count, id: \.self) { i in
                        if let d = cells[i] {
                            let isToday = Calendar.current.isDateInToday(d)
                            Text("\(Calendar.current.component(.day, from: d))")
                                .font(.system(size: 13, weight: isToday ? .bold : .regular))
                                .foregroundStyle(isToday ? .white : .primary)
                                .frame(width: 28, height: 28)
                                .background(isToday ? Color.accentColor : Color.clear, in: Circle())
                        } else {
                            Color.clear.frame(width: 28, height: 28)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
        .padding(.top, 10)
        .background(Color(.systemBackground))
    }

    private func shift(_ n: Int) {
        month = Calendar.current.date(byAdding: .month, value: n, to: month) ?? month
    }

    private func monthCells() -> [Date?] {
        let cal = Calendar.current
        guard let start = cal.date(from: cal.dateComponents([.year, .month], from: month)),
              let range = cal.range(of: .day, in: .month, for: start) else { return [] }
        let firstWeek = cal.component(.weekday, from: start) - 1
        var out: [Date?] = Array(repeating: nil, count: firstWeek)
        for d in range { out.append(cal.date(byAdding: .day, value: d - 1, to: start)) }
        return out
    }
}

// MARK: - 记事

@MainActor
struct NotesApp: View {
    @AppStorage("decor.notes") private var notes = ""
    @State private var text = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $text)
                .font(ThemeFonts.font(.macos, size: 14))
                .foregroundStyle(scheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.88))
                .scrollContentBackground(.hidden)
                .background(scheme == .dark ? Color(white: 0.11) : Color(white: 0.99))
                .padding(6)
            HStack {
                Text("\(text.count) 字")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("保存") { notes = text }
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.16), in: Capsule())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(scheme == .dark ? Color(white: 0.13) : Color(white: 0.95))
        }
        .onAppear { text = notes }
    }
}

// MARK: - 文件（work 目录）

@MainActor
struct FilesApp: View {
    @State private var files: [(String, Int)] = []

    var body: some View {
        List {
            if files.isEmpty {
                Text("work/ 目录是空的").foregroundStyle(.secondary)
            }
            ForEach(files, id: \.0) { f in
                HStack {
                    Image(systemName: "doc.text")
                    Text(f.0).lineLimit(1)
                    Spacer()
                    Text(byteText(f.1)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        let work = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("work")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? []
        files = names.sorted().map { n in
            let sz = (try? FileManager.default.attributesOfItem(
                atPath: work.appendingPathComponent(n).path)[.size] as? Int) ?? 0
            return (n, sz)
        }
    }

    private func byteText(_ b: Int) -> String {
        if b > 1024 * 1024 { return String(format: "%.1f MB", Double(b) / 1048576) }
        if b > 1024 { return String(format: "%.1f KB", Double(b) / 1024) }
        return "\(b) B"
    }
}

// MARK: - 占位

@MainActor
struct DecorPlaceholder: View {
    let name: String

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 8) {
                Spacer(minLength: 0)
                Image(systemName: "app.fill")
                    .font(.system(size: min(34, g.size.height * 0.22)))
                    .foregroundStyle(.secondary)
                Text(name)
                    .font(ThemeFonts.font(.macos, size: 16, weight: .semibold))
                    .lineLimit(1)
                Text("这是桌面装饰")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .background(Color(.systemBackground))
    }
}
