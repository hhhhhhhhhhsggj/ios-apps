import SwiftUI

/// 最大思考强度的轻量流星层：只在 xhigh/最高档显示，不参与推理计算。
@MainActor
struct ReasoningMeteorField: View {
    let active: Bool
    @State private var phase = false
    private let meteors: [(x: CGFloat, delay: Double, length: CGFloat)] = [
        (0.12, 0.0, 30), (0.38, 0.7, 22), (0.67, 0.25, 34), (0.86, 1.05, 25)
    ]

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(Array(meteors.enumerated()), id: \.offset) { _, meteor in
                    Capsule()
                        .fill(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.9), .purple.opacity(0.9)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: meteor.length, height: 1.5)
                        .rotationEffect(.degrees(-28))
                        .position(x: geo.size.width * meteor.x + (phase ? 28 : -32),
                                  y: 8 + (phase ? 15 : -7))
                        .opacity(phase ? 0.82 : 0)
                        .animation(.easeInOut(duration: 0.75).delay(meteor.delay), value: phase)
                }
            }
            .onAppear { if active { phase = true } }
            .onChange(of: active) { _, value in
                phase = false
                if value { phase = true }
            }
        }
        .allowsHitTesting(false)
    }
}
