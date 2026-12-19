import SwiftUI

// MARK: - 运行设置（按文件管理参数 / stdin / 支持情况）
//
// ScriptsView 与 RunSheet 共用：参数和 stdin 都存在 `ScriptRunOptionsStore` 里，
// 按文件 key 分开保存，换文件不会串；支持情况直接写清楚，不假装支持。

/// 一行小标签：支持 / 不支持 / 说明
@MainActor
struct ScriptCapabilityRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

/// 支持情况卡片：运行时 + 参数 + 标准输入 + 明确的限制
@MainActor
struct ScriptCapabilityCard: View {
    let kind: ScriptRuntimeKind
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScriptCapabilityRow(symbol: "cpu", tint: .blue,
                                title: "运行时",
                                detail: kind.runtimeName)
            ScriptCapabilityRow(symbol: kind.supportsArgs ? "checkmark.circle.fill" : "minus.circle",
                                tint: kind.supportsArgs ? .green : .secondary,
                                title: kind.supportsArgs ? "参数：支持" : "参数：不支持",
                                detail: kind.argsDetail)
            ScriptCapabilityRow(symbol: kind.supportsStdin ? "checkmark.circle.fill" : "minus.circle",
                                tint: kind.supportsStdin ? .green : .secondary,
                                title: kind.supportsStdin ? "标准输入：支持" : "标准输入：不支持",
                                detail: kind.stdinDetail)
            ForEach(kind.limits, id: \.self) { line in
                ScriptCapabilityRow(symbol: "exclamationmark.triangle.fill",
                                    tint: .orange,
                                    title: "注意",
                                    detail: line)
            }
            if !compact {
                Text("参数写法：空格分隔；含空格的参数用单/双引号包起来，如 \"hello world\" 'it\\'s'；支持 \\n \\t 转义。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 参数解析结果的即时反馈（合法显示解析后的 argv，非法直接把原因顶出来）
@MainActor
struct ScriptArgPreview: View {
    let argsText: String

    var body: some View {
        switch parse() {
        case .success(let list):
            if list.isEmpty {
                Text("当前没有参数")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Text("解析为 \(list.count) 个参数：" + list.map { "「\($0)」" }.joined(separator: " "))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        case .failure(let err):
            Text("参数无法解析：\(err.localizedDescription)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private enum ParseResult {
        case success([String])
        case failure(Error)
    }

    private func parse() -> ParseResult {
        do { return .success(try ScriptArgs.tokenize(argsText)) }
        catch { return .failure(error) }
    }
}

/// 运行设置面板：参数 + 标准输入 + 支持情况，底部可重置本文件的设置
@MainActor
struct ScriptRunOptionsPanel: View {
    let fileKey: String
    let kind: ScriptRuntimeKind
    @ObservedObject private var store = ScriptRunOptionsStore.shared

    private var argsBinding: Binding<String> {
        Binding(get: { store.options(for: fileKey).argsText },
                set: { store.setArgsText($0, for: fileKey) })
    }
    private var stdinBinding: Binding<String> {
        Binding(get: { store.options(for: fileKey).stdin },
                set: { store.setStdin($0, for: fileKey) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("命令行参数")
                    .font(.system(size: 12, weight: .semibold))
                if kind.supportsArgs {
                    TextField(kind == .python ? "如 --count 3 \"hello world\"" : "如 a \"b c\"",
                              text: argsBinding)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    ScriptArgPreview(argsText: argsBinding.wrappedValue)
                } else {
                    Text(kind.argsDetail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("标准输入（只作用于本次运行）")
                    .font(.system(size: 12, weight: .semibold))
                if kind.supportsStdin {
                    TextEditor(text: stdinBinding)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: 96)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.secondary.opacity(0.25))
                        }
                    Text(kind == .python
                         ? "每行会排进 input() / sys.stdin 队列；脚本结束时没被读掉的行会被丢弃，不会带到下一个脚本。"
                         : kind.stdinDetail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(kind.stdinDetail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("支持情况")
                    .font(.system(size: 12, weight: .semibold))
                ScriptCapabilityCard(kind: kind)
            }

            Button(role: .destructive) {
                store.reset(for: fileKey)
            } label: {
                Label("清空这个文件的参数与输入", systemImage: "eraser")
                    .font(.system(size: 12.5))
            }
            .disabled(store.options(for: fileKey).isDefault)
        }
    }
}

/// 以 sheet 形式弹出运行设置（ScriptsView / RunSheet 共用）
@MainActor
struct ScriptRunOptionsSheet: View {
    let fileKey: String
    let title: String
    let kind: ScriptRuntimeKind
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                ScriptRunOptionsPanel(fileKey: fileKey, kind: kind)
                    .padding(16)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .fontWeight(.medium)
                }
            }
        }
    }
}
