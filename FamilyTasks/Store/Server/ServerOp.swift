import Foundation

/// One change the phone made, waiting to be sent to the server. Changes show on the phone
/// straight away and are sent in order; they're saved to disk so nothing is lost offline.
enum ServerOp: Codable {
    case createTask(FamilyTask)
    case updateTask(FamilyTask)
    case complete(task: UUID, nextID: UUID?)
    case reopen(task: UUID)
    case accept(task: UUID)
    case decline(task: UUID, reason: String?)
    case reassign(task: UUID, member: UUID)
    case checklist(task: UUID, item: UUID, isDone: Bool)
    case deleteTask(UUID)
    case addComment(task: UUID, comment: UUID, text: String)
    case deleteComment(task: UUID, comment: UUID)
    /// `nil` takes my reaction away.
    case react(task: UUID, comment: UUID, emoji: String?)

    case updateMember(UUID, name: String, colorHex: UInt32)
    case setRole(UUID, role: Role)
    case signOutMember(UUID)
    case removeMember(UUID)

    case savePlace(Place)
    case deletePlace(UUID)
    case saveTime(TimeShortcut)
    case deleteTime(UUID)
    case saveTemplate(TaskTemplate)
    case deleteTemplate(UUID)

    case requestPlace(PlaceRequest)
    case approvePlace(UUID, place: Place?)
    case declinePlace(UUID)
    case dismissPlace(UUID)

    case verifyPurchase(productID: String, transactionID: String)
    case askPremium(id: UUID, feature: PremiumFeature)
    case dismissPremiumRequest(UUID)

    /// Method, path and body for the API.
    var request: (method: String, path: String, body: AnyEncodable?) {
        typealias E = AnyEncodable
        switch self {
        case .createTask(let task): return ("POST", "/tasks", Self.body(task))
        case .updateTask(let task): return ("PUT", "/tasks/\(task.id)", Self.body(task))
        case .complete(let id, let nextID):
            return ("POST", "/tasks/\(id)/complete", Self.body(nextID.map { ["nextId": E($0)] } ?? [:]))
        case .reopen(let id): return ("POST", "/tasks/\(id)/reopen", nil)
        case .accept(let id): return ("POST", "/tasks/\(id)/accept", nil)
        case .decline(let id, let reason): return ("POST", "/tasks/\(id)/decline", Self.body(reason.map { ["reason": E($0)] } ?? [:]))
        case .reassign(let id, let member): return ("POST", "/tasks/\(id)/reassign", Self.body(["memberId": E(member)]))
        case .checklist(let id, let item, let isDone): return ("PUT", "/tasks/\(id)/checklist/\(item)", Self.body(["isDone": E(isDone)]))
        case .deleteTask(let id): return ("DELETE", "/tasks/\(id)", nil)
        case .addComment(let task, let id, let text): return ("POST", "/tasks/\(task)/comments", Self.body(["id": E(id), "text": E(text)]))
        case .deleteComment(let task, let id): return ("DELETE", "/tasks/\(task)/comments/\(id)", nil)
        case .react(let task, let id, let emoji):
            if let emoji { return ("PUT", "/tasks/\(task)/comments/\(id)/reaction", Self.body(["emoji": E(emoji)])) }
            return ("DELETE", "/tasks/\(task)/comments/\(id)/reaction", nil)

        case .updateMember(let id, let name, let colorHex): return ("PATCH", "/members/\(id)", Self.body(["name": E(name), "colorHex": E(colorHex)]))
        case .setRole(let id, let role): return ("PUT", "/members/\(id)/role", Self.body(["role": E(role)]))
        case .signOutMember(let id): return ("POST", "/members/\(id)/sign-out", nil)
        case .removeMember(let id): return ("DELETE", "/members/\(id)", nil)

        case .savePlace(let place): return ("PUT", "/places/\(place.id)", Self.body(place))
        case .deletePlace(let id): return ("DELETE", "/places/\(id)", nil)
        case .saveTime(let time): return ("PUT", "/times/\(time.id)", Self.body(time))
        case .deleteTime(let id): return ("DELETE", "/times/\(id)", nil)
        case .saveTemplate(let template): return ("PUT", "/templates/\(template.id)", Self.body(template))
        case .deleteTemplate(let id): return ("DELETE", "/templates/\(id)", nil)

        case .requestPlace(let r):
            var body: [String: E] = ["id": E(r.id), "place": E(r.place), "hint": E(r.hint)]
            body["forTaskTitle"] = r.forTaskTitle.map { E($0) } ?? .null
            return ("POST", "/place-requests", Self.body(body))
        case .approvePlace(let id, let place):
            return ("POST", "/place-requests/\(id)/approve", Self.body(place.map { ["place": E($0)] } ?? [:]))
        case .declinePlace(let id): return ("POST", "/place-requests/\(id)/decline", nil)
        case .dismissPlace(let id): return ("POST", "/place-requests/\(id)/dismiss", nil)

        case .verifyPurchase(let productID, let transactionID):
            return ("POST", "/premium/verify", Self.body(["platform": E("ios"), "productId": E(productID), "purchaseToken": E(transactionID)]))
        case .askPremium(let id, let feature): return ("POST", "/premium/requests", Self.body(["id": E(id), "feature": E(feature)]))
        case .dismissPremiumRequest(let id): return ("DELETE", "/premium/requests/\(id)", nil)
        }
    }

    private static func body<T: Encodable>(_ value: T) -> AnyEncodable { AnyEncodable(value) }
    private static func body(_ fields: [String: AnyEncodable]) -> AnyEncodable { AnyEncodable(fields) }
}

extension ServerOp {
    /// "Check this App Store purchase": safe to drop on failure, it's re-sent on the next launch.
    var isVerifyPurchase: Bool {
        if case .verifyPurchase = self { return true }
        return false
    }
}
