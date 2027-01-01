import SwiftUI
import UIKit

/// Keep the context-menu/result builders outside ChatView's already-large ScrollView.
@MainActor struct ChatTimelineMessage: View {
    let message: ChatMessage
    let streaming: Bool
    let title: String
    let rowTextColor: Color
    let rowSubColor: Color
    let onDark: Bool
    let showMemory: Bool
    let canRegenerate: Bool
    let onQuote: (ChatMessage) -> Void
    let onEdit: (ChatMessage) -> Void
    let onNotice: (String) -> Void
    @EnvironmentObject private var state: AppState

    var body: some View {
        MessageRow(msg: message, isStreaming: streaming, onRetry: nil,
                   onQuote: onQuote, rowTextColor: rowTextColor,
                   rowSubColor: rowSubColor, onDark: onDark,
                   onBookmark: { item in PersonalStore.shared.addBookmark(item.text, from: title) })
            .equatable()
            .contextMenu { menu }
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var menu: some View {
        if !message.text.isEmpty {
            Button { UIPasteboard.general.string=message.text } label: {
                Label("复制这条",systemImage:"doc.on.doc")
            }
        }
        if showMemory {
            Button {
                let ok=MemoryStore.shared.remember(message.text)
                onNotice(ok ? "已写入今日日志，可在任务 → 记忆中隐藏。":"记忆写入失败，请检查记忆目录。")
            } label: {Label("记住这条",systemImage:"brain")}
        }
        if !message.text.isEmpty {
            Button("朗读",systemImage:"speaker.wave.2"){ Speech.shared.say(message.text) }
            Button("停止朗读",systemImage:"speaker.slash"){ Speech.shared.stop() }
            Button("收藏",systemImage:"bookmark") {
                PersonalStore.shared.addBookmark(message.text,from:title);onNotice("已添加收藏")
            }
            ShareLink(item:message.text){Label("分享消息",systemImage:"square.and.arrow.up")}
            Button {onQuote(message)} label:{Label("引用回复",systemImage:"quote.bubble")}
        }
        if message.role == .user && !state.isGroupConversation && !state.isRunningContext {
            Button {onEdit(message)} label:{Label("编辑文本",systemImage:"pencil")}
        }
        if canRegenerate {
            Button {ChatEngine.shared.regenerate(state)} label:{Label("重新生成",systemImage:"arrow.clockwise")}
        }
        Divider()
        Button {
            if state.branchConversation()==nil {onNotice("当前任务结束后才能创建分支")}
        } label:{Label("分支对话",systemImage:"arrow.triangle.branch")}
    }
}

@MainActor struct ChatTimelineToolSummary: View {
    let messages: [ChatMessage]
    let id: UUID
    @Binding var expanded: Set<UUID>
    var body: some View {
        LumoReceiptGroup(messages:messages,
                         expanded:Binding(get:{expanded.contains(id)},set:{on in
            if on {expanded.insert(id)} else {expanded.remove(id)}
        }))
    }
}
