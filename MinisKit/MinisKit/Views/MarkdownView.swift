import SwiftUI
import UIKit

/// 轻量 Markdown 渲染：代码块、标题、列表、粗体、行内代码。
/// 不引第三方，按行切块自己画。
struct MarkdownView: View {
    let text: String
    var fontSize: CGFloat = 15
    /// 背景是深色时传浅色，保证可读
    var textColor: Color = .primary

    @State private var cachedText = ""
    @State private var cachedBlocks: [Block] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if cachedText != text {
                // Cold cells have real text on the first pass, no empty-to-large relayout.
                Text(verbatim:text).font(.system(size:fontSize)).foregroundStyle(textColor)
                    .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            } else {
                ForEach(cachedBlocks.indices,id:\.self) { i in block(cachedBlocks[i]) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: text) {
            guard cachedText != text else { return }
            let source = text
            // 流式增量小于此间隔只替换 pending task，不启动全文解析，避免解析任务堆积。
            if !cachedText.isEmpty {
                do { try await Task.sleep(nanoseconds: 240_000_000) }
                catch { return }
            }
            guard !Task.isCancelled, source == text else { return }
            let parsed = await Task.detached(priority: .utility) { Self.parse(source) }.value
            guard !Task.isCancelled, source == text else { return }
            cachedText = source
            cachedBlocks = parsed
        }
    }

    // MARK: 分块

    private enum Block: Sendable {
        case code(String, String)     // 语言, 内容
        case heading(Int, String)
        case bullet([String])
        case ordered([String])
        case quote(String)
        case table([[String]])
        case rule
        case paragraph(String)
    }

    private static func parse(_ text: String) -> [Block] {
        var out: [Block] = []
        let lines = text.components(separatedBy: "\n")
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 代码块
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3))
                    .trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count,
                      !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[i])
                    i += 1
                }
                i += 1 // 跳过结束栅栏
                out.append(.code(lang, body.joined(separator: "\n")))
                continue
            }

            // 分隔线
            if trimmed == "---" || trimmed == "***" {
                out.append(.rule)
                i += 1
                continue
            }

            // 标题
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" }).count
                if hashes <= 6 {
                    let body = trimmed.drop(while: { $0 == "#" })
                        .trimmingCharacters(in: .whitespaces)
                    out.append(.heading(min(hashes, 3), body))
                    i += 1
                    continue
                }
            }

            // 引用
            if trimmed.hasPrefix(">") {
                var body: [String] = []
                while i < lines.count,
                      lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    body.append(lines[i].trimmingCharacters(in: .whitespaces)
                        .drop(while: { $0 == ">" })
                        .trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                out.append(.quote(body.joined(separator: "\n")))
                continue
            }

            // 表格
            if trimmed.hasPrefix("|"), trimmed.hasSuffix("|") {
                var rows: [[String]] = []
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    guard l.hasPrefix("|") else { break }
                    let cells = l.split(separator: "|", omittingEmptySubsequences: true)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    // 跳过 |---|---| 分隔行
                    if !cells.allSatisfy({ $0.allSatisfy { c in c == "-" || c == ":" } }) {
                        rows.append(cells)
                    }
                    i += 1
                }
                if !rows.isEmpty { out.append(.table(rows)) }
                continue
            }

            // 无序列表
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                var items: [String] = []
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    guard l.hasPrefix("- ") || l.hasPrefix("* ") else { break }
                    items.append(String(l.dropFirst(2)))
                    i += 1
                }
                out.append(.bullet(items))
                continue
            }

            // 有序列表
            if trimmed.firstMatchOrderedMarker() {
                var items: [String] = []
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    guard let body = l.strippingOrderedMarker() else { break }
                    items.append(body)
                    i += 1
                }
                out.append(.ordered(items))
                continue
            }

            // 空行
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 段落：连续非空行合并
            var para: [String] = []
            while i < lines.count {
                let l = lines[i].trimmingCharacters(in: .whitespaces)
                if l.isEmpty { break }
                if l.hasPrefix("```") || l.hasPrefix("#") || l.hasPrefix(">")
                    || l.hasPrefix("|") || l.hasPrefix("- ") || l.hasPrefix("* ")
                    || l.firstMatchOrderedMarker() || l == "---" { break }
                para.append(l)
                i += 1
            }
            if !para.isEmpty {
                out.append(.paragraph(para.joined(separator: " ")))
            }
        }
        return out
    }

    // MARK: 渲染

    @ViewBuilder
    private func block(_ b: Block) -> some View {
        switch b {
        case .code(let lang, let code):
            CodeBlockView(lang: lang, code: code)

        case .heading(let level, let t):
            Text(inline(t))
                .font(.system(size: level == 1 ? fontSize + 6
                              : level == 2 ? fontSize + 3 : fontSize + 1,
                              weight: .semibold))
                .foregroundStyle(textColor)
                .padding(.top, 2)

        case .bullet(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                    HStack(alignment: .top, spacing: 7) {
                        Text("•")
                            .font(.system(size: fontSize))
                            .foregroundStyle(.secondary)
                        Text(inline(it))
                            .font(.system(size: fontSize))
                            .foregroundStyle(textColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .ordered(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, it in
                    HStack(alignment: .top, spacing: 7) {
                        Text("\(idx + 1).")
                            .font(.system(size: fontSize, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(inline(it))
                            .font(.system(size: fontSize))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .quote(let t):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.secondary.opacity(0.65))
                    .frame(width: 3)
                Text(inline(t))
                    .font(.system(size: fontSize - 1))
                    .foregroundStyle(textColor.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)

        case .table(let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                        HStack(spacing: 0) {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(inline(cell))
                                    .font(.system(size: fontSize - 2,
                                                  weight: idx == 0 ? .semibold : .regular))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .frame(minWidth: 60, alignment: .leading)
                            }
                        }
                        .background(idx == 0
                                    ? Color.secondary.opacity(0.12)
                                    : Color.clear)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.2))
                }
            }

        case .rule:
            Divider().padding(.vertical, 2)

        case .paragraph(let t):
            Text(inline(t))
                .font(.system(size: fontSize))
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 行内：粗体 / 斜体 / 行内代码 / 链接
    private func inline(_ s: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
    }
}

// MARK: - 代码块

struct CodeBlockView: View {
    let lang: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(lang.isEmpty ? "代码" : lang)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        copied = false
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9))
                        Text(copied ? "已复制" : "复制")
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.08))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.secondary.opacity(0.15))
        }
    }
}

// MARK: - 辅助

private extension String {
    func firstMatchOrderedMarker() -> Bool {
        guard let dot = firstIndex(of: ".") else { return false }
        let head = self[..<dot]
        return !head.isEmpty && head.allSatisfy { $0.isNumber }
    }

    func strippingOrderedMarker() -> String? {
        guard let dot = firstIndex(of: ".") else { return nil }
        let head = self[..<dot]
        guard !head.isEmpty, head.allSatisfy({ $0.isNumber }) else { return nil }
        return String(self[index(after: dot)...]).trimmingCharacters(in: .whitespaces)
    }
}
