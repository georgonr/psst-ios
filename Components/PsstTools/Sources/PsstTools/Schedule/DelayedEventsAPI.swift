// PSST (L2-D): MSC4140 delayed events (Synapse: `org.matrix.msc4140` in /versions unstable_features).
//
//   PUT  /_matrix/client/v3/rooms/{roomId}/send/{type}/{txnId}?org.matrix.msc4140.delay=<ms>  → {"delay_id": "…"}
//   GET  /_matrix/client/unstable/org.matrix.msc4140/delayed_events                          → {"delayed_events": […]}
//   POST /_matrix/client/unstable/org.matrix.msc4140/delayed_events/{delay_id}  {"action": "cancel"|"send"|"restart"}
//
// Used ONLY for unencrypted rooms: the server sees the content of a delayed event (it would see it anyway in an
// unencrypted room), and an end-to-end encrypted event can't be prepared now and sent later through the Rust SDK.
import Foundation

public enum DelayedEventAction: String, Sendable {
    case cancel
    case send
    case restart
}

public struct DelayedEventInfo: Equatable, Sendable {
    public var delayID: String
    public var roomID: String?
    public var type: String?
    /// The delay in ms as given at scheduling time.
    public var delay: Int64?
    /// When the delay started counting (ms since 1970).
    public var runningSince: Int64?

    /// The planned send date, when the server tells enough.
    public var dueDate: Date? {
        guard let delay, let runningSince else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(runningSince + delay) / 1000)
    }
}

public enum DelayedEventsAPI {
    public static let unstableFeature = "org.matrix.msc4140"
    public static let delayQueryParameter = "org.matrix.msc4140.delay"
    /// The longest delay psst lab asks for (the psst server allows `max_event_delay_duration` = 366 days).
    public static let maximumDelay: TimeInterval = 365 * 86_400
    /// How many future occurrences of a repeating message are kept on the server.
    public static let repeatsAhead = 10

    public enum ParseError: Error {
        case invalidJSON
        case missingDelayID
    }

    /// Whether `GET /_matrix/client/versions` advertises MSC4140.
    public static func supportsDelayedEvents(versionsJSON data: Data) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let features = object["unstable_features"] as? [String: Any] else { return false }
        return (features[unstableFeature] as? Bool) ?? ((features[unstableFeature] as? NSNumber)?.boolValue ?? false)
    }

    public static func versionsRequest(session: PsstServerSession) -> URLRequest? {
        guard let url = URLPath.url(session.homeserverURL, path: "/_matrix/client/versions") else { return nil }
        return authorized(URLRequest(url: url), session)
    }

    /// The text message content sent as a delayed event.
    public static func textContent(body: String) -> [String: Any] {
        ["msgtype": "m.text", "body": body]
    }

    public static func sendRequest(session: PsstServerSession, roomID: String, transactionID: String,
                                   eventType: String = "m.room.message", content: [String: Any], delayMilliseconds: Int64) -> URLRequest? {
        let path = "/_matrix/client/v3/rooms/\(URLPath.segment(roomID))/send/\(URLPath.segment(eventType))/\(URLPath.segment(transactionID))"
        guard delayMilliseconds > 0,
              let url = URLPath.url(session.homeserverURL, path: path,
                                    query: [URLQueryItem(name: delayQueryParameter, value: String(delayMilliseconds))]),
              let body = try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys]) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return authorized(request, session)
    }

    public static func parseDelayID(_ data: Data) throws -> String {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ParseError.invalidJSON }
        guard let delayID = object["delay_id"] as? String, !delayID.isEmpty else { throw ParseError.missingDelayID }
        return delayID
    }

    public static func listRequest(session: PsstServerSession, from: String? = nil) -> URLRequest? {
        let query = from.map { [URLQueryItem(name: "from", value: $0)] } ?? []
        guard let url = URLPath.url(session.homeserverURL, path: "/_matrix/client/unstable/org.matrix.msc4140/delayed_events", query: query) else { return nil }
        return authorized(URLRequest(url: url), session)
    }

    /// Parses the list. Accepts the original MSC shape (`delayed_events`) and the later one (`scheduled`).
    public static func parseList(_ data: Data) throws -> (events: [DelayedEventInfo], nextBatch: String?) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ParseError.invalidJSON }
        let raw = (object["delayed_events"] as? [[String: Any]]) ?? (object["scheduled"] as? [[String: Any]]) ?? []
        let events = raw.compactMap { entry -> DelayedEventInfo? in
            guard let delayID = entry["delay_id"] as? String else { return nil }
            return DelayedEventInfo(delayID: delayID,
                                    roomID: entry["room_id"] as? String,
                                    type: entry["type"] as? String,
                                    delay: (entry["delay"] as? NSNumber)?.int64Value,
                                    runningSince: (entry["running_since"] as? NSNumber)?.int64Value)
        }
        return (events, object["next_batch"] as? String)
    }

    public static func updateRequest(session: PsstServerSession, delayID: String, action: DelayedEventAction) -> URLRequest? {
        let path = "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/\(URLPath.segment(delayID))"
        guard let url = URLPath.url(session.homeserverURL, path: path),
              let body = try? JSONSerialization.data(withJSONObject: ["action": action.rawValue]) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return authorized(request, session)
    }

    private static func authorized(_ request: URLRequest, _ session: PsstServerSession) -> URLRequest {
        var request = request
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }
}

