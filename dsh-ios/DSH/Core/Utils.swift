import SwiftUI
import UIKit

extension View {
    /// 强制收起键盘
    func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil)
    }
}

/// 统一卡片背景，避免深色模式下出现黑块
extension Color {
    static var cardBG: Color { Color(.secondarySystemBackground) }
    static var pageBG: Color { Color(.systemBackground) }
}

/// 键盘上方的「完成」按钮
struct KeyboardDoneBar: ToolbarContent {
    var action: () -> Void

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("完成", action: action)
                .fontWeight(.medium)
        }
    }
}
