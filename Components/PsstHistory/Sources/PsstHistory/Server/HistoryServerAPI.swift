// PSST (L2-E): the client-server API calls for clearing history. The Rust SDK bindings (26.11.05) have no custom
// room account data (get/set/observe) and no per-room cache clearing, so the marker goes through
// `PUT /user/{userId}/rooms/{roomId}/account_data/{type}` with the session's access token (like PsstStateFetcher).
// Redactions use `PUT /rooms/{roomId}/redact/{eventId}/{txnId}`; the event list comes from `GET /messages` (only the
// envelopes are needed — sender, type, timestamp — the encrypted content is never decrypted for this).
import Foundation

/// A Matrix session as needed for direct client-server API calls.
public struct HistoryServerSession: Sendable, Equatable {
    public var homeserverURL: URL
    public var accessToken: String
    public var userID: String

    public init(homeserverURL: URL, accessToken: String, userID: String) {
        self.homeserverURL = homeserverURL
        self.accessToken = accessToken
        self.userID = userID
    }
}

public protocol HistoryHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct HistoryURLSessionTransport: HistoryHTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

public enum HistoryServerError: Error, Equatable, Sendable {
    case noSession
    case http(status: Int, errcode: String?)
    /// M_LIMIT_EXCEEDED; wait this long (ms) before retrying.
    case rateLimited(retryAfterMilliseconds: UInt64)
    case invalidResponse
}

public struct HistoryMessagesPage: Equatable, Sendable {
    public var events: [HistoryEventSummary]
    /// Token for the next (older) page, nil at the start of the room.
    public var end: String?

    public init(events: [HistoryEventSummary], end: String?) {
        self.events = events
        self.end = end
    }
}

public enum HistoryRedactOutcome: Equatable, Sendable {
    case redacted
    /// 404 / already gone.
    case notFound
    /// 403: not allowed (power levels changed, or not the sender).
    case forbidden
}

/// What the clear needs from the server (the real one below, mocks in tests and the gallery).
public protocol HistoryServer: Sendable {
    func latestEvent(roomID: String) async throws -> HistoryEventSummary?
    func roomMarker(roomID: String) async throws -> HistoryClearedMarker?
    func setRoomMarker(roomID: String, marker: HistoryClearedMarker) async throws
    func index() async throws -> HistoryClearedIndex
    func setIndex(_ index: HistoryClearedIndex) async throws
    func messages(roomID: String, from: String?, limit: Int) async throws -> HistoryMessagesPage
    func redact(roomID: String, eventID: String, transactionID: String, reason: String?) async throws -> HistoryRedactOutcome
}

public struct MatrixHistoryServer: HistoryServer {
    private let session: @Sendable () -> HistoryServerSession?
    private let transport: HistoryHTTPTransport

    public init(session: @escaping @Sendable () -> HistoryServerSession?, transport: HistoryHTTPTransport = HistoryURLSessionTransport()) {
        self.session = session
        self.transport = transport
    }

    // MARK: Paths

