import UIKit
import Combine
import OSLog

/// Who is using this device and which family they're in. Drives the top-level screen:
/// Welcome (A1) → Create or join (A3) → the app.
///
/// Families live on the Kinflo server. Debug builds can also open a demo family that stays on
/// this device (`LocalServer`), for trying things out and for screenshots.
final class AppSession: ObservableObject {
    enum Phase { case loading, signedOut, needsFamily, ready }

    /// Apple / Google login. Nil for a child who joined with an invite code only.
    @Published private(set) var account: Account?
    @Published private(set) var store: FamilyStore?
    /// Shown on the Welcome screen, e.g. after a parent signed this device out.
    @Published var notice: String?
    /// Opening the family after sign-in (first download).
    @Published private(set) var isLoading = false
    /// Code entered before signing in (an adult's invite). Used straight after sign-in.
    var pendingInviteCode: String? {
        didSet { if pendingInviteCode == nil { pendingInviteNote = nil } }
    }
    /// "Sign in to join Ahmed family as Rajib", shown on Welcome while that code waits.
    @Published var pendingInviteNote: String?
    /// Set after creating a family, so the app opens "Add member" (A5) next.
    var shouldPromptAddMember = false

    private let api: APIClient
    private let demoServer: LocalServer
    private let defaults: UserDefaults
    private var saved: Saved
    private var backend: ServerBackend?

    /// What this device remembers between launches. The login itself (refresh token) is in the Keychain.
    private struct Saved: Codable {
        var deviceID = UUID()
        var account: Account?
        var familyID: UUID?
        var memberID: UUID?
        /// The debug demo family, kept on this device.
        var isDemo: Bool? = nil
    }

    private static let key = "session"

    var phase: Phase {
        if store != nil { return .ready }
        if isLoading { return .loading }
        return account == nil ? .signedOut : .needsFamily
    }

    init(api: APIClient = .shared, demoServer: LocalServer = .shared, defaults: UserDefaults = .standard) {
        self.api = api
        self.demoServer = demoServer
        self.defaults = defaults
        if let raw = defaults.data(forKey: Self.key), let decoded = try? JSONDecoder().decode(Saved.self, from: raw) {
            saved = decoded
        } else {
            saved = Saved()
        }
        account = saved.account
        restore()
        #if DEBUG
        // Screenshots / simulator checks: `simctl launch … -demoFamily` opens the demo family directly.
        if store == nil, ProcessInfo.processInfo.arguments.contains("-demoFamily") {
            openDemo()
        }
        // Local server checks: `-testSignIn "Rajib Ahmed"` signs in with a test login,
        // `-testJoin K7Q2-M9XA` joins with an invite code.
        let defaults = UserDefaults.standard
        if store == nil, let name = defaults.string(forKey: "testSignIn") {
            Task { @MainActor in
                do { try await signInForTesting(name: name) } catch { notice = error.localizedDescription }
            }
        } else if store == nil, let code = defaults.string(forKey: "testJoin") {
            Task { @MainActor in
                do { try await join(code: code) } catch { notice = error.localizedDescription }
            }
        }
        #endif
    }

    private var device: DeviceInfo { DeviceInfo(id: saved.deviceID) }

    // MARK: - Sign in / out

    /// Sign in with Apple: the server checks Apple's token and opens their family, if they have one.
    @MainActor
    /// `authorizationCode` lets the server revoke the Apple login if the account is deleted.
    func signInWithApple(idToken: String, name: String?, authorizationCode: String? = nil) async throws {
        try await signIn(provider: "apple", idToken: idToken, name: name, authorizationCode: authorizationCode)
    }

    /// Continue with Google: the server checks Google's ID token, like Apple's.
    @MainActor
    func signInWithGoogle(idToken: String, name: String?) async throws {
        try await signIn(provider: "google", idToken: idToken, name: name)
    }

    #if DEBUG
    /// Local server only: a test login without Apple or Google (the server accepts these in development).
    @MainActor
    func signInForTesting(name: String) async throws {
        let id = name.lowercased().filter { $0.isLetter || $0.isNumber }
        try await signIn(provider: "apple", idToken: "dev:apple:\(id.isEmpty ? "tester" : id):\(name)", name: name)
    }
    #endif

    @MainActor
    private func signIn(provider: String, idToken: String, name: String?, authorizationCode: String? = nil) async throws {
        var body: [String: AnyEncodable] = ["idToken": AnyEncodable(idToken), "device": AnyEncodable(device)]
        if let name, !name.isEmpty { body["name"] = AnyEncodable(name) }
        if let authorizationCode { body["authorizationCode"] = AnyEncodable(authorizationCode) }
        let result: SessionResult = try await api.send("POST", "/auth/\(provider)", body: AnyEncodable(body), auth: false)
        api.store(result)
        uploadPushToken()
        account = result.appAccount
        saved.account = account
        saved.isDemo = nil
        persist()
        if let memberID = result.memberId {
            try await openFromServer(memberID: memberID)
        } else if let code = pendingInviteCode {
            pendingInviteCode = nil
            do { try await join(code: code) } catch { notice = error.localizedDescription }
        }
    }

