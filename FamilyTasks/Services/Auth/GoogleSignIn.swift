import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// "Continue with Google" without the Google SDK: Google's sign-in page in a system web sheet
/// (ASWebAuthenticationSession) with PKCE, the flow Google documents for native iOS apps.
/// The resulting ID token goes to the Famtas server, which checks it against GOOGLE_CLIENT_IDS.
@MainActor
final class GoogleSignIn: NSObject {
    /// The iOS OAuth client, read from GoogleService-Info.plist (`CLIENT_ID`). Firebase only writes
    /// it there once Google is turned on in Authentication → Sign-in method. Not a secret.
    /// Nil hides the flow behind an alert.
    static let clientID: String? = {
        guard let url = Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist"),
              let plist = NSDictionary(contentsOf: url),
              let id = plist["CLIENT_ID"] as? String, !id.isEmpty else { return nil }
        return id
    }()

    static var isConfigured: Bool { clientID != nil }

    struct Result {
        let idToken: String
        let name: String?
    }

    enum Failure: LocalizedError {
        case notConfigured, cancelled, noToken(String)
        var errorDescription: String? {
            switch self {
            case .notConfigured: "Google sign-in isn't set up yet. Use Apple for now."
            case .cancelled: nil
            case .noToken(let detail): "Google didn't finish signing you in (\(detail)). Please try again."
            }
        }
    }

    private var session: ASWebAuthenticationSession?

    func signIn() async throws -> Result {
        guard let clientID = Self.clientID else { throw Failure.notConfigured }
        // Google's iOS clients redirect to the reversed client ID scheme.
        let scheme = clientID.split(separator: ".").reversed().joined(separator: ".")
        let redirectURI = "\(scheme):/oauth2redirect"
        let verifier = Self.randomString()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomString()

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "openid profile email"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "prompt", value: "select_account"),
        ]

        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: components.url!, callbackURLScheme: scheme) { url, error in
                if let url { continuation.resume(returning: url); return }
                if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    continuation.resume(throwing: Failure.cancelled)
                } else {
                    continuation.resume(throwing: error ?? Failure.noToken("no reply"))
                }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { continuation.resume(throwing: Failure.noToken("couldn't open")) }
        }
        session = nil

        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = item("error") { throw error == "access_denied" ? Failure.cancelled : Failure.noToken(error) }
        guard item("state") == state, let code = item("code") else { throw Failure.noToken("bad reply") }

        // Swap the one-time code for the ID token (PKCE: no client secret on iOS).
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [
            .init(name: "code", value: code),
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "grant_type", value: "authorization_code"),
            .init(name: "code_verifier", value: verifier),
        ]
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        struct TokenReply: Decodable { let id_token: String?; let error: String? }
        let reply = try JSONDecoder().decode(TokenReply.self, from: data)
        guard let idToken = reply.id_token else { throw Failure.noToken(reply.error ?? "no token") }
        return Result(idToken: idToken, name: Self.claim("name", in: idToken))
    }

    /// Reads one claim from the token's payload (the server verifies the signature).
    private static func claim(_ key: String, in jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var base64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object[key] as? String
    }

    private static func randomString() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URL
    }
}

extension GoogleSignIn: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