    static func segment(_ value: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func url(_ base: URL, path: String, query: [(String, String)] = []) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let prefix = components.percentEncodedPath.hasSuffix("/") ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = prefix + path
        if !query.isEmpty {
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            components.percentEncodedQuery = query.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: unreserved) ?? $0.1)" }
                .joined(separator: "&")
        }
        return components.url
    }

    static func roomAccountDataPath(userID: String, roomID: String, type: String) -> String {
        "/_matrix/client/v3/user/\(segment(userID))/rooms/\(segment(roomID))/account_data/\(segment(type))"
    }

    static func accountDataPath(userID: String, type: String) -> String {
        "/_matrix/client/v3/user/\(segment(userID))/account_data/\(segment(type))"
    }

    // MARK: Requests

    private func request(_ method: String, path: String, query: [(String, String)] = [], body: Data? = nil) async throws -> (Data, Int) {
        guard let session = session(), let url = Self.url(session.homeserverURL, path: path, query: query) else {
            throw HistoryServerError.noSession
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, status) = try await transport.send(request)
        if status == 429 {
            throw HistoryServerError.rateLimited(retryAfterMilliseconds: Self.retryAfter(data))
        }
        return (data, status)
    }

    static func retryAfter(_ data: Data) -> UInt64 {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let value = (object?["retry_after_ms"] as? NSNumber)?.uint64Value ?? 0
        return value > 0 ? value : 5000
    }

    static func errcode(_ data: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["errcode"] as? String
    }

    private var userID: String {
        get throws {
            guard let session = session() else { throw HistoryServerError.noSession }
            return session.userID
        }
    }

    public func latestEvent(roomID: String) async throws -> HistoryEventSummary? {
        try await messages(roomID: roomID, from: nil, limit: 1).events.first
    }

    public func roomMarker(roomID: String) async throws -> HistoryClearedMarker? {
        let (data, status) = try await request("GET", path: Self.roomAccountDataPath(userID: userID, roomID: roomID, type: HistoryClearedMarker.eventType))
        switch status {
        case 200: return HistoryClearedMarker.parse(String(data: data, encoding: .utf8))
        case 404: return nil
        default: throw HistoryServerError.http(status: status, errcode: Self.errcode(data))
        }
    }

    public func setRoomMarker(roomID: String, marker: HistoryClearedMarker) async throws {
        let (data, status) = try await request("PUT", path: Self.roomAccountDataPath(userID: userID, roomID: roomID, type: HistoryClearedMarker.eventType),
                                               body: Data(marker.json.utf8))
        guard status == 200 else { throw HistoryServerError.http(status: status, errcode: Self.errcode(data)) }
    }

    public func index() async throws -> HistoryClearedIndex {
        let (data, status) = try await request("GET", path: Self.accountDataPath(userID: userID, type: HistoryClearedIndex.eventType))
        switch status {
        case 200: return HistoryClearedIndex.parse(String(data: data, encoding: .utf8))
        case 404: return HistoryClearedIndex()
        default: throw HistoryServerError.http(status: status, errcode: Self.errcode(data))
        }
    }

    public func setIndex(_ index: HistoryClearedIndex) async throws {
        let (data, status) = try await request("PUT", path: Self.accountDataPath(userID: userID, type: HistoryClearedIndex.eventType),
                                               body: Data(index.json.utf8))
        guard status == 200 else { throw HistoryServerError.http(status: status, errcode: Self.errcode(data)) }
    }

    public func messages(roomID: String, from: String?, limit: Int) async throws -> HistoryMessagesPage {
        var query: [(String, String)] = [("dir", "b"), ("limit", String(limit))]
        if let from { query.append(("from", from)) }
        let (data, status) = try await request("GET", path: "/_matrix/client/v3/rooms/\(Self.segment(roomID))/messages", query: query)
        guard status == 200 else { throw HistoryServerError.http(status: status, errcode: Self.errcode(data)) }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw HistoryServerError.invalidResponse }
        let chunk = (object["chunk"] as? [[String: Any]]) ?? []
        let end = object["end"] as? String
        return HistoryMessagesPage(events: chunk.compactMap(HistoryEventSummary.init(json:)), end: chunk.isEmpty ? nil : end)
    }

    public func redact(roomID: String, eventID: String, transactionID: String, reason: String?) async throws -> HistoryRedactOutcome {
        var body: [String: Any] = [:]
        if let reason { body["reason"] = reason }
        let (data, status) = try await request("PUT",
                                               path: "/_matrix/client/v3/rooms/\(Self.segment(roomID))/redact/\(Self.segment(eventID))/\(Self.segment(transactionID))",
                                               body: try JSONSerialization.data(withJSONObject: body))
        switch status {
        case 200: return .redacted
        case 404: return .notFound
        case 403: return .forbidden
        default: throw HistoryServerError.http(status: status, errcode: Self.errcode(data))
        }
    }
}