    /// `tellServer: false` when the server session is already gone (account deleted).
    func signOut(notice: String? = nil, tellServer: Bool = true) {
        TaskReminders.clearAll()
        if tellServer && saved.isDemo != true {
            // Tell the server (best effort), then forget the login on this phone.
            let api = self.api
            let refresh = Keychain.read("kinflo.refreshToken")
            Task {
                try? await api.call("POST", "/auth/sign-out")
                api.clearIfStill(refresh)
            }
        }
        backend?.stop()
        backend = nil
        ServerBackend.deleteCache()
        account = nil
        store = nil
        isLoading = false
        saved.account = nil
        saved.familyID = nil
        saved.memberID = nil
        saved.isDemo = nil
        self.notice = notice
        persist()
    }

    /// Deletes the Apple/Google account and this person's place in the family (App Store rule).
    /// The server refuses for the family's only parent while others remain (LAST_PARENT).
    @MainActor
    func deleteAccount() async throws {
        if saved.isDemo != true {
            try await api.call("DELETE", "/me")
            api.clearIfStill(Keychain.read("kinflo.refreshToken"))
        }
        signOut(notice: "Your account was deleted.", tellServer: false)
    }

    // MARK: - Family

    @MainActor
    func createFamily(name: String, myName: String, colorHex: UInt32) async throws {
        let result: SessionResult = try await api.send("POST", "/families", body: AnyEncodable([
            "name": AnyEncodable(name), "myName": AnyEncodable(myName), "colorHex": AnyEncodable(colorHex),
        ]))
        api.store(result)
        guard let memberID = result.memberId else { return }
        shouldPromptAddMember = true
        try await openFromServer(memberID: memberID)
    }

    /// The family and member behind a code, for the "You'll join as Ali · Child" preview.
    @MainActor
    func lookupInvite(code: String) async throws -> InviteInfo {
        #if DEBUG
        if LocalServer.normalise(code) == LocalServer.normalise(LocalServer.demoInviteCode) {
            switch demoServer.lookupInvite(code: code) {
            case .success(let found):
                return InviteInfo(familyName: found.family.name, memberName: found.member.name,
                                  role: found.member.role, colorHex: found.member.colorHex,
                                  members: found.family.members.filter { !$0.isInvited }
                                      .map { .init(name: $0.name, role: $0.role, colorHex: $0.colorHex) })
            case .failure(let error):
                throw error
            }
        }
        #endif
        let path = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        return try await api.send("GET", "/invites/\(path)", auth: false)
    }

    /// Uses the code: this phone signs in as that member. If signed in with Apple/Google,
    /// the login is attached to them too.
    @MainActor
    func join(code: String) async throws {
        #if DEBUG
        if LocalServer.normalise(code) == LocalServer.normalise(LocalServer.demoInviteCode) {
            let demoDevice = Device(id: saved.deviceID, name: UIDevice.current.name, signedInAt: .now)
            let (stored, member) = try demoServer.acceptInvite(code: code, account: nil, device: demoDevice)
            openDemo(stored, as: member)
            return
        }
        #endif
        let path = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        let result: SessionResult = try await api.send("POST", "/invites/\(path)/accept",
                                                       body: AnyEncodable(["device": device]),
                                                       auth: api.hasSession)
        api.store(result)
        if let account = result.appAccount {
            self.account = account
            saved.account = account
        }
        guard let memberID = result.memberId else { return }
        try await openFromServer(memberID: memberID)
    }

    // MARK: - App lifecycle

    /// App came to the front: fetch other people's changes, and keep checking while it's open.
    func becameActive() {
        backend?.startPolling()
    }

    func wentToBackground() {
        backend?.stopPolling()
    }

