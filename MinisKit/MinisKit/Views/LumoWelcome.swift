import SwiftUI

struct LumoWelcome: ViewModifier {
    @AppStorage("lumo.welcome.seen") private var seen = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var bloom = false
    @State private var reveal = false

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(!seen)
            .overlay {
                if !seen {
                    ZStack {
                        Color(uiColor: .systemBackground).ignoresSafeArea()
                        RadialGradient(colors: [LumoTheme.violet.opacity(0.18), .clear], center: .center, startRadius: 0, endRadius: 320)
                            .ignoresSafeArea()
                        VStack(spacing: 22) {
                            ZStack {
                                ForEach(0..<3, id: \.self) { i in
                                    Circle().stroke(LumoTheme.gradient, lineWidth: 1)
                                        .scaleEffect(bloom ? 1.35 + CGFloat(i) * 0.32 : 0.7)
                                        .opacity(bloom ? 0.22 - Double(i) * 0.06 : 0)
                                }
                                RoundedRectangle(cornerRadius: 26, style: .continuous)
                                    .fill(LumoTheme.solidGradient)
                                    .shadow(color: LumoTheme.violet.opacity(0.28), radius: 24, y: 12)
                                Image(systemName: "bubble.left.fill").font(.system(size: 56)).foregroundStyle(.white)
                                Image(systemName: "chevron.right.2").font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(LumoTheme.gradient).offset(y: -3)
                                    .opacity(reveal ? 1 : 0).offset(x: reveal ? 0 : -6)
                            }
                            .frame(width: 96, height: 96)
                            .scaleEffect(bloom ? 1 : 0.75)
                            Text("Lumo").font(.system(size: 40, weight: .bold, design: .rounded))
                                .opacity(reveal ? 1 : 0).offset(y: reveal ? 0 : 8)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { finish() }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Lumo，轻点跳过")
                    .accessibilityAddTraits(.isButton)
                    .transition(.opacity)
                    .task {
                        guard LumoMotion.allowed(reduced) else { seen = true; return }
                        withAnimation(.spring(response: 0.65, dampingFraction: 0.75)) { bloom = true }
                        withAnimation(.easeOut(duration: 0.4).delay(0.16)) { reveal = true }
                        do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
                        finish()
                    }
                }
            }
    }

    private func finish() {
        withAnimation(reduced ? nil : .easeOut(duration: 0.28)) { seen = true }
    }
}
