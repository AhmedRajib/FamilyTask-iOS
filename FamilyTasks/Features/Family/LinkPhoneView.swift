import Combine
import SwiftUI

/// "Use on another phone": a QR code that signs another phone in as me, like WhatsApp's linked
/// devices. The code lasts 5 minutes and works once; a fresh one comes automatically when it runs
/// out, and it's taken back when this screen closes. This phone stays signed in.
struct LinkPhoneView: View {
    @EnvironmentObject private var store: FamilyStore

    @State private var link: LinkCode?
    @State private var error: String?
    @State private var loading = false
    @State private var now = Date()

    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var secondsLeft: Int {
        guard let link else { return 0 }
        return max(0, Int(link.expiresAt.timeIntervalSince(now).rounded(.up)))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Text("On your other phone, open Kinflo and tap **Already use Kinflo on another phone? Scan to sign in**, then point it here.")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.ink2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)

                codeCard
                    .padding(.top, 20)

                VStack(alignment: .leading, spacing: 10) {
                    hint("lock.fill", "Only show this to yourself. Anyone who scans it is signed in as you.")
                    hint("iphone", "This phone stays signed in. You can sign phones out in Family → your name.")
                }
                .padding(.top, 22)
            }
            .padding(20)
        }
        .background(Theme.background)
        .navigationTitle("Use on another phone")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .onReceive(tick) { date in
            now = date
            // Expired: quietly make a new one.
            if link != nil, secondsLeft == 0, !loading { Task { await refresh() } }
        }
        .onDisappear { Task { await store.cancelLinkCode() } }
    }

    private var codeCard: some View {
        VStack(spacing: 14) {
            ZStack {
                if let link {
                    QRCodeView(text: InvitePayload.encode(link.code))
                        .padding(14)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .id(link.code)
                        .accessibilityLabel("QR code to sign in on another phone")
                } else if let error {
                    VStack(spacing: 10) {
                        Text(error)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.urgent)
                            .multilineTextAlignment(.center)
                        Button("Try again") { Task { await refresh() } }
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .padding()
                } else {
                    ProgressView()
                }
            }
            .frame(width: 236, height: 236)
            .animation(Theme.spring, value: link)

            if let link {
                Text(link.code)
                    .font(.system(size: 24, weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .accessibilityLabel("Or type the code \(link.code.map(String.init).joined(separator: " "))")
                Text(secondsLeft > 0 ? "New code in \(secondsLeft / 60):\(String(format: "%02d", secondsLeft % 60))" : "Making a new code…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(secondsLeft <= 30 ? Theme.highText : Theme.ink3)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity)
        .card(padding: 20)
    }

    private func hint(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.ink3)
                .frame(width: 18)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @MainActor
    private func refresh() async {
        loading = true
        defer { loading = false }
        do {
            let fresh = try await store.makeLinkCode()
            withAnimation(Theme.spring) { link = fresh; error = nil }
            now = .now
        } catch {
            withAnimation(Theme.spring) { link = nil; self.error = error.localizedDescription }
        }
    }
}
