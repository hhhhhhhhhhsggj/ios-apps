import SwiftUI

// MARK: - 工具箱
//
// 说明：本页不含 NavigationStack（按调用方约定）。
// - 设置里用 NavigationLink 推入（外层已有 NavigationStack）
// - 聊天页用 sheet 里的 NavigationStack 承载

@MainActor
struct ToolCatalogView: View {
    /// 当前权限档位：0 只读 / 1 标准 / 2 完全
    @AppStorage("pref.permLevel") private var permLevel = 1
    @AppStorage("tools.pinned") private var pins = ""
    @State private var query = ""
    @State private var category = "全部"
    @State private var entries: [Entry] = []
    @Environment(\.colorScheme) private var scheme

    // MARK: 数据

    private struct Entry: Identifiable {
        let spec: ToolSpec
        let cat: String
        var id: String { spec.name }
    }

    private func refresh() {
        let plugins = Set(PluginRegistry.specs.map { $0.name })
        entries = ToolRunner.specs.map { spec in
            let plugin = spec.name.hasPrefix("dsh_") || plugins.contains(spec.name)
            return Entry(spec: spec, cat: plugin ? "插件" : Self.category(of: spec.name))
        }
        if !categories.contains(category) { category = "全部" }
    }

    private var categories: [String] {
        var ordered: [String] = ["全部", "常用"]
        for c in Self.categoryOrder where entries.contains(where: { $0.cat == c }) {
            ordered.append(c)
        }
        return ordered
    }

    private var filtered: [Entry] {
        let k = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let favorites = Set(pins.split(separator: ",").map(String.init))
        return entries.filter { e in
            guard category == "全部" || e.cat == category || (category == "常用" && favorites.contains(e.id)) else { return false }
            guard !k.isEmpty else { return true }
            return ToolGuide.title(e.id).lowercased().contains(k) || e.spec.name.lowercased().contains(k)
                || e.spec.description.lowercased().contains(k)
        }
    }

    // MARK: 分类

    private static let categoryOrder = [
        "开源项目", "文件与素材", "执行与代码", "联网与浏览器",
        "设备与系统", "记忆与协作", "实用小工具", "插件", "其他"
    ]

    private static func category(of name: String) -> String {
        let n = name.lowercased()
        if AppleAgentTools.titles[n] != nil {return "文件与素材"}
        if n.hasPrefix("github_") { return "开源项目" }
        if n.hasPrefix("fs_") || ["diff_text", "csv_preview", "image_info"].contains(n) {
            return "文件与素材"
        }
        if ["script_run", "console_exec", "python_exec", "js_eval", "bash", "node", "batch"].contains(where: {
            n == $0 || n.hasPrefix($0)
        }) {
            return "执行与代码"
        }
        if n.hasPrefix("web_") || n.hasPrefix("browser_") || n.hasPrefix("http_")
            || n.hasPrefix("dsh_")
            || ["download_file", "open_url", "deepseek_balance"].contains(n) {
            return "联网与浏览器"
        }
        if n.hasPrefix("calendar_") || n.hasPrefix("reminder_") || n.hasPrefix("todo_")
            || n.hasPrefix("subagent_")
            || ["notify", "location", "ocr", "device_info", "clipboard", "speak",
                "ai_say", "weather", "countdown", "install_app"].contains(n) {
            return "设备与系统"
        }
        if n.hasPrefix("memory_") || n.hasPrefix("skill_") || n.hasPrefix("memo_")
            || n.hasPrefix("plugin_") || n == "spawn_subagent" || n == "ask_user" {
            return "记忆与协作"
        }
        if ["base64_tool", "hash_text", "json_tool", "regex_find", "text_stats",
            "text_transform", "currency", "date_calc", "random_pick", "password_gen",
            "timestamp_tool", "unit_convert", "split_bill"].contains(n) {
            return "实用小工具"
        }
        return "其他"
    }

    private func symbol(for cat: String) -> String {
        switch cat {
        case "开源项目":   return "chevron.left.forwardslash.chevron.right"
        case "文件与素材":   return "folder.fill"
        case "执行与代码":   return "chevron.left.forwardslash.chevron.right"
        case "联网与浏览器": return "globe"
        case "设备与系统":   return "iphone.gen3"
        case "记忆与协作":   return "brain.head.profile"
        case "实用小工具":   return "wand.and.stars"
        default:            return "square.grid.2x2.fill"
        }
    }

    private func colors(for cat: String) -> [Color] {
        switch cat {
        case "文件与素材":   return [Color(red: 0.30, green: 0.62, blue: 1.0), LumoTheme.blue]
        case "执行与代码":   return [Color(red: 0.13, green: 0.76, blue: 0.72), LumoTheme.cyan]
        case "联网与浏览器": return [LumoTheme.cyan, LumoTheme.blue]
        case "设备与系统":   return [LumoTheme.indigo, LumoTheme.blue]
        case "记忆与协作":   return [LumoTheme.violet, Color(red: 0.83, green: 0.36, blue: 0.93)]
        case "实用小工具":   return [Color(red: 0.98, green: 0.62, blue: 0.30), LumoTheme.violet]
        default:            return [LumoTheme.blue, LumoTheme.violet]
        }
    }

