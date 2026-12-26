import SwiftUI

/// 最高思考档的蓝色流星：斜向经过滑杆弹层，循环播放且不占布局空间。
@MainActor
struct ReasoningMeteorField: View {
    let active: Bool
    @State private var phase = false

    private let meteors: [(x: CGFloat, y: CGFloat, delay: Double, length: CGFloat)] = [
        (0.16, 0.24, 0.00, 34), (0.52, 0.47, 0.82, 27), (0.82, 0.18, 1.54, 39),
        (0.33, 0.72, 2.21, 25), (0.71, 0.78, 2.92, 31)
    ]

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(Array(meteors.enumerated()), id: \.offset) { _, item in
                    meteor(length: item.length)
                        .position(x: geo.size.width * item.x + (phase ? 32 : -40),
                                  y: geo.size.height * item.y + (phase ? 18 : -18))
                        .opacity(phase ? 0.95 : 0)
                        .animation(.easeInOut(duration: 0.62).delay(item.delay).repeatForever(autoreverses: false), value: phase)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { phase = active }
            .onChange(of: active) { _, value in phase = value }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func meteor(length: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(LinearGradient(colors: [Color.clear, Color.cyan.opacity(0.18), Color.blue.opacity(0.75), Color.white], startPoint: .leading, endPoint: .trailing))
                .frame(width: length, height: 2)
                .blur(radius: 1.2)
            Circle()
                .fill(Color.white)
                .frame(width: 3.5, height: 3.5)
                .shadow(color: Color.cyan.opacity(0.95), radius: 5)
                .offset(x: length - 4)
        }
        .rotationEffect(.degrees(-24))
    }
}
