import SwiftUI

/// Family → Support Famtas. Three one-off tips; nothing is unlocked, nothing nags.
struct TipJarSheet: View {
    @StateObject private var jar = TipJar.shared
    @Environment(\.dismiss) private var dismiss
    @State private var thanked = false

    var body: some View {
        VStack(spacing: 0) {
            Text(thanked ? "💛" : "☕")
                .font(.system(size: 30))
                .frame(width: 64, height: 64)
                .background(Theme.highSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .scaleEffect(thanked ? 1.12 : 1)
                .padding(.top, 30)
                .padding(.bottom, 14)
                .accessibilityHidden(true)

            Text(thanked ? "Thank you!" : "Support Famtas")
                .font(.system(size: 21, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)

            Text(thanked
                 ? "Your tip really helps. It keeps Famtas growing for every family."
                 : "Famtas is made by an independent developer. If it makes your family's day easier, a tip helps keep it going.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink2)
                .lineSpacing(2)
                .padding(.top, 8)
                .padding(.horizontal, 10)

            VStack(spacing: 0) {
                ForEach(Array(Tip.allCases.enumerated()), id: \.element) { index, tip in
                    Button { buy(tip) } label: {
                        HStack(spacing: 12) {
                            Text(tip.emoji).font(.system(size: 22))
                            Text(tip.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                            Spacer()
                            if jar.buying == tip {
                                ProgressView()
                            } else {
                                Text(jar.price(tip))
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(Theme.brand)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Theme.brand.opacity(0.1), in: Capsule())
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(jar.buying != nil)
                    if index < Tip.allCases.count - 1 { RowDivider(leading: 48) }
                }
            }
            .card(padding: 0)
            .padding(.top, 18)

            if let error = jar.errorMessage {
                Text(error)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.urgent)
                    .padding(.top, 10)
            }

            Text("Tips are one-off and don't unlock anything. Premium is separate.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink3)
                .padding(.top, 12)

            Spacer(minLength: 12)

            Button(thanked ? "Close" : "Maybe later") { dismiss() }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ink2)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .background(Theme.background)
        .presentationDetents([.height(520)])
        .presentationDragIndicator(.visible)
        .sheetCornerRadius(28)
        .haptic(.success, trigger: thanked) { _, done in done }
        .task { await jar.load() }
        .onDisappear { jar.errorMessage = nil }
    }

    private func buy(_ tip: Tip) {
        Task {
            if await jar.buy(tip) {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.5)) { thanked = true }
            }
        }
    }
}

#Preview {
    Color.clear.sheet(isPresented: .constant(true)) { TipJarSheet() }
}
