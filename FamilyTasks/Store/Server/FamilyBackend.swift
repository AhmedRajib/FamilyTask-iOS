import Foundation
import OSLog

/// Where a family's changes go: the Famtas server, or (debug demo) the on-device stand-in.
protocol FamilyBackend: AnyObject {
    /// The demo family on this device only; debug tools like "Use the app as" are allowed.
    var isDemo: Bool { get }
    /// Called after every change on this phone, with the change to send (nil = nothing to send).
    func changed(_ store: FamilyStore, op: ServerOp?)
    /// Adding someone needs the server: it makes their invite code.
    func addMember(_ store: FamilyStore, name: String, role: Role, colorHex: UInt32) async throws -> Member
    func newInvite(_ store: FamilyStore, for id: UUID, signOutDevices: Bool) async throws -> Invite
    /// "Use Famtas on another phone": a 5-minute, one-time code for myself.
    func makeLinkCode(_ store: FamilyStore) async throws -> LinkCode
    func cancelLinkCode(_ store: FamilyStore) async
}

/// A short-lived code that signs another phone in as me.
struct LinkCode: Decodable, Equatable {
    let code: String
    let expiresAt: Date
}

extension FamilyBackend {
    /// Demo / previews: a pretend code, so the screen can be tried.
    func makeLinkCode(_ store: FamilyStore) async throws -> LinkCode {
        LinkCode(code: LocalServer.makeInvite().code, expiresAt: .now.addingTimeInterval(5 * 60))
    }
    func cancelLinkCode(_ store: FamilyStore) async {}
}

/// SwiftUI previews: saves nowhere.
final class PreviewBackend: FamilyBackend {
    var isDemo: Bool { true }
    func changed(_ store: FamilyStore, op: ServerOp?) {}
    func addMember(_ store: FamilyStore, name: String, role: Role, colorHex: UInt32) async throws -> Member {
        Member(name: name, role: role, colorHex: colorHex, invite: LocalServer.makeInvite())
    }
    func newInvite(_ store: FamilyStore, for id: UUID, signOutDevices: Bool) async throws -> Invite {
        LocalServer.makeInvite()
    }
}

/// Debug demo family: everything stays in the on-device JSON file.
final class LocalBackend: FamilyBackend {
    private let server: LocalServer
    private let memberID: UUID

    init(server: LocalServer, memberID: UUID) {
        self.server = server
        self.memberID = memberID
    }

    var isDemo: Bool { true }

    func changed(_ store: FamilyStore, op: ServerOp?) {
        server.save(family: store.family, tasks: store.tasks)
        TaskReminders.sync(family: store.family, tasks: store.tasks, memberID: memberID)
    }

    func addMember(_ store: FamilyStore, name: String, role: Role, colorHex: UInt32) async throws -> Member {
        Member(name: name, role: role, colorHex: colorHex, invite: LocalServer.makeInvite())
    }

    func newInvite(_ store: FamilyStore, for id: UUID, signOutDevices: Bool) async throws -> Invite {
        LocalServer.makeInvite()
    }
}

/// The real thing: changes show at once, go to the Famtas server in order (kept on disk while
/// offline), and other people's changes come back through `GET /sync`.
final class ServerBackend: FamilyBackend {
    weak var store: FamilyStore?
    /// A parent signed this phone out, or the person was removed.
    var onSignedOut: ((String) -> Void)?

    private let api: APIClient
    private let memberID: UUID
    private var cache: Cache
    private var running = false
    private var again = false
    private var retry: Task<Void, Never>?
    private var poller: Task<Void, Never>?

    var isDemo: Bool { false }

    /// What's kept on disk: the family as last seen, where sync got to, and unsent changes.
    struct Cache: Codable {
        var family: Family
        var tasks: [FamilyTask]
        var cursor: String
        var outbox: [ServerOp] = []
        /// Something was refused: the next sync starts from scratch to undo it on this phone.
        var needsFullSync = false
    }

    init(api: APIClient = .shared, memberID: UUID, cache: Cache) {
        self.api = api
        self.memberID = memberID
        self.cache = cache
    }

    // MARK: - Cache on disk

    static var cacheURL: URL {
        URL.applicationSupportDirectory.appending(path: "Kinflo/family-cache.json")
    }

