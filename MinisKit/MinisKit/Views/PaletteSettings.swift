import SwiftUI

enum LumoPalette {
    static let labels = ["蓝紫", "海蓝", "松绿", "玫瑰", "石墨", "跟随壁纸"]
    static let colors: [Color] = [Color(red:0.36, green:0.30, blue:0.85), Color(red:0.06, green:0.36, blue:0.75), Color(red:0.01, green:0.43, blue:0.34), Color(red:0.72, green:0.16, blue:0.38), Color(lumoLight:Color(white:0.25), lumoDark:Color(white:0.78))]
    static func tint(_ n: Int) -> Color { colors.indices.contains(n) ? colors[n] : colors[0] }
    @MainActor static func gradient(_ n: Int, simple: Bool) -> LinearGradient {
        let c = n == 5 && Wallpaper.shared.image != nil ? Wallpaper.shared.accent : (n == 4 ? Color(white:0.26) : tint(n))
        if !simple && n == 0 { return LumoTheme.solidGradient }
        let base = n == 5 ? c.mixDark : c
        return LinearGradient(colors:[base,simple ? base : base.mixDark], startPoint:.leading,endPoint:.trailing)
    }
}
private extension Color {
    var mixDark: Color {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(self).getRed(&r, green:&g, blue:&b, alpha:&a) else { return self }
        let scale = min(0.8, 0.41/max(0.01,r*0.30 + g*0.59 + b*0.11))
        return Color(red:Double(r*scale), green:Double(g*scale), blue:Double(b*scale))
    }
}
struct PaletteSettings: View {
    @AppStorage("lumo.palette") private var color = 0
    @AppStorage("lumo.simple") private var simple = true
    @AppStorage("reply.detail") private var detail = 0
    @ObservedObject private var wall = Wallpaper.shared
    var body: some View {
        Section("界面风格") {
            Picker("风格", selection:$simple) { Text("简洁").tag(true); Text("光感").tag(false) }.pickerStyle(.segmented)
            Picker("主题色", selection:$color) {
                ForEach(LumoPalette.labels.indices,id:\.self) { i in Text(LumoPalette.labels[i]).tag(i) }
            }
            HStack {
                Text("回复预览").foregroundStyle(.secondary)
                Spacer()
                Text("今天也很清晰").font(.callout).padding(10).foregroundStyle(.white).background(LumoPalette.gradient(color,simple:simple),in:RoundedRectangle(cornerRadius:12))
            }
            if color == 5 && wall.image == nil { Text("未设置静态壁纸时使用蓝紫色。").font(.caption) }
            Picker("回复长度",selection:$detail) { Text("自动").tag(0); Text("简短").tag(1); Text("详细").tag(2) }
        }
    }
}