    // MARK: 权限文案

    private var levelTitle: String {
        switch permLevel {
        case 0:  return "只读"
        case 1:  return "标准"
        default: return "完全"
        }
    }

    private var levelHint: String {
        switch permLevel {
        case 0:  return "只读：只能查看，不能写入文件和执行命令"
        case 1:  return "标准：可读写文件、跑命令"
        default: return "完全：管理脚本与创造页、分享安装包"
        }
    }

    private var levelIcon: String {
        switch permLevel {
        case 0:  return "lock.fill"
        case 1:  return "shield.fill"
        default: return "checkmark.shield.fill"
        }
    }

    // MARK: 视图

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summaryCard
                searchBar
                categoryBar

                if filtered.isEmpty {
                    emptyState
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(filtered) { e in
                            toolCard(e)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 30)
        }
        .background {
            LumoAuraBackground().ignoresSafeArea()
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { refresh() }
        .refreshable { refresh() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("工具权限", selection: $permLevel) {
                        Text("只读").tag(0)
                        Text("标准").tag(1)
                        Text("完全").tag(2)
                    }
                    Button("刷新工具", systemImage: "arrow.clockwise") { refresh() }
                } label: { Label(levelTitle, systemImage: levelIcon) }
            }
        }
        .navigationTitle("工具箱")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: category)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: query)
    }

    private var summaryCard: some View {
        HStack(spacing: 12) {
            LumoIconTile(symbol: "wrench.and.screwdriver.fill",
                         gradient: [LumoTheme.blue, LumoTheme.violet], size: 42)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("\(entries.count) 个工具")
                        .font(.headline)
                    LumoPill(text: levelTitle, icon: levelIcon,
                             tint: permLevel == 0 ? .red : permLevel == 1 ? .green : LumoTheme.violet)
                }
                Text(levelHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lumoCard(radius: 22, tint: LumoTheme.violet)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("搜工具名或说明", text: $query)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background {
            Capsule().fill(scheme == .dark
                           ? AnyShapeStyle(Color.white.opacity(0.07))
                           : AnyShapeStyle(Material.ultraThinMaterial))
        }
        .overlay {
            Capsule().strokeBorder(LinearGradient(
                colors: [LumoTheme.blue.opacity(0.28), LumoTheme.violet.opacity(0.22)],
                startPoint: .leading, endPoint: .trailing), lineWidth: 0.8)
        }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories, id: \.self) { c in
                    let on = c == category
                    Button {
                        category = c
                    } label: {
                        Text(c)
                            .font(.footnote.weight(on ? .semibold : .regular))
                            .foregroundStyle(on ? Color.white : Color.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background {
                                if on {
                                    Capsule().fill(LumoTheme.solidGradient)
                                        .shadow(color: LumoTheme.violet.opacity(0.32), radius: 6, y: 3)
                                } else {
                                    Capsule().fill(scheme == .dark
                                                   ? AnyShapeStyle(Color.white.opacity(0.07))
                                                   : AnyShapeStyle(Color.black.opacity(0.045)))
                                        .overlay {
                                            Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.6)
                                        }
                                }
                            }
                    }
                    .buttonStyle(LumoPressStyle())
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            LumoIconTile(symbol: "sparkle.magnifyingglass",
                         gradient: [LumoTheme.blue.opacity(0.7), LumoTheme.violet.opacity(0.7)],
                         size: 46)
            Text("没有匹配的工具")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            Text(category == "常用" ? "点进工具，轻点星标即可添加到常用。" : "试试名称、用途或别的分类")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .lumoCard(radius: 22, tint: LumoTheme.blue, elevated: false)
    }

    private func toolCard(_ e: Entry) -> some View {
        let tint = colors(for: e.cat)
        return NavigationLink {
            ToolInspector(spec: e.spec)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 11) {
                    LumoIconTile(symbol: symbol(for: e.cat), gradient: tint, size: 32)

                    VStack(alignment: .leading, spacing: 3) {
                        if let title = ToolGuide.titles[e.id] {
                            Text(title).font(.headline).foregroundStyle(.primary)
                        }
                        Text(e.spec.name)
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(e.spec.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineSpacing(1.5)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }

                    Spacer(minLength: 0)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 5)
                }

                    HStack(spacing: 6) {
                        Text(e.cat)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(tint.first ?? LumoTheme.violet)
                        if !e.spec.required.isEmpty {
                            Text("· \(e.spec.required.count) 个必填参数")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 0)
                        Text("\(ToolAccess.labels[ToolAccess.minimum(e.id)]) · 查看参数")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumoCard(radius: 18, tint: tint.first ?? LumoTheme.violet,
                      elevated: false, material: true)
        }
        .buttonStyle(LumoPressStyle(scale: 0.985))
        .accessibilityLabel("\(e.spec.name)，\(e.spec.description)")
        .accessibilityHint("查看参数和运行工具")
    }
}
