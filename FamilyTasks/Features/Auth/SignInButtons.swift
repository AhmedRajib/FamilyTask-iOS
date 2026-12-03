import SwiftUI
import AuthenticationServices

/// "Continue with Apple" + "Continue with Google", used on the Welcome screen and in the
/// sign-in popup after scanning an invite. Signing in goes through AppSession, which also uses
/// a waiting invite code (`pendingInviteCode`) once the login is done.
struct SignInButtons: View {
    @EnvironmentObject private var session: AppSession
    /// True while the server checks the login, so the screen can show a spinner.
    @Binding var busy: Bool
    @State private var errorMessage: String?
    @State private var showGoogleInfo = false
    @State private var google = GoogleSignIn()

    var body: some View {
        VStack(spacing: 9) {
            SignInWithAppleButton(.continue) { request in
                request.requestedScopes = [.fullName, .email]
            } onCompletion: { result in
                handleApple(result)
            }
            .signInWithAppleButtonStyle(.black)
            .frame(height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))

            Button(action: continueWithGoogle) {
                HStack(spacing: 8) {
                    Text("G").font(.system(size: 17, weight: .heavy)).foregroundStyle(Color(hex: 0x4285F4))
                    Text("Continue with Google")
                }
            }
            .buttonStyle(OutlineButtonStyle())
        }
        .disabled(busy)
        .alert("Couldn't sign in", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("Google sign-in", isPresented: $showGoogleInfo) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Google sign-in is being set up. Use Apple for now.")
        }
    }

    private func handleApple(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8) else {
                errorMessage = "Apple didn't send a sign-in token. Please try again."
                return
            }
            // Apple only shares the name the first time someone signs in; the server keeps it.
            let name = credential.fullName.map {
                PersonNameComponentsFormatter.localizedString(from: $0, style: .default)
            } ?? ""
            let code = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
            run { try await session.signInWithApple(idToken: idToken, name: name, authorizationCode: code) }
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            errorMessage = error.localizedDescription
        }
    }

    private func continueWithGoogle() {
        guard GoogleSignIn.isConfigured else { showGoogleInfo = true; return }
        Task {
            do {
                let result = try await google.signIn()
                run { try await session.signInWithGoogle(idToken: result.idToken, name: result.name) }
            } catch GoogleSignIn.Failure.cancelled {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Signs in with the server, showing a spinner and any error.
    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do { try await work() } catch { errorMessage = error.localizedDescription }
        }
    }
}