public enum DelayedEventsError: Error, Equatable {
    case noSession
    case invalidRequest
    case server(MatrixErrorBody)
    case invalidResponse
    case transport
}

/// Calls the MSC4140 endpoints with a session provider (the access token can change after a refresh).
public struct DelayedEventsClient: Sendable {
    public var session: @Sendable () -> PsstServerSession?
    public var transport: HTTPTransport

    public init(session: @escaping @Sendable () -> PsstServerSession?, transport: HTTPTransport = URLSessionTransport()) {
        self.session = session
        self.transport = transport
    }

    public func isSupported() async -> Bool {
        guard let session = session(), let request = DelayedEventsAPI.versionsRequest(session: session),
              let (data, status) = try? await transport.send(request), status == 200 else { return false }
        return DelayedEventsAPI.supportsDelayedEvents(versionsJSON: data)
    }

    public func send(roomID: String, body: String, delay: TimeInterval) async -> Result<String, DelayedEventsError> {
        guard let session = session() else { return .failure(.noSession) }
        guard let request = DelayedEventsAPI.sendRequest(session: session, roomID: roomID, transactionID: "psst-sched-" + UUID().uuidString,
                                                         content: DelayedEventsAPI.textContent(body: body),
                                                         delayMilliseconds: Int64((delay * 1000).rounded())) else {
            return .failure(.invalidRequest)
        }
        return await perform(request) { try DelayedEventsAPI.parseDelayID($0) }
    }

    public func list() async -> Result<[DelayedEventInfo], DelayedEventsError> {
        var all: [DelayedEventInfo] = []
        var from: String?
        for _ in 0..<20 { // pages
            guard let session = session() else { return .failure(.noSession) }
            guard let request = DelayedEventsAPI.listRequest(session: session, from: from) else { return .failure(.invalidRequest) }
            switch await perform(request, parse: { try DelayedEventsAPI.parseList($0) }) {
            case .success(let page):
                all += page.events
                guard let next = page.nextBatch, next != from else { return .success(all) }
                from = next
            case .failure(let error):
                return .failure(error)
            }
        }
        return .success(all)
    }

    public func update(delayID: String, action: DelayedEventAction) async -> Result<Void, DelayedEventsError> {
        guard let session = session() else { return .failure(.noSession) }
        guard let request = DelayedEventsAPI.updateRequest(session: session, delayID: delayID, action: action) else { return .failure(.invalidRequest) }
        return await perform(request) { _ in () }
    }

    private func perform<T>(_ request: URLRequest, parse: (Data) throws -> T) async -> Result<T, DelayedEventsError> {
        do {
            let (data, status) = try await transport.send(request)
            guard (200..<300).contains(status) else { return .failure(.server(MatrixErrorBody(status: status, data: data))) }
            do { return .success(try parse(data)) } catch { return .failure(.invalidResponse) }
        } catch {
            return .failure(.transport)
        }
    }
}
