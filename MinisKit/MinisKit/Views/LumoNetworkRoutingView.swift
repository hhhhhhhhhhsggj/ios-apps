import SwiftUI

// MARK: - 网络路由

@MainActor
struct LumoNetworkRoutingView: View {
    @ObservedObject private var model = LumoNetworkSettingsModel.shared

    var body: some View {
        Form {
            Section {
                Toggle("启用网络路由", isOn: $model.settings.routingEnabled)
                LumoNetworkValueRow(title: "当前状态", value: statusText)
            } footer: {
                LumoNetworkHint("关闭时模型、MCP 与网页请求全部按「跟随系统」发出；已有路由与自配代理暂停但保留。")
            }

            Section {
                Picker("默认路由", selection: defaultRouteBinding) {
                    Text("跟随系统").tag(LumoNetworkRoute?.some(.system))
                    Text("直连").tag(LumoNetworkRoute?.some(.direct))
                    ForEach(model.settings.proxies) { proxy in
                        Text("代理 · \(proxy.name)").tag(LumoNetworkRoute?.some(.proxy(proxy.id)))
                    }
                }
            } header: {
                Text("默认路由")
            } footer: {
                LumoNetworkHint(model.settings.routingEnabled
                    ? "没有单独设置分项时，三类请求都走这里选的路由。"
                    : "路由已关闭：下面保留的设置暂不生效，打开开关后恢复。")
            }
            .disabled(!model.settings.routingEnabled)

            Section {
                ForEach(LumoNetworkScope.allCases) { scope in
                    Picker(scope.title, selection: scopeBinding(scope)) {
                        Text("跟随默认（\(model.settings.title(for: model.settings.defaultRoute))）")
                            .tag(LumoNetworkRoute?.none)
                        Text("跟随系统").tag(LumoNetworkRoute?.some(.system))
                        Text("直连").tag(LumoNetworkRoute?.some(.direct))
                        ForEach(model.settings.proxies) { proxy in
                            Text("代理 · \(proxy.name)").tag(LumoNetworkRoute?.some(.proxy(proxy.id)))
                        }
                    }
                }
            } header: {
                Text("分项路由")
            } footer: {
                LumoNetworkHint("代理选项来自「代理」页；没有想用的代理就先添加一个。删除代理后，引用它的分项会回到「跟随默认」。")
            }
            .disabled(!model.settings.routingEnabled)

            Section {
                ForEach(LumoNetworkScope.allCases) { scope in
                    LumoNetworkValueRow(title: scope.title, value: effectiveTitle(scope))
                }
            } header: {
                Text("当前生效")
            } footer: {
                LumoNetworkHint("这是 LumoNetworkPolicy.session(scope:) 现在会返回的会话类型；scope 为 \"models\"、\"mcp\"、\"web\"。")
            }

            Section("说明") {
                ForEach(LumoNetworkPolicyNotes.routing, id: \.self) { note in
                    LumoNetworkHint(note)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var statusText: String {
        if !model.settings.routingEnabled { return "已关闭 · 全部跟随系统" }
        return "已开启 · 默认\(model.settings.title(for: model.settings.defaultRoute))"
    }

    private var defaultRouteBinding: Binding<LumoNetworkRoute?> {
        Binding(
            get: { Optional(model.settings.defaultRoute) },
            set: { newValue in
                if let newValue { model.settings.defaultRoute = newValue }
            }
        )
    }

    private func scopeBinding(_ scope: LumoNetworkScope) -> Binding<LumoNetworkRoute?> {
        Binding(
            get: { model.settings.scopedRoutes[scope.rawValue] },
            set: { newValue in
                if let newValue {
                    model.settings.scopedRoutes[scope.rawValue] = newValue
                } else {
                    model.settings.scopedRoutes.removeValue(forKey: scope.rawValue)
                }
            }
        )
    }

    private func effectiveTitle(_ scope: LumoNetworkScope) -> String {
        let settings = model.settings
        guard settings.routingEnabled else { return "跟随系统（路由已关闭）" }
        return settings.title(for: settings.route(for: scope.rawValue))
    }
}
