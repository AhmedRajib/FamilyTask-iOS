import SwiftUI

/// Opens right after an adult's or parent's invite code is scanned or typed: "Sign in to join
/// The Ahmed Home as Ahmed". Signing in uses the code straight away (AppSession.pendingInviteCode),
/// so the family opens without going back to the Welcome screen. Children never see this.
struct InviteSignInSheet: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.dismiss) private var dismiss
    let info: InviteInfo
    let code: String
    @State private var signingIn = false

    private var member: Member { Member(name: info.memberName, role: info.role, colorHex: info.colorHex) }

    var body: some View {
        VStack(spacing: 0) {
            AvatarView(member: member, size: 60)
                .padding(.top, 28)

            Text("Sign in to join")
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink2)
                .padding(.top, 12)
            Text("\(info.familyName) 🏡")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 2)
            (Text("as ").foregroundColor(Theme.ink2)
             + Text("\(info.memberName) · \(info.role.title)").bold().foregroundColor(Theme.ink))
                .font(.system(size: 15))
                .padding(.top, 4)

            Text("Sign in once, so you can always get back into your family, even on a new phone.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink3)
                .multilineTextAlignment(.center)
                .padding(.top, 14)
                .padding(.horizontal, 8)

            if let notice = session.notice {
                Text(notice)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.urgent)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .background(Theme.urgentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.top, 14)
            }

            Spacer(minLength: 20)

            SignInButtons(busy: $signingIn)

            Button("Not now") { dismiss() }
                .font(.system(size: 15, weight: .semibold))
                .tint(Theme.ink2)
                .padding(.top, 12)
                .disabled(signingIn)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(Theme.background)
        .overlay {
            if signingIn {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.large)
                    Text("Joining \(info.familyName)…")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.ink2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background.opacity(0.75))
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(signingIn)
        .onAppear {
            session.notice = nil
            // Used by AppSession as soon as the Apple/Google login is accepted.
            session.pendingInviteCode = code
        }
        .onDisappear {
            // Closed without joining: forget the code (it's nil already if it was used).
            session.pendingInviteCode = nil
        }
    }
}

extension InviteInfo: Identifiable {
    var id: String { "\(familyName)|\(memberName)" }
}
