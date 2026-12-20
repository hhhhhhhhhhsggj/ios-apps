import SwiftUI
import UIKit

/// Chat remains mounted when changing panels, resizing, or switching orientation.
@MainActor struct ComputerDesk: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var browser = BrowserBus.shared
    @ObservedObject private var wallpaper = Wallpaper.shared
    @AppStorage("lumo.palette") private var palette = 0
    @AppStorage("desk.split") private var ratio = 0.49
    @AppStorage("desk.pair") private var pair = true
    @State private var active: Pane = .chat
    @State private var side: Pane = .files
    @State private var visited: Set<Pane> = [.chat, .files]
    @State private var selection: String?
    @State private var edit: String?
    @State private var search = false
    @State private var queued: String?
    @State private var start: CGFloat?
    @State private var showExit = false
    @State private var keyboard = false
    @State private var showHelp = false
    @State private var path = NavigationPath()
    @State private var revision = 0
    @State private var fullFocus = false
    @State private var unsaved = false
    @State private var editorBlocked = false
    let toCode: () -> Void

    private enum Pane: String, CaseIterable, Identifiable {
        case chat = "对话", files = "文件", terminal = "终端", preview = "预览", tasks = "任务", tools = "工具", settings = "设置"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .chat: return "bubble.left.and.bubble.right"
            case .files: return "folder"
            case .terminal: return "terminal"
            case .preview: return "doc.richtext"
            case .tasks: return "checklist"
            case .tools: return "wrench.and.screwdriver"
            case .settings: return "gearshape"
            }
        }
    }
    private var tint: Color { palette == 5 && wallpaper.image != nil ? wallpaper.accent : LumoPalette.tint(palette) }
    private var backdrop: Color { Color(uiColor:.systemGroupedBackground) }
    private var surface: Color { Color(uiColor:.systemBackground) }
    private var shortName: String { selection.map { ($0 as NSString).lastPathComponent } ?? "预览" }
    private var animation: Animation? { reduceMotion || start != nil ? nil : .easeInOut(duration:0.16) }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 668
            let rail: CGFloat = wide ? 52 : 0
            let space = max(1, geo.size.width - rail)
            let split = wide && pair && !fullFocus
            let gutter: CGFloat = split ? 15 : 0
            let usable = space - gutter
            let left = split ? clamp(CGFloat(ratio) * usable, usable) : space
            let right = split ? usable - left : space
            let showChat = active == .chat || split
            let tight = geo.size.height < 290
            VStack(spacing:0) {
                if !tight {
                    header(wide:wide)
                    Divider()
                }
                HStack(spacing:0) {
                    if wide { sidebar(split:split).frame(width:rail) }
                    ZStack(alignment:.topLeading) {
                        NavigationStack { ChatView() }
                            .frame(width:left).frame(maxHeight:.infinity).clipped()
                            .opacity(showChat ? 1 : 0).allowsHitTesting(showChat).accessibilityHidden(!showChat)
                        ForEach(Pane.allCases.filter { $0 != .chat && visited.contains($0) }) { item in
                            let visible = side == item && (active != .chat || split)
                            panel(item)
                                .frame(width:right).frame(maxHeight:.infinity).clipped()
                                .opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
                                .offset(x: split ? left + gutter : 0)
                        }
                        if split { divider(usable:usable, left:left).frame(width:gutter).offset(x:left) }
                    }.frame(width:space).frame(maxHeight:.infinity).clipped()
                }.frame(maxHeight:.infinity)
                if !wide && !keyboard && !tight { Divider(); dock }
            }
            .frame(width: geo.size.width, height:geo.size.height)
            .coordinateSpace(name:"desk")
            .onChange(of: wide) { _,_ in start = nil; fullFocus = false }
        }
        .background(backdrop.ignoresSafeArea()).tint(tint)
        .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillShowNotification)) { _ in keyboard = true }
        .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
        .onChange(of: app.busy) { _, busy in if !busy { revision += 1 } }
        .sheet(isPresented:$search, onDismiss: { if let action = queued { queued = nil; open(action) } }) { DeskLauncher(open: { queued = $0 }, preview: { preview($0) }) }
        .alert("编辑器有未保存的内容", isPresented:$editorBlocked) { Button("回到文件") { focus(.files) } } message: { Text("请先保存或离开正在编辑的文件，再打开另一份。") }
        .confirmationDialog("返回手机界面？未保存的编辑内容会丢失。", isPresented:$showExit, titleVisibility:.visible) {
            Button("离开工作台",role:.destructive) { ThemeStore.shared.theme = .standard }
        }
        .alert("电脑工作台", isPresented:$showHelp) { Button("知道了") {} } message: {
            Text("竖屏用底栏切换面板，横屏可把对话和文件并排。拖中线调宽度，双击复位。点放大镜可按文件名查找或切换工具。引用只把路径放进草稿，不会自动发送。")
        }
    }

    private func clamp(_ value:CGFloat, _ usable:CGFloat) -> CGFloat {
        min(usable - 276, max(306, value))
    }
    private func divider(usable:CGFloat, left:CGFloat) -> some View {
        ZStack {
            backdrop
            Capsule().fill(start == nil ? Color.secondary.opacity(0.5) : tint).frame(width:4,height:38)
        }.contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:2,coordinateSpace:.named("desk")).onChanged { v in
            let base = start ?? left; start = base
            ratio = Double(clamp(base + v.translation.width, usable)/usable)
        }.onEnded { _ in start = nil })
        .onTapGesture(count:2) { ratio = 0.49 }
        .accessibilityLabel("调整对话宽度")
        .accessibilityAdjustableAction { direction in ratio = Double(clamp(left + (direction == .increment ? 28 : -28),usable)/usable) }
    }

    private func focus(_ pane:Pane) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
        visited.insert(pane)
        if pane != .chat { side = pane }
        active = pane
        if pane == .files { revision += 1 }
    }
    private func preview(_ rel:String) {
        selection = rel
        focus(.preview)
    }
    private func open(_ key:String) {
        if let item = Pane(rawValue:key) { focus(item) }
        else if key == "编程" { toCode() }
        else if key == "浏览器" { browser.isOpen = true }
        else if key == "手机界面" { exitDesk() }
    }
    private func exitDesk() {
        if unsaved { showExit = true } else { ThemeStore.shared.theme = .standard }
    }
    private func mention(_ rel:String) {
        let engine = ChatEngine.shared
        let token = "「work/" + rel + "」"
        if !engine.draft.contains(token) { engine.draft += (engine.draft.isEmpty ? "" : " ") + token + " " }
        focus(.chat)
    }
    private func editFile(_ rel:String) {
        if unsaved && edit != rel { editorBlocked = true; return }
        if edit != rel { var next = NavigationPath(); next.append(rel); path = next; edit = rel }
        focus(.files)
    }

    @ViewBuilder private func panel(_ pane:Pane) -> some View {
        switch pane {
        case .chat: EmptyView()
        case .files:
            NavigationStack(path:$path) {
                EditorView(deskRefresh: revision, deskPreview: { preview($0) }, deskEdit: { editFile($0) }, deskMention: { mention($0) })
                    .navigationDestination(for:String.self) { rel in
                        WorkspaceEditorView(rel:rel, deskDirty: { dirty in unsaved = dirty })
                    }
            }.onChange(of:path.count) { _,count in if count == 0 { edit = nil; unsaved = false } }
        case .terminal: NavigationStack { ConsoleView() }
        case .tasks: NavigationStack { TasksView() }
        case .tools: NavigationStack { ToolCatalogView() }
        case .settings: NavigationStack { SettingsHubView() }
        case .preview:
            if let file = selection {
                DeskPreview(rel:file,onEdit:{ editFile(file) },onMention:{ mention(file) },onClose:{ selection = nil; focus(.files) }).id(file)
            } else {
                ContentUnavailableView {
                    Label("选择文件预览",systemImage:"doc.text.magnifyingglass")
                } description: { Text("在文件列表点选文件，或搜索工作区。") } actions: {
                    Button("查找文件") { search = true }.buttonStyle(.bordered)
                }
            }
        }
    }
    private func header(wide:Bool) -> some View {
        HStack(spacing:8) {
            Menu {
                Button("工作台用法",systemImage:"questionmark.circle") { showHelp = true }
                Button("设置",systemImage:"gearshape") { focus(.settings) }
                Button("编程会话",systemImage:"chevron.left.forwardslash.chevron.right") { toCode() }
                Button("浮动浏览器",systemImage:"safari") { browser.isOpen = true }
                Divider()
                Button("返回手机界面",systemImage:"iphone") { exitDesk() }
            } label: {
                HStack(spacing:5) {
                    Image(systemName:"macwindow").foregroundStyle(tint)
                    Text("Lumo").font(.system(size:15,weight:.semibold,design:.rounded)).foregroundStyle(.primary)
                    Image(systemName:"chevron.down").font(.caption2).foregroundStyle(.secondary)
                }.frame(minHeight:42)
            }
            Divider().frame(height:15)
            if app.busy {
                Button { focus(.chat) } label: {
                    HStack(spacing:4) { ProgressView().controlSize(.mini); Text(app.statusText.nonEmpty ?? "执行中").lineLimit(1) }.font(.caption)
                }
            } else {
                Text(active == .preview ? shortName : (active == .chat ? (app.currentConversation?.title ?? "对话") : active.rawValue))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength:0)
            if unsaved { Circle().fill(Color.orange).frame(width:7,height:7).accessibilityLabel("文件未保存") }
            if wide {
                Button { withAnimation(animation) { pair.toggle(); fullFocus = false } } label: { Image(systemName:pair && !fullFocus ? "rectangle.split.2x1.fill" : "rectangle.split.2x1").frame(width:36,height:42) }.accessibilityLabel(pair && !fullFocus ? "收起分栏" : "打开分栏")
            }
            Button { search = true } label: { Image(systemName:"magnifyingglass").frame(width:36,height:42) }.accessibilityLabel("查找文件与命令").keyboardShortcut("k",modifiers:.command)
            Button { exitDesk() } label: { Image(systemName:"rectangle.portrait.and.arrow.right").frame(width:36,height:42) }.accessibilityLabel("返回手机界面")
        }.padding(.horizontal,12).background(surface)
    }
    private func sidebar(split: Bool) -> some View {
        ScrollView(.vertical,showsIndicators:false) {
            VStack(spacing:4) {
                ForEach(Pane.allCases) { pane in
                    paneButton(pane, compact:true, selected:split ? (pane == .chat || pane == side) : active == pane)
                }
                Divider()
                Button { browser.isOpen = true } label: { Image(systemName:"safari").frame(width:44,height:40) }.accessibilityLabel("浮动浏览器")
                Button { exitDesk() } label: { Image(systemName:"iphone").frame(width:44,height:40) }.accessibilityLabel("退出工作台")
            }.padding(.vertical,6).frame(maxWidth:.infinity)
        }.background(backdrop)
    }
    private var dock: some View {
        HStack(spacing:0) {
            ForEach([Pane.chat,.files,.terminal,.preview,.tasks]) { item in paneButton(item,compact:false,selected:item == active) }
            Menu {
                Button("工具箱",systemImage:"wrench.and.screwdriver") { focus(.tools) }
                Button("设置",systemImage:"gearshape") { focus(.settings) }
                Button("编程会话",systemImage:"chevron.left.forwardslash.chevron.right") { toCode() }
                Button("浮动浏览器",systemImage:"safari") { browser.isOpen = true }
            } label: { VStack(spacing:4) { Image(systemName:"ellipsis"); Text("更多").font(.caption2) }.frame(maxWidth:.infinity,minHeight:48) }
        }.padding(.horizontal,4).background(surface)
    }
    private func paneButton(_ item:Pane, compact:Bool, selected:Bool) -> some View {
        Button {
            if compact && pair && selected && active == item { withAnimation(animation) { fullFocus.toggle() } }
            else { fullFocus = false; focus(item) }
        } label: {
            VStack(spacing:3) {
                Image(systemName:item.icon).font(.system(size:17,weight:selected ? .semibold : .regular))
                if !compact { Text(item.rawValue).font(.caption2).lineLimit(1).minimumScaleFactor(0.8) }
            }.foregroundStyle(selected ? tint : Color.secondary)
             .frame(maxWidth:.infinity,minHeight:compact ? 40 : 46)
             .background(selected ? tint.opacity(0.11) : Color.clear,in:RoundedRectangle(cornerRadius:11))
             .contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal,compact ? 4 : 1).padding(.vertical,3)
         .accessibilityLabel(item.rawValue).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
