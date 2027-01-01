import SwiftUI
import UIKit

// Keep the field, controls and optional previews as concrete SwiftUI boundaries.
// Draft, focus, attachment ownership and outgoing message validation stay with ChatView.
@MainActor struct ChatComposerField: View {
    @Binding var draft: String
    @Binding var tray: Bool
    var focus: FocusState<Bool>.Binding
    let compact: Bool
    var body: some View {
        TextField("给 Lumo 发消息", text: $draft, axis: .vertical)
            .lineLimit(1...(compact ? 2 : 6))
            .focused(focus)
            .font(.body).frame(minHeight: 32).padding(.horizontal, 7)
            .accessibilityLabel("消息正文")
            .onChange(of: draft) { _, _ in tray = false }
    }
}

@MainActor struct ChatComposerIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName:symbol).font(.system(size:17,weight:.medium)).foregroundStyle(.secondary)
            .frame(width:36,height:36).background(Color(uiColor:.secondarySystemBackground),in:Circle())
            .frame(width:44,height:44).contentShape(Rectangle())
    }
}

@MainActor struct ChatComposerPhrases: View {
    let items: [Phrase]
    let choose: (Phrase) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators:false) {
            HStack(spacing:6) {
                ForEach(items) { item in
                    Button(item.title) { choose(item) }
                        .font(.footnote.weight(.medium)).buttonStyle(.plain)
                        .padding(.horizontal,11).padding(.vertical,6)
                        .background(Color.primary.opacity(0.06),in:Capsule())
                        .foregroundStyle(.secondary)
                }
            }.padding(.horizontal,12)
        }.frame(height:36)
    }
}

@MainActor struct ChatComposerQuote: View {
    let quote: ChatMessage
    let clear: () -> Void
    var body: some View {
        HStack(alignment:.top,spacing:9) {
            VStack(alignment:.leading,spacing:4) {
                Label(quote.role == .user ? "引用你的话" : "引用回复",systemImage:quote.role == .user ? "person.fill" : "sparkles")
                    .font(.caption.weight(.medium)).foregroundStyle(.tint)
                Text(verbatim:String(quote.text.prefix(320))).font(.footnote).lineLimit(3)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Button(action:clear){ Image(systemName:"xmark.circle.fill").frame(width:44,height:44) }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("取消引用")
        }
        .padding(.leading,12).padding(.vertical,6)
        .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:15))
        .padding(.horizontal,12)
    }
}

@MainActor struct ChatComposerMedia: View {
    @Binding var image: Data?
    @Binding var text: String?
    @Binding var filename: String?
    var body: some View {
        HStack(spacing:10) {
            if let data=image { imagePreview(data) }
            if text != nil { filePreview }
            Spacer(minLength:0)
        }.padding(.horizontal,12).padding(.top,5)
    }
    private func imagePreview(_ data:Data) -> some View {
        HStack(spacing:2) {
            LumoChatThumbnail(data:data,messageID:nil,pixels:210)
                .frame(width:56,height:56).clipShape(RoundedRectangle(cornerRadius:9))
            Button { image=nil } label:{Image(systemName:"xmark.circle.fill").frame(width:38,height:44)}
                .accessibilityLabel("移除图片")
        }
    }
    private var filePreview: some View {
        HStack(spacing:6) {
            Image(systemName:"doc.text.fill").foregroundStyle(.tint)
            Text(filename ?? "文件").font(.footnote).lineLimit(1)
            Button {text=nil;filename=nil} label: {Image(systemName:"xmark.circle.fill").frame(width:38,height:44)}
                .accessibilityLabel("移除文件")
        }.padding(.leading,10).background(Color(uiColor:.secondarySystemBackground),in:Capsule())
    }
}

@MainActor struct ChatComposerAdd: View {
    enum Action { case prompts, photo, camera, file, workspace }
    let phrases: [Phrase]
    let onTap: (Action) -> Void
    let onPhrase: (Phrase) -> Void
    let onPlugin: (String) -> Void
    var body: some View {
        Menu {
            if !phrases.isEmpty { templates }
            Button("提示词模板",systemImage:"text.bubble"){onTap(.prompts)}
            Button("照片",systemImage:"photo"){onTap(.photo)}
            Button("拍照",systemImage:"camera"){onTap(.camera)}
            Button("从「文件」导入",systemImage:"folder"){onTap(.file)}
            Button("工作区文件",systemImage:"internaldrive"){onTap(.workspace)}
            plugins
        } label: { ChatComposerIcon(symbol:"plus") }
        .accessibilityLabel("添加附件或提示词")
    }
    private var templates: some View {
        Menu("快捷语",systemImage:"text.quote") {
            ForEach(phrases) { p in Button(p.title){onPhrase(p)} }
        }
    }
    @ViewBuilder private var plugins:some View {
        let entries=PluginNativeUI.items(kind:.shortcutAction)
        if !entries.isEmpty {
            Divider()
            ForEach(Array(entries.enumerated()),id:\.offset) { _,entry in
                Button(entry.item.title,systemImage:entry.item.symbol){onPlugin(entry.item.payload)}
            }
        }
    }
}

@MainActor struct ChatComposerVoice: View {
    @ObservedObject private var voice=VoiceInput.shared
    @Binding var draft:String
    let owner:UUID
    let error:(String)->Void
    var body:some View {
        Button(action:toggle) {
            ChatComposerIcon(symbol:voice.starting ? "hourglass" : voice.recording ? "waveform" : "mic.fill")
        }
        .accessibilityLabel(voice.starting ? "取消启动听写" : voice.recording ? "停止听写" : "语音输入")
        .onChange(of: voice.error) { _, message in if let message { error(message) } }
    }
    private func toggle() {
        if voice.recording || voice.starting { voice.stop();return }
        let original=draft, expected=owner
        voice.toggle { value in
            guard AppState.shared.currentID == expected else {return}
            draft=original.isEmpty ? value : original + " " + value
        }
    }
}

@MainActor struct ChatComposerSend: View {
    let busy:Bool
    let enabled:Bool
    let action:()->Void
    var body: some View {
        Button(action:action) {
            Image(systemName:busy ? "stop.fill" : "arrow.up").font(.body.weight(.bold))
                .foregroundStyle(Color(uiColor:.systemBackground))
                .frame(width:38,height:38)
                .background(busy ? Color.red : Color.primary.opacity(enabled ? 1 : 0.18),in:Circle())
                .frame(width:44,height:44)
        }.accessibilityLabel(busy ? "停止" : "发送")
         .disabled(!busy && !enabled)
    }
}
