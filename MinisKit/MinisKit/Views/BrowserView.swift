import SwiftUI

struct BrowserView: View {
    @State private var address = ""
    @ObservedObject private var bus=BrowserBus.shared
    @State private var failure=""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("输入网址或搜索", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { go() }
                Button {
                    go()
                } label: {
                    Image(systemName: "arrow.right.circle.fill").font(.title2)
                }
                .disabled(address.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || bus.loading || bus.isAIDriving || bus.isOpen)
                // 浏览器外观 / 视口 / Cookie 设置入口（与侧栏、设置页指向同一个视图）。
                NavigationLink {
                    LumoBrowserSettings()
                } label: {
                    Image(systemName: "gearshape").font(.title3)
                }
                .accessibilityLabel("浏览器设置")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            ZStack {
                if bus.isOpen {
                    Button("在此页继续浏览") {bus.closeByUser()}
                } else if !bus.urlText.isEmpty {
                    BrowserPanel(webView: bus.webView)
                } else {
                    ContentUnavailableView("输入网址开始", systemImage: "safari")
                }
                if bus.loading { ProgressView().padding().background(.regularMaterial,in:Capsule()) }
                if let error=bus.siteError {Text(error).padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:12))}
                if !failure.isEmpty {Text(failure).foregroundStyle(.red).padding().background(.background)}
            }
        }
        .navigationTitle("浏览器")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func go() {
        var s = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        if !s.contains("://") {
            if s.contains(".") && !s.contains(" ") {
                s = "https://" + s
            } else {
                let q = s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                s = "https://www.bing.com/search?q=" + q
            }
        }
        guard let u=URL(string:s),let scheme=u.scheme?.lowercased(),["http","https"].contains(scheme),u.host != nil else {failure="请输入有效的 http 或 https 地址";return}
        failure="";focused=false
        Task {
            let result=await bus.navigate(u.absoluteString)
            if result.hasPrefix("error:") {failure=result}
        }
    }
}
