import SwiftUI
import UIKit

@MainActor struct LumoBubbleContent: View {
    enum Kind {case user,assistant,system}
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
        }
    }
    private var userBody: some View {
        HStack(spacing:0){Spacer(minLength:24)
            VStack(alignment:.trailing,spacing:6){
                if let data=message.imageData {LumoChatThumbnail(data:data,messageID:message.id,pixels:900).frame(maxHeight:190).clipShape(RoundedRectangle(cornerRadius:12))}
                attachment
                textView(.white)
                    .background {
                        if plain && minimal {
                            RoundedRectangle(cornerRadius:19,style:.continuous).fill(Color(uiColor:.secondarySystemBackground))
                                .overlay(RoundedRectangle(cornerRadius:19).strokeBorder(Color.primary.opacity(0.08)))
                        } else if plain {
                            LumoPalette.gradient(palette,simple:minimal).clipShape(RoundedRectangle(cornerRadius:bubbleRadius,style:.continuous))
                        } else {RoundedRectangle(cornerRadius:bubbleRadius,style:.continuous).fill(theme.userBG)}
                    }
                    .overlay {if theme.bevel {RoundedRectangle(cornerRadius:theme.bubbleRadius).strokeBorder(Color.white.opacity(0.35),lineWidth:1)}}
                    .overlay {if !plain && !theme.bevel && theme.borderWidth>0 {RoundedRectangle(cornerRadius:bubbleRadius).strokeBorder(theme.accent.opacity(0.4),lineWidth:theme.borderWidth)}}
            }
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
                textView(textColor)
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
    @ViewBuilder private func textView(_ color:Color)->some View {
        let isLong=message.text.utf8.count>1500 && message.text.count>1500
        let visible=isLong && !expanded ? String(message.text.prefix(1500))+"\n\n…":message.text
        if !visible.isEmpty {
            if UserDefaults.standard.bool(forKey:"dev.noMarkdown") || (streaming && kind == .assistant) {
                Text(visible).font(.system(size:font)).foregroundStyle(color).textSelection(.enabled).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,14).padding(.vertical,9)
            } else {MarkdownView(text:visible,fontSize:font,textColor:color).textSelection(.enabled)}
            if kind == .assistant && isLong {Button(expanded ? "收起长回复":"展开全文 · \(message.text.count) 字"){setExpanded(!expanded)}.font(.caption).buttonStyle(.plain)}
        }
    }
}

@MainActor private func dateLabel(_ date: Date) -> String {
    date.formatted(date:.omitted,time:.shortened)
}
