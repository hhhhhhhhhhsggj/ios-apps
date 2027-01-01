import SwiftUI

/// 动态壁纸：Canvas 直接绘制，避免复杂视图树的类型推断
enum LiveStyle: String, CaseIterable, Identifiable {
    case none
    case aurora
    case bubbles
    case stars
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none:    return "关闭"
        case .aurora:  return "极光"
        case .bubbles: return "气泡"
        case .stars:   return "星空"
        case .custom:  return "自定义"
        }
    }

    var icon: String {
        switch self {
        case .none:    return "slash.circle"
        case .aurora:  return "waveform.path"
        case .bubbles: return "circle.circle"
        case .stars:   return "sparkles"
        case .custom:  return "film"
        }
    }
}

struct LiveWallpaper: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var visible = false
    let style: LiveStyle
    let intensity: Double
    let tint: Color

    var body: some View {
        Group {
            if !visible || phase != .active || reduce || ProcessInfo.processInfo.isLowPowerModeEnabled {
                Color(white:0.11)
            } else {
                switch style {
                case .aurora: AuroraCanvas(tint:tint,intensity:intensity)
                case .bubbles: BubblesCanvas(tint:tint,intensity:intensity)
                case .stars: StarsCanvas(intensity:intensity)
                default: Color.clear
                }
            }
        }.onAppear { visible=true }.onDisappear { visible=false }
    }
}

// MARK: - 极光

private struct AuroraCanvas: View {
    let tint: Color
    let intensity: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.10)) { ctx in
            Canvas { gc, size in
                let t = ctx.date.timeIntervalSince1970

                gc.fill(Path(CGRect(origin: .zero, size: size)),
                        with: .color(Color(red: 0.04, green: 0.05, blue: 0.11)))

                let side = min(size.width, size.height)

                drawGlow(gc, size: size,
                         center: CGPoint(x: size.width * 0.28 + sin(t * 0.4) * 45,
                                         y: size.height * 0.30 + cos(t * 0.3) * 35),
                         radius: side * 0.62, color: tint, alpha: 0.55 * intensity)

                drawGlow(gc, size: size,
                         center: CGPoint(x: size.width * 0.74 + sin(t * 0.26) * 55,
                                         y: size.height * 0.44 + cos(t * 0.36) * 42),
                         radius: side * 0.70, color: .purple, alpha: 0.50 * intensity)

                drawGlow(gc, size: size,
                         center: CGPoint(x: size.width * 0.50 + sin(t * 0.33) * 38,
                                         y: size.height * 0.76 + cos(t * 0.28) * 28),
                         radius: side * 0.55, color: .cyan, alpha: 0.45 * intensity)
            }
        }
        .ignoresSafeArea()
    }

    private func drawGlow(_ gc: GraphicsContext, size: CGSize,
                          center: CGPoint, radius: CGFloat,
                          color: Color, alpha: Double) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius,
                          width: radius * 2, height: radius * 2)
        gc.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(colors: [color.opacity(alpha), color.opacity(0)]),
                center: center, startRadius: 0, endRadius: radius))
    }
}

// MARK: - 气泡

private struct BubblesCanvas: View {
    let tint: Color
    let intensity: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.10)) { ctx in
            Canvas { gc, size in
                let t = ctx.date.timeIntervalSince1970
                gc.fill(Path(CGRect(origin: .zero, size: size)),
                        with: .color(Color(red: 0.05, green: 0.07, blue: 0.13)))

                for i in 0..<16 {
                    drawBubble(gc, size: size, t: t, i: i)
                }
            }
        }
        .ignoresSafeArea()
    }

    private func drawBubble(_ gc: GraphicsContext, size: CGSize,
                            t: Double, i: Int) {
        let px = Double((i * 37) % 100) / 100.0
        let sz = Double(24 + (i * 53) % 64)
        let sp = 0.010 + Double((i * 17) % 18) / 1600.0
        let ph = Double((i * 29) % 100) / 100.0
        let al = (0.10 + Double((i * 13) % 28) / 120.0) * intensity

        let raw = t * sp + ph
        let prog = raw - floor(raw)
        let sway = CGFloat(sin(t * 0.6 + ph * 6) * 12)
        let x = size.width * CGFloat(px) + sway
        let y = size.height * CGFloat(1.15 - prog * 1.3)
        let radius = CGFloat(sz) / 2

        let rect = CGRect(x: x - radius, y: y - radius,
                          width: radius * 2, height: radius * 2)
        gc.fill(Path(ellipseIn: rect), with: .color(tint.opacity(al)))
    }
}

// MARK: - 星空

private struct StarsCanvas: View {
    let intensity: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12)) { ctx in
            Canvas { gc, size in
                let t = ctx.date.timeIntervalSince1970
                gc.fill(Path(CGRect(origin: .zero, size: size)),
                        with: .color(Color(red: 0.02, green: 0.03, blue: 0.08)))

                for i in 0..<80 {
                    drawStar(gc, size: size, t: t, i: i)
                }
            }
        }
        .ignoresSafeArea()
    }

    private func drawStar(_ gc: GraphicsContext, size: CGSize,
                          t: Double, i: Int) {
        let px = Double((i * 73) % 100) / 100.0
        let py = Double((i * 41) % 100) / 100.0
        let sz = Double(1 + (i * 7) % 3)
        let ph = Double((i * 19) % 100) / 100.0

        let wave = abs(sin(t * 0.7 + ph * 6.28))
        let alpha = (0.35 + 0.65 * wave) * intensity * 0.7

        let x = size.width * CGFloat(px)
        let y = size.height * CGFloat(py)
        let rect = CGRect(x: x, y: y, width: CGFloat(sz), height: CGFloat(sz))
        gc.fill(Path(ellipseIn: rect), with: .color(.white.opacity(alpha)))
    }
}
