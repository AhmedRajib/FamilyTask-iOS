import SwiftUI

/// A7 · Use a code (scanned or typed): a family invite, or "use on another phone" from my own
/// other phone. The server decides which; the preview says "You'll join as…" or "This phone will be…".
/// The code decides the family, the profile and the role. Children join without a login; adults
/// sign in first so they can get back in later (a link code brings its login with it).
struct JoinFamilyView: View {
    @EnvironmentObject private var session: AppSession
    @State private var code = ""
    @State private var scanned = false
    @State private var cameraAccess = CodeScannerView.access
    @State private var joinError: String?
    @State private var lookup: Lookup?
    @State private var joining = false
    /// The "Sign in to join" popup for adults and parents.
    @State private var signInFor: InviteInfo?
    @FocusState private var focused: Bool

    private enum Lookup: Equatable {
        case checking
        case found(InviteInfo)
        case failed(String)

        static func == (a: Lookup, b: Lookup) -> Bool {
            switch (a, b) {
            case (.checking, .checking): true
            case (.found(let x), .found(let y)): x.memberName == y.memberName && x.familyName == y.familyName
            case (.failed(let x), .failed(let y)): x == y
            default: false
            }
        }
    }

    private var normalised: String { LocalServer.normalise(code) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                scannerBox

                SectionLabel("or enter the code")
                    .multilineTextAlignment(.center)
                    .padding(.top, 18)
                    .padding(.bottom, 8)
                TextField("XXXX-XXXX", text: $code)
                    .font(.system(size: 24, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onChange(of: code) { new in format(new) }
                    .card(padding: 14)

                result
                    .padding(.top, 14)
                    .animation(Theme.spring, value: lookup)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
        .navigationTitle("Scan or enter a code")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) { joinButton }
        .alert("Couldn't join", isPresented: Binding(get: { joinError != nil }, set: { if !$0 { joinError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(joinError ?? "")
        }
        .haptic(.success, trigger: scanned)
        .sheet(item: $signInFor) { info in
            InviteSignInSheet(info: info, code: normalised)
        }
        // Check the code with the server once all 8 characters are in.
        .task(id: normalised) {
            guard normalised.count == 8 else { lookup = nil; return }
            lookup = .checking
            do {
                let info = try await session.lookupInvite(code: normalised)
                lookup = .found(info)
                // Adults and parents sign in first: ask right away instead of sending them back.
                if needsSignIn { signInFor = info }
            } catch is CancellationError {
            } catch {
                lookup = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Scanner

    @ViewBuilder
    private var scannerBox: some View {
        let live = cameraAccess == .allowed && !scanned
        ZStack(alignment: .bottom) {
            if live {
                CodeScannerView { found in
                    code = found
                    scanned = true
                    focused = false
                }
            } else {
                Color(hex: 0x2A2723)
                VStack(spacing: 8) {
                    Image(systemName: scanned ? "checkmark.circle.fill" : "qrcode.viewfinder")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(scanned ? Theme.done : .white.opacity(0.85))
                    Text(scannerMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    if !scanned && cameraAccess == .denied {
                        Button("Allow camera in Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .tint(.white)
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            if live {
                Text("📷 Point at the Kinflo QR code")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.5), in: Capsule())
                    .padding(.bottom, 12)
            }
        }
        .frame(height: 200)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.top, 8)
        .animation(Theme.spring, value: scanned)
        .animation(Theme.spring, value: cameraAccess)
        .task {
            // Ask for the camera the first time this screen opens.
            if cameraAccess == .notAsked { _ = await CodeScannerView.requestAccess() }
            cameraAccess = CodeScannerView.access
        }
        // Back from Settings with the camera switched on.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            cameraAccess = CodeScannerView.access
        }
    }

    private var scannerMessage: String {
        if scanned { return "Code scanned" }
        switch cameraAccess {
        case .notAsked, .allowed: return "Starting the camera…"
        case .denied: return "Kinflo can't use the camera. Allow it in Settings, or type the code below."
        case .noCamera: return "Camera isn't available here. Type the code below."
        }
    }

    // MARK: - Preview of who you'll be

    @ViewBuilder
    private var result: some View {
        switch lookup {
        case .checking:
            ProgressView().padding(.top, 10)
        case .found(let info):
            InvitePreview(info: info)
                .transition(.scale(scale: 0.95).combined(with: .opacity))
        case .failed(let message):
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(Theme.urgent)
                .multilineTextAlignment(.center)
                .transition(.opacity)
        case nil:
            #if DEBUG
            Text("Demo: try code **\(LocalServer.demoInviteCode)** to join the demo family as Nana.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink3)
                .multilineTextAlignment(.center)
            #else
            EmptyView()
            #endif
        }
    }

    // MARK: - Join

    /// Adults and parents need their own login before joining; children don't.
    private var needsSignIn: Bool {
        guard case .found(let info) = lookup else { return false }
        // A link code is the same person: their login comes with it.
        return session.account == nil && info.role != .child && info.isLink != true
    }

    @ViewBuilder
    private var joinButton: some View {
        VStack(spacing: 8) {
            if needsSignIn {
                Text("Sign in first, so you can get back in on a new phone.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink2)
                    .multilineTextAlignment(.center)
            }
            Button(buttonTitle, action: join)
                .buttonStyle(PrimaryButtonStyle(color: needsSignIn ? Theme.ink : Theme.done))
                .disabled(!lookupSucceeded || joining)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Theme.background)
        .animation(.quick, value: needsSignIn)
    }

    private var lookupSucceeded: Bool {
        if case .found = lookup { return true }
        return false
    }

    private var buttonTitle: String {
        guard case .found(let info) = lookup else { return "Continue" }
        if joining { return info.isLink == true ? "Signing in…" : "Joining…" }
        if info.isLink == true { return "Continue as \(info.memberName)" }
        return needsSignIn ? "Sign in to join" : "Join \(info.familyName)"
    }

    private func join() {
        if needsSignIn {
            if case .found(let info) = lookup { signInFor = info }
            return
        }
        joining = true
        Task {
            defer { joining = false }
            do {
                try await session.join(code: normalised)
            } catch {
                joinError = error.localizedDescription
            }
        }
    }

    /// Keeps the field as "XXXX-XXXX".
    private func format(_ new: String) {
        let raw = String(LocalServer.normalise(new).prefix(8))
        let formatted = raw.count > 4 ? raw.prefix(4) + "-" + raw.dropFirst(4) : Substring(raw)
        if String(formatted) != new { code = String(formatted) }
    }
}

private struct InvitePreview: View {
    let info: InviteInfo

    private var members: [Member] {
        info.members.map { Member(name: $0.name, role: $0.role, colorHex: $0.colorHex) }
    }
    private var inviter: [Member] { members.filter { $0.role == .parent } }
    private var member: Member { Member(name: info.memberName, role: info.role, colorHex: info.colorHex) }

    var body: some View {
        if info.isLink == true { linkBody } else { inviteBody }
    }

    /// "This phone will be Rajib · Parent in Ahmed family".
    private var linkBody: some View {
        VStack(spacing: 6) {
            AvatarView(member: member, size: 52)
            Text("This phone will be")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink2)
                .padding(.top, 6)
            Text(member.name)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(Theme.ink)
            Text("\(member.role.title) · \(info.familyName)")
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink2)
            Text("Your other phone stays signed in.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink3)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .card(padding: 16)
        .accessibilityElement(children: .combine)
    }

    private var inviteBody: some View {
        VStack(spacing: 6) {
            AvatarStack(members: Array(members.prefix(4)), size: 34)
            Text("\(inviter.first?.name ?? "Your family") invited you to")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink2)
                .padding(.top, 4)
            Text("\(info.familyName) 🏡")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(Theme.ink)
            HStack(spacing: 7) {
                AvatarView(member: member, size: 24)
                Text("You'll join as ").foregroundColor(Theme.ink2)
                + Text("\(member.name) · \(member.role.title)").bold().foregroundColor(Theme.ink)
            }
            .font(.system(size: 14))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(Theme.doneSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .padding(.top, 8)
        }
        .card(padding: 16)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack { JoinFamilyView() }.environmentObject(AppSession.preview)
}