    static func loadCache() -> Cache? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        return try? JSON.decoder.decode(Cache.self, from: data)
    }

    static func deleteCache() {
        try? FileManager.default.removeItem(at: cacheURL)
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: Self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Readable after first unlock, so a background push can sync.
            try JSON.encoder.encode(cache).write(to: Self.cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            apiLog.error("Couldn't save the family cache: \(String(describing: error), privacy: .public)")
        }
    }

    /// Downloads the whole family for a phone that just signed in.
    static func firstSync(api: APIClient) async throws -> Cache {
        let reply: SyncResponse = try await api.send("GET", "/sync?since=0")
        var family = Family(name: "", members: [], places: [], times: [], templates: [])
        var tasks: [FamilyTask] = []
        reply.apply(to: &family, tasks: &tasks, full: true)
        return Cache(family: family, tasks: tasks, cursor: reply.cursor)
    }

    var family: Family { cache.family }
    var tasks: [FamilyTask] { cache.tasks }

    // MARK: - FamilyBackend

    func changed(_ store: FamilyStore, op: ServerOp?) {
        cache.family = store.family
        cache.tasks = store.tasks
        if let op { cache.outbox.append(op) }
        persist()
        TaskReminders.sync(family: store.family, tasks: store.tasks, memberID: memberID)
        if op != nil { syncNow() }
    }

    func addMember(_ store: FamilyStore, name: String, role: Role, colorHex: UInt32) async throws -> Member {
        let wire: WireMember = try await api.send("POST", "/members", body: AnyEncodable([
            "name": AnyEncodable(name), "role": AnyEncodable(role), "colorHex": AnyEncodable(colorHex),
        ]))
        return wire.member
    }

    func newInvite(_ store: FamilyStore, for id: UUID, signOutDevices: Bool) async throws -> Invite {
        let wire: WireMember = try await api.send("POST", "/members/\(id)/invite",
                                                  body: AnyEncodable(["signOutDevices": signOutDevices]))
        guard let invite = wire.invite else { throw APIError(status: 0, code: "NO_INVITE", message: "Couldn't make a new code. Try again.") }
        return invite
    }

    func makeLinkCode(_ store: FamilyStore) async throws -> LinkCode {
        try await api.send("POST", "/me/link-code")
    }

    func cancelLinkCode(_ store: FamilyStore) async {
        try? await api.call("DELETE", "/me/link-code")
    }

    // MARK: - Sync

    /// Sends waiting changes, then fetches everyone else's. Safe to call often.
    func syncNow() {
        guard !running else { again = true; return }
        running = true
        retry?.cancel()
        Task { await run() }
    }

    /// Syncs and returns when done (or after 20 s), for background pushes that must finish quickly.
    func syncAndWait() async {
        syncNow()
        for _ in 0..<100 where running {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// While the app is open: check for other people's changes every 20 seconds.
    /// Push "sync" nudges make it instant; this covers a missed push.
    func startPolling() {
        poller?.cancel()
        poller = Task { [weak self] in
            while !Task.isCancelled {
                self?.syncNow()
                try? await Task.sleep(nanoseconds: 20 * 1_000_000_000)
            }
        }
    }

    func stopPolling() {
        poller?.cancel()
        poller = nil
    }

    func stop() {
        stopPolling()
        retry?.cancel()
        onSignedOut = nil
    }

    private func run() async {
        defer { running = false }
        var attempts = 0
        while true {
            again = false
            // 1. Send changes, oldest first.
            while let op = cache.outbox.first {
                do {
                    let r = op.request
                    try await api.call(r.method, r.path, body: r.body)
                    cache.outbox.removeFirst()
                    persist()
                } catch let error as APIError where error.isTemporary && !op.isVerifyPurchase {
                    scheduleRetry()
                    return
                } catch let error as APIError where error.isSignedOut {
                    onSignedOut?("This device was signed out. Ask a parent for a new invite code, or sign in again.")
                    return
                } catch {
                    // Refused (no permission, already gone…): drop it and put the phone back in step.
                    // A purchase check that fails is dropped too, even when it's temporary: it must
                    // never hold back the tasks behind it. The next launch sends it again
                    // (the full sync below puts the server's Premium back on this phone).
                    cache.outbox.removeFirst()
                    cache.needsFullSync = true
                    persist()
                    store?.report(error.localizedDescription)
                }
            }

            // 2. Fetch changes.
            let full = cache.needsFullSync
            let reply: SyncResponse
            do {
                reply = try await api.send("GET", "/sync?since=\(full ? "0" : cache.cursor)")
            } catch let error as APIError where error.isSignedOut {
                onSignedOut?("This device was signed out. Ask a parent for a new invite code, or sign in again.")
                return
            } catch {
                scheduleRetry()
                return
            }
            // Something changed on the phone meanwhile: send it first, then fetch again.
            guard cache.outbox.isEmpty else {
                attempts += 1
                if attempts > 5 { scheduleRetry(); return }
                continue
            }
            apply(reply, full: full)
            if !again { return }
        }
    }

    private func apply(_ reply: SyncResponse, full: Bool) {
        let nothingNew = !full && reply.cursor == cache.cursor
        cache.cursor = reply.cursor
        cache.needsFullSync = false
        if nothingNew { persist(); return }
        var family = cache.family
        var tasks = cache.tasks
        reply.apply(to: &family, tasks: &tasks, full: full)
        cache.family = family
        cache.tasks = tasks
        persist()
        // The person was removed from the family: their own member row is gone.
        guard family.members.contains(where: { $0.id == memberID }) else {
            onSignedOut?("You were removed from the family. Ask a parent for a new invite code.")
            return
        }
        store?.replace(family: family, tasks: tasks)
        TaskReminders.sync(family: family, tasks: tasks, memberID: memberID)
    }

    private func scheduleRetry() {
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.syncNow()
        }
    }
}
