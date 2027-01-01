import SwiftUI

/// 不注入主界面依赖，不加载历史、扩展或用户配置。
@MainActor
struct LumoRecoveryView: View {
    let diagnostic: String
    let retry: () -> Void
    @State private var stay = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "shield.lefthalf.filled").font(.largeTitle).foregroundStyle(.tint)
                Text(stay ? "仅恢复页" : "Lumo 启动保护").font(.title.bold())
                Text(diagnostic)
                Text("此页不会加载对话、运行模型或启动服务，也不会删除记录或重置设置。")
                    .foregroundStyle(.secondary)
                if stay {
                    Text("下次打开仍会停在这里，直到你选择尝试正常启动。")
                    Button("返回启动选项") { stay = false }.buttonStyle(.bordered)
                } else {
                    Button("尝试正常启动", action: retry).buttonStyle(.borderedProminent)
                    Button("暂时仅打开恢复页") { stay = true }.buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
            .frame(maxWidth: 440, alignment: .leading)
            .padding(28)
        }
        .frame(maxWidth: .infinity)
    }
}
