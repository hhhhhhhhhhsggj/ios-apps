import SwiftUI
import UIKit

@MainActor struct LumoBubbleContent: View {
    enum Kind { case user, assistant, system, tool }
    let message: ChatMessage
    let kind: Kind
    let streaming: Bool
    let font: Double
    let textColor: Color
    let subColor: Color
    let surface: AnyShapeStyle
    let bubbleRadius: CGFloat
    let theme: ThemeStyle
    let plain: Bool
    let minimal: Bool
    let crisp: Bool
    let palette: Int
    let expanded: Bool
    let setExpanded: (Bool)->Void
    let artist: String
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        switch kind {
        case .user: userBody
        case .assistant: assistantBody
        case .system: systemBody
        case .tool: ToolReceipt(message: message)
        }
    }

    private var userBody: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 24)
            VStack(alignment: .trailing, spacing: 6) {
                if let data = message.imageData {
                    LumoChatThumbnail(data: data, messageID: message.id, pixels: 900)
                        .frame(maxHeight: 190)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                attachment
                if !message.text.isEmpty {
                    textView(plain && minimal ? .primary : .white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background { userBackground }
                        .overlay { userBorder }
                }
            }
        }
    }

    @ViewBuilder private var userBackground: some View {
        if plain && minimal {
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
                .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(Color.primary.opacity(0.08)))
        } else if plain {
            LumoPalette.gradient(palette, simple: minimal)
                .clipShape(RoundedRectangle(cornerRadius: bubbleRadius, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: bubbleRadius, style: .continuous).fill(theme.userBG)
        }
    }

    @ViewBuilder private var userBorder: some View {
        if theme.bevel {
            RoundedRectangle(cornerRadius: theme.bubbleRadius)
                .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
        } else if !plain && theme.borderWidth > 0 {
            RoundedRectangle(cornerRadius: bubbleRadius)
                .strokeBorder(theme.accent.opacity(0.4), lineWidth: theme.borderWidth)
        }
    }

    private var attachment:some View {
        Group {
            if let file=message.fileText {
                Label("\(message.fileName ?? "文件") · \(file.count) 字",systemImage:"doc.text.fill")
                    .font(.caption2).foregroundStyle(subColor).lineLimit(2).textSelection(.enabled)
            }
        }
    }
    private var assistantBody:some View {
        HStack(alignment:.top,spacing:9){
            VStack(alignment:.leading,spacing:7){
                identity
                if let reasoning=message.reasoning,!reasoning.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {ReasoningBubble(text:reasoning,textColor:subColor,onDark:theme.onDarkText != nil)}
                if !message.text.isEmpty { textView(textColor) }
                if !message.toolCalls.isEmpty && streaming {Label(toolText,systemImage:"wrench").font(.caption).foregroundStyle(subColor)}
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,4).padding(.vertical,3)
                .background {if theme.onDarkText != nil {RoundedRectangle(cornerRadius:14).fill(Color.black.opacity(0.36))}}
        }
    }
    private var identity:some View {
        Group {
            if message.localOrigin == nil && (!message.text.isEmpty || message.reasoning?.isEmpty == false) {
                HStack(spacing:7){Image(systemName:message.speaker == nil ? "sparkles":"person.crop.circle.fill").foregroundStyle(subColor)
                    Text(message.speaker ?? (artist.isEmpty ? "Lumo":artist)).font(.subheadline.weight(.semibold)).foregroundStyle(textColor)
                    if let date=message.at {Text(dateLabel(date)).font(.caption2).foregroundStyle(subColor)}}
            } else if message.text.isEmpty && message.toolCalls.isEmpty && streaming {
                HStack{ProgressView().controlSize(.small);Text("Lumo 正在思考…").foregroundStyle(subColor)}
            }
            if let origin=message.localOrigin {Label(localTitle(origin),systemImage:origin=="manual" ? "pencil.line":origin=="ai_say" ? "waveform.path":"exclamationmark.triangle").font(.caption.weight(.medium)).foregroundStyle(origin=="error" ? Color.orange:subColor)}
        }
    }
    private var toolText:String {message.toolCalls.map{ToolGuide.title($0.name)}.joined(separator:"、")}
    private var systemBody:some View {
        HStack {Spacer(minLength:0);Text(message.text).font(.caption2).foregroundStyle(plain ? AnyShapeStyle(subColor.opacity(0.8)) : AnyShapeStyle(.tertiary)).multilineTextAlignment(.center).padding(.horizontal,11).padding(.vertical,5).background(surface,in:Capsule()).overlay{if plain {Capsule().strokeBorder(LumoTheme.violet.opacity(0.16),lineWidth:0.6)}};Spacer(minLength:0)}
    }
    private func localTitle(_ value:String)->String {switch value {case "manual":return "手动插入 · 仅本地";case "ai_say":return "AI 进度";case "partial":return "暂停时的回复";case "notice":return "提示";default:return "请求失败"}}

    private func textView(_ color: Color) -> some View {
        // 只探测前 1500 个 Character；不在流式更新时遍历全文，也不截断组合字符。
        let prefix = message.text.prefix(1500)
        let isLong = prefix.endIndex != message.text.endIndex
        let collapsed = isLong && !expanded
        let visible = collapsed ? String(prefix) + "\n\n…" : message.text
        return VStack(alignment: .leading, spacing: 7) {
            // 截断可能切在表格或代码块中间，展开后再交给 Markdown 解析。
            if collapsed || streaming || UserDefaults.standard.bool(forKey: "dev.noMarkdown") {
                plainText(visible)
            } else {
                MarkdownView(text: visible, fontSize: font, textColor: color)
                    .textSelection(.enabled)
            }
            if isLong {
                Button(expansionTitle) { setExpanded(!expanded) }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.plain)
            }
        }
        .foregroundStyle(color)
    }

    private func plainText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: font))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, kind == .assistant ? 14 : 0)
            .padding(.vertical, kind == .assistant ? 9 : 0)
    }

    private var expansionTitle: String {
        if expanded { return kind == .user ? "收起长消息" : "收起长回复" }
        if streaming { return "展开全文 · 生成中" }
        return "展开全文 · \(message.text.count) 字"
    }
}

@MainActor private func dateLabel(_ date: Date) -> String {
    date.formatted(date:.omitted,time:.shortened)
}
