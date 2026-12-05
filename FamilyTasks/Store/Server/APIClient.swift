import Foundation
import OSLog
import UIKit

let apiLog = Logger(subsystem: "com.ahmed.rajib.familytasks", category: "api")

/// Where the Famtas API lives. Famtas's own server — never SafeguardNote's.
enum APIConfig {
    /// Release builds and real phones use the public server. Debug builds on the simulator use the Mac's local server
    /// (`npm run dev` in backend/). Debug builds can be pointed elsewhere with the launch argument
    /// `-apiURL http://192.168.1.20:4100` (e.g. a real phone on the same Wi-Fi). Release builds always use the live server.
    static var baseURL: URL {
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: "apiURL"), let url = URL(string: override) {
            return url
        }
        #endif
        #if DEBUG && targetEnvironment(simulator)
        // The Mac's local server; a real iPhone can't reach "localhost" on the Mac.
        return URL(string: "http://localhost:4100")!
        #else
        return URL(string: "https://kinflo.duckdns.org")!
        #endif
    }
}

/// An error from the server (`{ "error": { "code", "message" } }`) or the network.
struct APIError: LocalizedError {
    /// 0 when the server couldn't be reached.
    let status: Int
    let code: String
    let message: String

    var errorDescription: String? { message }

    /// Worth trying again later: no connection, server trouble, or too many requests.
    var isTemporary: Bool { status == 0 || status == 429 || status >= 500 }
    /// A parent signed this phone out, the person was removed, or the login ran out.
    var isSignedOut: Bool { status == 401 }

    static let offline = APIError(status: 0, code: "OFFLINE",
                                  message: "Can't reach Famtas. Check your internet connection and try again.")
}

/// Talks to the Famtas API. Keeps the short-lived access token in memory and the refresh token
/// in the Keychain, and renews the access token by itself when it runs out.
final class APIClient {
    static let shared = APIClient()

    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    /// One refresh at a time: requests that need a new token wait for the same one.
    private var refreshing: Task<Void, Error>?
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    var hasSession: Bool { Keychain.read(Self.refreshKey) != nil }

    // MARK: - Session

    func store(_ result: SessionResult) {
        accessToken = result.accessToken
        // Renew a little early so a request never goes out with a token about to expire.
        accessExpiry = Date().addingTimeInterval(TimeInterval(max(result.expiresIn - 60, 30)))
        Keychain.write(result.refreshToken, for: Self.refreshKey)
    }

    func clear() {
        accessToken = nil
        accessExpiry = .distantPast
        refreshing?.cancel()
        refreshing = nil
        Keychain.delete(Self.refreshKey)
    }

    /// Forgets the login, unless someone signed in again meanwhile (a different refresh token).
    func clearIfStill(_ refreshToken: String?) {
        guard Keychain.read(Self.refreshKey) == refreshToken else { return }
        clear()
    }

    private static let refreshKey = "kinflo.refreshToken"

    // MARK: - Requests

    /// Sends a request and decodes the reply.
    func send<T: Decodable>(_ method: String, _ path: String, body: AnyEncodable? = nil,
                            auth: Bool = true, as type: T.Type = T.self) async throws -> T {
        let data = try await raw(method, path, body: body, auth: auth)
        do {
            return try JSON.decoder.decode(T.self, from: data)
        } catch {
            apiLog.error("Couldn't read \(path, privacy: .public): \(String(describing: error), privacy: .public)")
            throw APIError(status: 0, code: "BAD_REPLY", message: "Famtas sent something unexpected. Please update the app.")
        }
    }

    /// Sends a request when the reply doesn't matter (204 No Content and friends).
    func call(_ method: String, _ path: String, body: AnyEncodable? = nil, auth: Bool = true) async throws {
        _ = try await raw(method, path, body: body, auth: auth)
    }

    private func raw(_ method: String, _ path: String, body: AnyEncodable?, auth: Bool,
                     isRetry: Bool = false) async throws -> Data {
        // The path may carry a query ("/sync?since=12"): keep the "?" as a query, not part of the path.
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        var components = URLComponents(url: APIConfig.baseURL.appending(path: "v1" + parts[0]), resolvingAgainstBaseURL: false)!
        if parts.count > 1 { components.percentEncodedQuery = parts[1] }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSON.encoder.encode(body)
        }
        if auth {
            if let token = try await validAccessToken() {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            } else if !path.hasPrefix("/invites/") {
                throw APIError(status: 401, code: "SIGNED_OUT", message: "Please sign in again.")
            }
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            apiLog.error("\(method, privacy: .public) \(path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            throw APIError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return data }

        let reply = try? JSON.decoder.decode(ErrorReply.self, from: data)
        apiLog.error("\(method, privacy: .public) \(path, privacy: .public) → \(status): \(String(decoding: data.prefix(300), as: UTF8.self), privacy: .public)")
        let error = APIError(status: status, code: reply?.error.code ?? "HTTP_\(status)",
                             message: reply?.error.message ?? "Something went wrong (\(status)). Please try again.")
        // The access token ran out early (clock change, server restart): renew once and retry.
        if status == 401, auth, !isRetry, error.code == "TOKEN_EXPIRED" || error.code == "UNAUTHORIZED" {
            accessExpiry = .distantPast
            return try await raw(method, path, body: body, auth: auth, isRetry: true)
        }
        throw error
    }

    private struct ErrorReply: Decodable {
        struct Body: Decodable { let code: String; let message: String }
        let error: Body
    }

    /// The access token, renewed with the refresh token when needed. Nil when signed out.
    private func validAccessToken() async throws -> String? {
        if let accessToken, accessExpiry > Date() { return accessToken }
        guard let refreshToken = Keychain.read(Self.refreshKey) else { return nil }
        if let refreshing {
            try await refreshing.value
            return accessToken
        }
        let task = Task { [weak self] in
            guard let self else { return }
            let result: SessionResult = try await self.send("POST", "/auth/refresh",
                                                             body: AnyEncodable(["refreshToken": refreshToken]), auth: false)
            self.store(result)
        }
        refreshing = task
        defer { refreshing = nil }
        try await task.value
        return accessToken
    }
}

/// Lets a request body mix strings, numbers, models and nulls.
struct AnyEncodable: Encodable {
    private let encodeValue: (Encoder) throws -> Void

    init<T: Encodable>(_ value: T) {
        encodeValue = { try value.encode(to: $0) }
    }

    func encode(to encoder: Encoder) throws { try encodeValue(encoder) }

    /// JSON null.
    static let null = AnyEncodable(Optional<String>.none)
}

enum JSON {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractional.string(from: date))
        }
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = fractional.date(from: text) ?? plain.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
        }
        return decoder
    }()

    /// "2026-12-01T09:30:00.000Z", as the server writes dates.
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plain = ISO8601DateFormatter()
}

/// This phone, as the server knows it. The id stays the same until the app is deleted.
struct DeviceInfo: Encodable {
    let id: UUID
    let name: String
    let platform = "ios"

    init(id: UUID) {
        self.id = id
        name = UIDevice.current.name
    }
}
