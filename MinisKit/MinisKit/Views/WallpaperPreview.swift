import SwiftUI

@MainActor struct WallpaperPreview: View {
    @ObservedObject private var wall = Wallpaper.shared
    @Environment(\.dismiss) private var dismiss
    @State private var sample = false
    @State private var controls = true
    @State private var dim = 0.0
    @State private var scale = 1.0
    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            Group {
                if wall.style == "custom", let file = wall.customFile {
                    MediaWallpaper(url: file, dim: sample ? dim : 0)
                } else if wall.style != "none", let style = LiveStyle(rawValue: wall.style) {
                    LiveWallpaper(style: style, intensity: sample ? 1 - dim * 0.5 : 1, tint: wall.accent)
                } else if let image = wall.image {
                    GeometryReader { geo in
                        Image(uiImage: image).resizable().interpolation(.high).scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height).scaleEffect(scale).clipped()
                    }
                    if sample { (wall.isDark ? Color.black : Color.white).opacity(dim) }
                }
            }.ignoresSafeArea()
            if sample {
                VStack(alignment: .leading, spacing: 12) {
                    Text("这张壁纸看得清吗？").padding(12).foregroundStyle(.white).background(Color.indigo, in: RoundedRectangle(cornerRadius: 16)).frame(maxWidth: .infinity, alignment: .trailing)
                    Text("看看文字和背景的对比度。\n轻点空白区域，可隐藏预览控件。").padding(14).foregroundStyle(Color.primary).background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                }.padding()
            }
            Color.clear.contentShape(Rectangle()).onTapGesture { controls.toggle() }
            if controls {
                VStack {
                    HStack {
                        Button("取消") { dismiss() }
                        Spacer()
                        Button("应用") { wall.scale = scale; wall.dim = dim; dismiss() }.bold()
                    }.padding(12).background(Color(uiColor: .systemBackground), in: Capsule())
                    Spacer()
                    VStack {
                        Picker("预览", selection: $sample) {
                            Text("纯壁纸").tag(false); Text("对话效果").tag(true)
                        }.pickerStyle(.segmented)
                        if wall.style == "none", wall.image != nil {
                            HStack { Text("缩放"); Slider(value: $scale, in: 0.6...1.6); Text("\(Int(scale * 100))%") }
                        }
                        if sample { HStack { Text("遮罩"); Slider(value: $dim, in: 0...0.95); Text("\(Int(dim * 100))%") } }
                    }.font(.footnote).monospacedDigit().padding().background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 18))
                }.padding()
            }
        }.onAppear { dim = wall.dim; scale = wall.scale }
    }
}
