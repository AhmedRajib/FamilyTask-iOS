import SwiftUI

/// Animated launch: follows the static launch screen (same warm background), plays once on cold
/// launch while the app builds underneath, then fades away. Reduce Motion → a plain fade.
struct SplashView: View {
    let onFinished: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var iconIn = false
    @State private var ripple = false
    @State private var textIn = false
    @State private var shine = false
    @State private var leaving = false

    private let iconSize: CGFloat = 132
    /// iOS app icon corner ratio.
    private var corner: CGFloat { iconSize * 0.2237 }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()

            VStack(spacing: 26) {
                ZStack {
                    // Soft indigo glow behind the icon.
                    Circle()
                        .fill(RadialGradient(colors: [Color(hex: 0x6A5BFF).opacity(0.30), .clear],
                                             center: .center, startRadius: 0, endRadius: 170))
                        .frame(width: 340, height: 340)
                        .scaleEffect(iconIn ? 1 : 0.4)
                        .opacity(iconIn ? 1 : 0)

                    // Ring that ripples out once the icon lands.
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .stroke(Theme.brand.opacity(0.45), lineWidth: 2)
                        .frame(width: iconSize, height: iconSize)
                        .scaleEffect(ripple ? 1.75 : 1)
                        .opacity(ripple || !iconIn ? 0 : 1)

                    icon
                }
                .frame(height: iconSize)

                VStack(spacing: 6) {
                    Text("Kinflo")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    Text("Tasks for the whole family")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.ink2)
                }
                .opacity(textIn ? 1 : 0)
                .offset(y: textIn || reduceMotion ? 0 : 14)
            }
            .offset(y: -20)
        }
        .opacity(leaving ? 0 : 1)
        .scaleEffect(leaving && !reduceMotion ? 1.06 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Kinflo")
        .task { await play() }
    }

    private var icon: some View {
        Image("AppLogo")
            .resizable()
            .interpolation(.high)
            .frame(width: iconSize, height: iconSize)
            // Glass shine sweeping across.
            .overlay {
                GeometryReader { proxy in
                    let w = proxy.size.width
                    LinearGradient(colors: [.white.opacity(0), .white.opacity(0.55), .white.opacity(0)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: w * 0.45, height: w * 2)
                        .rotationEffect(.degrees(20))
                        .offset(x: shine ? w * 1.3 : -w * 0.8, y: -w * 0.5)
                        .opacity(shine ? 1 : 0.9)
                }
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .shadow(color: Color(hex: 0x3D2FB0).opacity(0.35), radius: 22, y: 14)
            .scaleEffect(iconIn || reduceMotion ? 1 : 0.5)
            .rotationEffect(.degrees(iconIn || reduceMotion ? 0 : -12))
            .opacity(iconIn ? 1 : 0)
    }

    private func play() async {
        func wait(_ seconds: Double) async {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.25)) { iconIn = true; textIn = true }
            await wait(0.8)
            withAnimation(.easeIn(duration: 0.25)) { leaving = true }
            await wait(0.25)
            onFinished()
            return
        }
        withAnimation(.spring(response: 0.55, dampingFraction: 0.6)) { iconIn = true }
        await wait(0.25)
        withAnimation(.easeOut(duration: 1.0)) { ripple = true }
        await wait(0.12)
        withAnimation(.entrance) { textIn = true }
        await wait(0.08)
        withAnimation(.easeInOut(duration: 0.75)) { shine = true }
        await wait(0.85)
        withAnimation(.easeIn(duration: 0.3)) { leaving = true }
        await wait(0.3)
        onFinished()
    }
}

#Preview {
    SplashView {}
}
