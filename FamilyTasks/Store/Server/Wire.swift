import Foundation

// What the Famtas API sends back. Most app models decode straight from the server's JSON
// (the field names match); members and comments need a little mapping.

/// Reply to sign-in, invite, create-family and refresh.
struct SessionResult: Decodable {
    struct WireAccount: Decodable {
        let id: String
        let name: String
        let provider: String
    }

    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
    let account: WireAccount?
    let memberId: UUID?
    let familyId: UUID?

    var appAccount: Account? {
        account.map { Account(id: $0.id, name: $0.name, email: nil, provider: Account.Provider(rawValue: $0.provider) ?? .apple) }
    }
}

/// "You'll join as Ali · Child", before using an invite code.
struct InviteInfo: Decodable {
    struct Person: Decodable {
        let name: String
        let role: Role
        let colorHex: UInt32
    }

    let familyName: String
    let memberName: String
    let role: Role
    let colorHex: UInt32
    /// People already in the family.
    let members: [Person]
    /// A "use Famtas on another phone" code: signs in as this person, nothing new is joined.
    var isLink: Bool? = nil
}

/// An item that changed, or a marker that it was deleted.
enum Change<T: Decodable & Identifiable>: Decodable where T.ID == UUID {
    case upsert(T)
    case delete(UUID)

    private enum Keys: String, CodingKey { case id, deleted }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if try c.decodeIfPresent(Bool.self, forKey: .deleted) == true {
            self = .delete(try c.decode(UUID.self, forKey: .id))
        } else {
            self = .upsert(try T(from: decoder))
        }
    }
}

struct WireFamily: Decodable {
    let id: UUID
    let name: String
    let premium: PremiumStatus?
    let locationRemindersUsed: Int?
}

struct WireMember: Decodable, Identifiable {
    let id: UUID
    let name: String
    let role: Role
    let colorHex: UInt32
    let hasLogin: Bool
    let joined: Bool
    let devices: [Device]
    let invite: Invite?

    var member: Member {
        // The server never shares login ids; the app only needs to know there is one.
        Member(id: id, name: name, role: role, colorHex: colorHex,
               accountID: hasLogin ? "login" : nil, devices: devices, invite: invite, joined: joined)
    }
}

struct WireComment: Decodable {
    let id: UUID
    let taskID: UUID
    let deleted: Bool?
    let authorID: UUID?
    let text: String?
    let createdAt: Date?
    let reactions: [String: String]?

    /// Member id → emoji, skipping anything that isn't a member id.
    var reactionsByMember: [UUID: String]? {
        guard let reactions else { return nil }
        return Dictionary(reactions.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } },
                          uniquingKeysWith: { a, _ in a })
    }
}

/// `GET /sync` — everything that changed after the phone's cursor.
struct SyncResponse: Decodable {
    let cursor: String
    let family: WireFamily?
    let members: [Change<WireMember>]
    let tasks: [Change<FamilyTask>]
    let comments: [WireComment]
    let places: [Change<Place>]
    let times: [Change<TimeShortcut>]
    let templates: [Change<TaskTemplate>]
    let placeRequests: [Change<PlaceRequest>]
    let premiumRequests: [Change<PremiumRequest>]

    /// Applies the changes to the phone's copy. A full sync (`since` 0) replaces everything.
    func apply(to family: inout Family, tasks: inout [FamilyTask], full: Bool) {
        if full {
            family.members = []
            family.places = []
            family.times = []
            family.templates = []
            family.placeRequests = []
            family.premiumRequests = []
        }
        if let f = self.family {
            family.id = f.id
            family.name = f.name
            family.premium = f.premium
            family.locationRemindersUsed = f.locationRemindersUsed
        }
        merge(members.map(map(\.member)), into: &family.members)
        merge(places, into: &family.places)
        merge(times, into: &family.times)
        family.times.sort { ($0.hour, $0.minute) < ($1.hour, $1.minute) }
        merge(templates, into: &family.templates)
        var placeRequests = family.placeRequests ?? []
        merge(self.placeRequests, into: &placeRequests)
        family.placeRequests = placeRequests
        var premiumRequests = family.premiumRequests ?? []
        merge(self.premiumRequests, into: &premiumRequests)
        family.premiumRequests = premiumRequests

        // Tasks: the server doesn't send comments with a task, so keep the ones the phone has.
        var comments: [UUID: [TaskComment]] = [:]
        if !full { for task in tasks { comments[task.id] = task.comments } }
        if full { tasks = [] }
        for change in self.tasks {
            switch change {
            case .upsert(var task):
                task.comments = comments[task.id] ?? tasks.first { $0.id == task.id }?.comments
                if let i = tasks.firstIndex(where: { $0.id == task.id }) { tasks[i] = task } else { tasks.append(task) }
            case .delete(let id):
                tasks.removeAll { $0.id == id }
            }
        }
        for comment in self.comments {
            guard let i = tasks.firstIndex(where: { $0.id == comment.taskID }) else { continue }
            var list = tasks[i].allComments.filter { $0.id != comment.id }
            if comment.deleted != true, let author = comment.authorID, let text = comment.text {
                list.append(TaskComment(id: comment.id, authorID: author, text: text, createdAt: comment.createdAt ?? .now,
                                        reactions: comment.reactionsByMember))
                list.sort { $0.createdAt < $1.createdAt }
            }
            tasks[i].comments = list
        }
    }

    private func map<A, B>(_ transform: @escaping (A) -> B) -> (Change<A>) -> Change<B> {
        { change in
            switch change {
            case .upsert(let a): .upsert(transform(a))
            case .delete(let id): .delete(id)
            }
        }
    }
}

private func merge<T: Identifiable>(_ changes: [Change<T>], into list: inout [T]) where T.ID == UUID {
    for change in changes {
        switch change {
        case .upsert(let item):
            if let i = list.firstIndex(where: { $0.id == item.id }) { list[i] = item } else { list.append(item) }
        case .delete(let id):
            list.removeAll { $0.id == id }
        }
    }
}
