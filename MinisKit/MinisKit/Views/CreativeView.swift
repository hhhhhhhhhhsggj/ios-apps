import SwiftUI

/// 创造模式页：对话界面由 Documents/creative 里的 HTML/CSS/JS 决定
@MainActor
struct CreativePage: View {
    @ObservedObject private var session = CreativeSession.shared
    @State private var showEditor = false
    @State private var source = ""
    @State private var showVisual = false

    var body: some View {
        VStack(spacing: 0) {
            CreativeChatView()
        }
        .navigationTitle("创造模式")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 14) {
                    NavigationLink {
                        SettingsHubView()
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 14))
                    }
                    Button {
                        showVisual = true
                    } label: {
                        Image(systemName: "paintpalette")
                            .font(.system(size: 14))
                    }
                    Button {
                        loadSource()
                        showEditor = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 14))
                    }
                    Button {
                        session.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
        .sheet(isPresented: $showEditor) {
            editorSheet
        }
        .sheet(isPresented: $showVisual) {
            CreativeVisualEditor()
        }
        .onAppear {
            session.installTemplateIfNeeded()
        }
    }

    private var editorSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text")
                    Text("creative/index.html")
                        .font(.system(size: 11, design: .monospaced))
                    Spacer()
                    Text("\(source.count) 字")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground))

                TextEditor(text: $source)
                    .font(.system(size: 12, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 6)
            }
            .navigationTitle("编辑界面源码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showEditor = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        saveSource()
                        showEditor = false
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private var indexFile: URL {
        CreativeSession.shared.dir.appendingPathComponent("index.html")
    }

    private func loadSource() {
        source = (try? String(contentsOf: indexFile, encoding: .utf8)) ?? ""
    }

    private func saveSource() {
        try? source.write(to: indexFile, atomically: true, encoding: .utf8)
        // 清掉签名，让它下一次检查时认为变过
        session.checkFiles()
        session.reload()
    }
}


/// 创造模式图形化编辑器：调色板 + 圆角 + 字体，写回 creative/index.html 的 CSS 变量
@MainActor
struct CreativeVisualEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var bg = Color.black
    @State private var userBG = Color(red: 0.2, green: 0.2, blue: 0.45)
    @State private var aiBG = Color(red: 0.1, green: 0.1, blue: 0.15)
    @State private var neon = Color(red: 0.0, green: 0.9, blue: 0.9)
    @State private var radius: Double = 14
    @State private var font = "ui-monospace, monospace"

    private var file: URL { CreativeSession.shared.dir.appendingPathComponent("index.html") }

    var body: some View {
        NavigationStack {
            Form {
                Section("颜色") {
                    ColorPicker("背景 --bg", selection: $bg, supportsOpacity: false)
                    ColorPicker("用户气泡 --user-bg", selection: $userBG, supportsOpacity: false)
                    ColorPicker("AI 气泡 --ai-bg", selection: $aiBG, supportsOpacity: false)
                    ColorPicker("霓虹强调 --neon", selection: $neon, supportsOpacity: false)
                }
                Section("形状与字体") {
                    HStack {
                        Text("圆角")
                        Slider(value: $radius, in: 0...28, step: 1)
                        Text("\(Int(radius))px").font(.system(.footnote, design: .monospaced))
                    }
                    TextField("字体 --font", text: $font)
                        .font(.system(size: 13, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }
            .navigationTitle("图形编辑器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("应用") { save(); dismiss() }.fontWeight(.semibold)
                }
            }
            .onAppear { load() }
        }
    }

    private func hex(_ c: Color) -> String {
        let ui = UIColor(c)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02x%02x%02x", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    private func load() {
        guard let html = try? String(contentsOf: file, encoding: .utf8) else { return }
        func v(_ name: String) -> String? {
            guard let r = html.range(of: "--\(name):\\s*([^;]+);", options: .regularExpression) else { return nil }
            return String(html[r]).replacingOccurrences(of: "--\(name):", with: "").replacingOccurrences(of: ";", with: "").trimmingCharacters(in: .whitespaces)
        }
        if let h = v("bg") { bg = Color(hexString: h) ?? bg }
        if let h = v("user-bg") { userBG = Color(hexString: h) ?? userBG }
        if let h = v("ai-bg") { aiBG = Color(hexString: h) ?? aiBG }
        if let h = v("neon") { neon = Color(hexString: h) ?? neon }
        if let h = v("radius") { radius = Double(h.replacingOccurrences(of: "px", with: "")) ?? radius }
        if let h = v("font") { font = h }
    }

    private func save() {
        guard var html = try? String(contentsOf: file, encoding: .utf8) else { return }
        func set(_ name: String, _ val: String) {
            let pat = "--\(name):\\s*[^;]+;"
            if let r = html.range(of: pat, options: .regularExpression) {
                html.replaceSubrange(r, with: "--\(name): \(val);")
            }
        }
        set("bg", hex(bg)); set("user-bg", hex(userBG)); set("ai-bg", hex(aiBG)); set("neon", hex(neon))
        set("radius", "\(Int(radius))px"); set("font", font)
        try? html.write(to: file, atomically: true, encoding: .utf8)
        CreativeSession.shared.checkFiles()
        CreativeSession.shared.reload()
    }
}

extension Color {
    init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count >= 6, let v = UInt64(s.prefix(6), radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xff) / 255,
                  green: Double((v >> 8) & 0xff) / 255,
                  blue: Double(v & 0xff) / 255)
    }
}
