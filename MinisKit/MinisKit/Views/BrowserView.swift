import SwiftUI

@MainActor
struct BrowserView: View {
    @State private var address = ""
    @ObservedObject private var bus = BrowserBus.shared
    @State private var failure = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if !bus.isOpen { BrowserControlBar() }
            HStack(spacing: 8) {
                TextField("输入网址或搜索", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .disabled(bus.isAIDriving || bus.isOpen)
                    .onSubmit { go() }
                Button {
                    go()
                } label: {
                    Image(systemName: "arrow.right.circle.fill").font(.title2)
                }
                .accessibilityLabel("前往")
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || bus.isAIDriving || bus.isOpen)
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

            if !failure.isEmpty { Text(failure).font(.caption).foregroundStyle(.red) }
            ZStack {
                if bus.isOpen {
                    Button("在此页继续浏览") { bus.closeByUser() }
                } else if !bus.urlText.isEmpty {
                    BrowserPanel(webView: bus.webView)
                        .allowsHitTesting(!bus.isAIDriving)
                        .accessibilityHidden(bus.isAIDriving)
                } else {
                    ContentUnavailableView("输入网址开始", systemImage: "safari")
                }
                if bus.loading { ProgressView().padding().background(.regularMaterial, in: Capsule()).allowsHitTesting(false) }
                if let error = bus.siteError {
                    Text(error).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !bus.isOpen { BrowserHistoryControls() }
        }
        .navigationTitle("浏览器")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { address = bus.urlText }
        .onChange(of: bus.urlText) { _, url in
            if !focused { address = url; failure = "" }
        }
    }

    private func go() {
        guard !bus.isOpen, !bus.isAIDriving else { return }
        guard bus.browseByUser(address) else {
            failure = "请输入有效的 http 或 https 地址"
            return
        }
        failure = ""
        focused = false
        address = bus.urlText
    }
}
