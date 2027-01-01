import SwiftUI

@MainActor
struct AboutView: View {
    @State private var taps = 0
    @State private var showDevHint = false
    @AppStorage("dev.unlocked") private var devUnlocked = false
    private let qqURL = "https://qun.qq.com/universal-share/share?ac=1&authKey=GXOvd9WpMeyyfuyd7oqE78svfrPj%2BekZC1bR%2BKw%2BO5vY9bq9jZ5xSTHeVDkskL79&busi_data=eyJncm91cENvZGUiOiIxMTI0MjYwOTcxIiwidG9rZW4iOiJOdjN4WmZ6TkEreExhZzJjMVdpbFQ3MGpEZlJHb2s1aGRlanZqWUI1MXFRMDBjYmdFbEpjRkx4WFJHWWJaV2s4IiwidWluIjoiMzc5MjIzMjc5NiJ9&data=NV9ZdHsuIrVaOCttMNdzBpJW1XERBgOnZtKGNWx9eaVp6EpceCBp3s3PtdTzAemc0cc6Gc-xiQoiSDaN_75Pyw&svctype=4&tempid=h5_group_info"

    private let repoURL = "https://github.com/hhhhhhhhhhsggj/ios-apps"

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 34))
                        .foregroundStyle(.tint)
                    Text("Lumo")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                    Text("iPhone 上的 AI Agent · 工具链全部本地")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("版本 " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"]
                                   as? String ?? "1.0"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            taps += 1
                            if taps >= 7 && !devUnlocked {
                                devUnlocked = true
                                showDevHint = true
                            }
                        }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section {
                if let u = URL(string: qqURL) {
                    Link(destination: u) {
                        HStack(spacing: 11) {
                            Image(systemName: "person.3.fill")
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(Color(red: 0.12, green: 0.63, blue: 0.96),
                                            in: RoundedRectangle(cornerRadius: 7))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("加入 QQ 群")
                                    .foregroundStyle(.primary)
                                Text("反馈问题、提需求")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                if let u = URL(string: repoURL) {
                    Link(destination: u) {
                        HStack(spacing: 11) {
                            Image(systemName: "chevron.left.forwardslash.chevron.right")
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(Color.black,
                                            in: RoundedRectangle(cornerRadius: 7))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("GitHub 开源地址")
                                    .foregroundStyle(.primary)
                                Text("111992939/ios-apps")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                if devUnlocked {
                    NavigationLink {
                        DeveloperView()
                    } label: {
                        HStack(spacing: 11) {
                            Image(systemName: "hammer.fill")
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(Color.red,
                                            in: RoundedRectangle(cornerRadius: 7))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("开发者选项")
                                    .foregroundStyle(.primary)
                                Text("高风险 · 谨慎使用")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                NavigationLink {
                    LicenseView()
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "doc.text.fill")
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Color.gray,
                                        in: RoundedRectangle(cornerRadius: 7))
                        Text("开源协议")
                    }
                }
            } header: {
                Text("社区")
            }

            Section {
                NavigationLink {
                    ExecutionEnvironmentView()
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(LumoTheme.indigo,
                                        in: RoundedRectangle(cornerRadius: 7))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("执行环境和隐私")
                                .foregroundStyle(.primary)
                            Text("文件系统 · 联网 · 后台 · 权限状态")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    }
                }
            } header: {
                Text("环境与隐私")
            }

            Section {
                row("工具", "\(ToolRunner.specs.count) 个")
                row("运行环境", "SwiftUI · 无第三方依赖")
                row("代码执行", "内置解释器 · Pyodide · washm · NodeMobile")
                row("联网", "只发往你配置的服务商与工具目标")
            } header: {
                Text("技术")
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .alert("开发者选项已开启", isPresented: $showDevHint) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("列表里出现了「开发者选项」。里面的开关会影响模型行为，出问题先来这里关掉。")
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
            Spacer()
            Text(v)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - 协议

struct LicenseView: View {
    private let text = """
    MIT License

    Copyright (c) 2026 Lumo

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in
    all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
    """

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .navigationTitle("MIT License")
        .navigationBarTitleDisplayMode(.inline)
    }
}
