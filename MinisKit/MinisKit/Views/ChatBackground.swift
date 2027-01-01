import SwiftUI
import UIKit

/// Move the high-branch-count wallpaper renderer out of ChatView's ScrollView.
/// Keeps the same image, live wallpaper and reduced-motion behaviour.
@MainActor struct ChatBackground: View {
    let wallpaper: Wallpaper
    let active: Bool
    let reducedMotion: Bool
    let simple: Bool
    let onDark: Bool
    let theme: AppTheme
    @AppStorage("dev.noAnim") private var noAnimation = false

    var body: some View {
        Group {
            if wallpaper.image == nil && wallpaper.style == "none" && (simple || noAnimation) {
                Color(uiColor: .systemBackground)
            } else if !active || reducedMotion {
                wallpaper.style == "none" ? Color(uiColor: .systemBackground) : Color(white: 0.10)
            } else if wallpaper.style == "custom", let url = wallpaper.customFile {
                MediaWallpaper(url: url, dim: wallpaper.dim)
            } else if let style = LiveStyle(rawValue: wallpaper.style), wallpaper.style != "none" {
                LiveWallpaper(style: style, intensity: 1.0-wallpaper.dim*0.5, tint: wallpaper.accent)
            } else if let image = wallpaper.image {
                ZStack {
                    Image(uiImage: image).resizable().scaledToFill().scaleEffect(wallpaper.scale)
                    (wallpaper.isDark ? Color.black : Color.white).opacity(wallpaper.dim)
                }
            } else if theme == .standard {
                LumoAuraBackground(onDark: onDark)
            } else {
                Color(uiColor: .systemBackground)
            }
        }
        .ignoresSafeArea()
        .clipped()
        .accessibilityHidden(true)
    }
}