    /// Tells the server where to push for this phone's session (each new sign-in is a new session).
    func uploadPushToken() {
        guard api.hasSession, saved.isDemo != true, let token = PushNotifications.shared.token else {
            apiLog.debug("Push token not sent yet (session: \(self.api.hasSession), token: \(PushNotifications.shared.token != nil))")
            return
        }
        let api = self.api
        Task {
            do {
                try await api.call("PUT", "/me/push-token", body: AnyEncodable(["token": token]))
                apiLog.info("Push token sent")
            } catch {
                apiLog.error("Couldn't send the push token: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// A silent push said the family changed: fetch it (the app may be in the background).
    @MainActor
    func syncFromPush() async {
        await backend?.syncAndWait()
    }

    // MARK: - Demo family (debug)

    #if DEBUG
    func openDemo() {
        guard let (stored, member) = demoServer.membership(forAccount: LocalServer.demoAccount.id) else { return }
        account = LocalServer.demoAccount
        saved.account = account
        openDemo(stored, as: member)
    }

    func resetEverything() {
        demoServer.resetEverything()
        signOut()
    }
    #endif

    private func openDemo(_ stored: StoredFamily, as member: Member) {
        let demoDevice = Device(id: saved.deviceID, name: UIDevice.current.name, signedInAt: .now)
        demoServer.register(device: demoDevice, member: member.id, family: stored.family.id)
        let fresh = demoServer.family(id: stored.family.id) ?? stored
        let backend = LocalBackend(server: demoServer, memberID: member.id)
        store = FamilyStore(family: fresh.family, tasks: fresh.tasks, currentMemberID: member.id, backend: backend)
        TaskReminders.sync(family: fresh.family, tasks: fresh.tasks, memberID: member.id)
        saved.familyID = stored.family.id
        saved.memberID = member.id
        saved.isDemo = true
        notice = nil
        persist()
    }

    // MARK: - Private

    /// Re-opens the family on launch: straight from the copy on this phone, then catches up.
    private func restore() {
        if saved.isDemo == true {
            guard let familyID = saved.familyID, let memberID = saved.memberID,
                  let stored = demoServer.family(id: familyID),
                  let member = stored.family.members.first(where: { $0.id == memberID }) else {
                signOut()
                return
            }
            guard demoServer.isDeviceActive(saved.deviceID, member: memberID, family: familyID) else {
                signOut(notice: "This device was signed out by a parent. Ask them for a new invite code.")
                return
            }
            openDemo(stored, as: member)
            return
        }
        guard api.hasSession else {
            // Logged out (or the app was reinstalled: the Keychain may outlive it, the rest doesn't).
            if account != nil || saved.memberID != nil { signOut() }
            return
        }
        if let memberID = saved.memberID, let cache = ServerBackend.loadCache() {
            open(memberID: memberID, cache: cache)
            return
        }
        // Signed in, but nothing on this phone yet (or they created a family on another phone).
        isLoading = true
        Task { @MainActor in
            do {
                let me: MeReply = try await api.send("GET", "/me")
                if let memberID = me.member?.id {
                    try await openFromServer(memberID: memberID)
                } else {
                    isLoading = false
                }
            } catch let error as APIError where error.isSignedOut {
                signOut(notice: "Please sign in again.")
            } catch {
                // Offline: try again next launch; show the family set-up meanwhile.
                isLoading = false
                notice = error.localizedDescription
            }
        }
    }

    private struct MeReply: Decodable {
        struct Who: Decodable { let id: UUID }
        let member: Who?
    }

    /// Downloads the family, then opens the app.
    @MainActor
    private func openFromServer(memberID: UUID) async throws {
        isLoading = true
        defer { isLoading = false }
        do {
            let cache = try await ServerBackend.firstSync(api: api)
            open(memberID: memberID, cache: cache)
        } catch {
            // The screen that started this (Join, Sign in) is gone by now, so its own alert
            // would never show: say it on the screen they land on instead.
            apiLog.error("Couldn't open the family: \(String(describing: error), privacy: .public)")
            notice = "Couldn't open your family: \(error.localizedDescription)"
            throw error
        }
    }

    private func open(memberID: UUID, cache: ServerBackend.Cache) {
        backend?.stop()
        let backend = ServerBackend(api: api, memberID: memberID, cache: cache)
        let store = FamilyStore(family: cache.family, tasks: cache.tasks, currentMemberID: memberID, backend: backend)
        backend.store = store
        backend.onSignedOut = { [weak self] message in self?.signOut(notice: message) }
        self.backend = backend
        self.store = store
        backend.changed(store, op: nil)
        backend.startPolling()
        uploadPushToken()
        #if DEBUG
        ServerSelfTest.runIfAsked(store)
        #endif
        saved.familyID = cache.family.id
        saved.memberID = memberID
        saved.isDemo = nil
        notice = nil
        persist()
    }

    private func persist() {
        if let raw = try? JSONEncoder().encode(saved) { defaults.set(raw, forKey: Self.key) }
    }
}

extension AppSession {
    /// In-memory session for SwiftUI previews.
    static var preview: AppSession {
        AppSession(demoServer: LocalServer(fileURL: nil), defaults: UserDefaults(suiteName: "preview") ?? .standard)
    }
}
