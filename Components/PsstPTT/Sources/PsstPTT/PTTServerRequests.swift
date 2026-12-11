// PSST (R-2701 F): the HTTP requests of the walkie-talkie: the PTT room creation (custom create type and initial state,
// which the SDK's createRoom cannot send), the silent room push rule, and the psst-wake endpoints
// (`/_psst/ptt/wake`, `/register`, `/unregister` on the homeserver host, chat.psst.pro).
import Foundation
import PsstRooms

public struct PsstPTTServerSession: Sendable {
    public var homeserverURL: URL
    public var accessToken: String

    public init(homeserverURL: URL, accessToken: String) {
        self.homeserverURL = homeserverURL
        self.accessToken = accessToken
    }
}

public enum PsstPTTServerRequests {
    public static func createRoom(_ session: PsstPTTServerSession, parentRoomID: String) -> URLRequest? {
        request(session, method: "POST", path: "/_matrix/client/v3/createRoom",
                body: PsstPTTSpecs.createRoomJSON(parentRoomID: parentRoomID))
    }

    public static func silencePushRule(_ session: PsstPTTServerSession, roomID: String) -> URLRequest? {
        request(session, method: "PUT", path: "/_matrix/client/v3/pushrules/global/room/\(pathSegment(roomID))",
                body: PsstPTTSpecs.silentPushRuleJSON)
    }

    /// Right after a take: the server wakes the iOS devices registered for the room. Fire and forget.
    public static func wake(_ session: PsstPTTServerSession, roomID: String) -> URLRequest? {
        request(session, method: "POST", path: "/_psst/ptt/wake", body: PsstJSON.string(["room_id": roomID]), timeout: 10)
    }

    public static func register(_ session: PsstPTTServerSession, roomID: String, token: Data, deviceID: String) -> URLRequest? {
        request(session, method: "POST", path: "/_psst/ptt/register",
                body: PsstJSON.string(["room_id": roomID, "token": PsstPTTSpecs.hexToken(token), "device_id": deviceID]))
    }

    public static func unregister(_ session: PsstPTTServerSession, roomID: String, deviceID: String) -> URLRequest? {
        request(session, method: "POST", path: "/_psst/ptt/unregister",
                body: PsstJSON.string(["room_id": roomID, "device_id": deviceID]))
    }

    // MARK: PSST (R-2701-IOS2): who has the walkie-talkie joined

    /// `POST /_psst/ptt/members` `{"room_id": <PTT room>}` → `{"connected": [user IDs with a registered push-to-talk
    /// token]}` (403 not a member, 404 not a walkie-talkie room).
    public static func members(_ session: PsstPTTServerSession, roomID: String) -> URLRequest? {
        request(session, method: "POST", path: "/_psst/ptt/members", body: PsstJSON.string(["room_id": roomID]), timeout: 10)
    }

    /// The `connected` user IDs of a members response (`nil` when it isn't one).
    public static func connectedUserIDs(ofMembersResponse data: Data) -> [String]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let connected = object["connected"] as? [Any] else {
            return nil
        }
        return connected.compactMap { $0 as? String }.filter { $0.hasPrefix("@") }
    }

    // MARK: PSST (R-2701-UX A0.3): walkie-talkie rooms

    /// `POST /createRoom` with a body of ``PsstWalkieCreateRequest/createRoomJSON`` (custom initial state the SDK can't send).
    public static func createRoom(_ session: PsstPTTServerSession, bodyJSON: String) -> URLRequest? {
        request(session, method: "POST", path: "/_matrix/client/v3/createRoom", body: bodyJSON)
    }

    /// `GET /user/<me>/account_data/<type>` (`m.direct`).
    public static func accountData(_ session: PsstPTTServerSession, userID: String, type: String) -> URLRequest? {
        var request = request(session, method: "GET", path: "/_matrix/client/v3/user/\(pathSegment(userID))/account_data/\(pathSegment(type))", body: "")
        request?.httpBody = nil
        return request
    }

    /// `PUT /user/<me>/account_data/<type>`.
    public static func setAccountData(_ session: PsstPTTServerSession, userID: String, type: String, contentJSON: String) -> URLRequest? {
        request(session, method: "PUT", path: "/_matrix/client/v3/user/\(pathSegment(userID))/account_data/\(pathSegment(type))", body: contentJSON)
    }

    // MARK: PSST (R-2701-IOS B): the floor without megolm, the own devices

    /// `PUT /rooms/<room>/send/<type>/<txn>` — a timeline event sent as is. In an encrypted room this is the only way
    /// to send an event unencrypted (the SDK encrypts everything it sends there), so the device verification check
    /// that blocks encrypted sends doesn't apply.
    public static func sendEvent(_ session: PsstPTTServerSession, roomID: String, eventType: String, transactionID: String,
                                 contentJSON: String) -> URLRequest? {
        request(session, method: "PUT",
                path: "/_matrix/client/v3/rooms/\(pathSegment(roomID))/send/\(pathSegment(eventType))/\(pathSegment(transactionID))",
                body: contentJSON, timeout: 15)
    }

    /// How long a 429 asks to wait (`retry_after_ms`, else the `Retry-After` header in seconds, else 1 s), capped.
    public static func retryAfter(data: Data, retryAfterHeader: String?, cap: TimeInterval = 3) -> TimeInterval {
        if let milliseconds = (((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["retry_after_ms"] as? NSNumber)?.doubleValue {
            return min(cap, max(0, milliseconds / 1000))
        }
        if let header = retryAfterHeader, let seconds = Double(header.trimmingCharacters(in: .whitespaces)) {
            return min(cap, max(0, seconds))
        }
        return min(cap, 1)
    }

    /// `GET /devices` — the account's devices (ID, name, last seen).
    public static func devices(_ session: PsstPTTServerSession) -> URLRequest? {
        var request = request(session, method: "GET", path: "/_matrix/client/v3/devices", body: "")
        request?.httpBody = nil
        return request
    }

    /// `POST /keys/query` for all devices of `userID` (which ones the self-signing key signed).
    public static func keysQuery(_ session: PsstPTTServerSession, userID: String) -> URLRequest? {
        request(session, method: "POST", path: "/_matrix/client/v3/keys/query", body: PsstPTTOwnDevices.keysQueryBody(userID: userID))
    }

    /// The `room_id` of a createRoom response.
    public static func roomID(ofCreateRoomResponse data: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["room_id"] as? String
    }

    // MARK: Private

    static func pathSegment(_ value: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func request(_ session: PsstPTTServerSession, method: String, path: String, body: String,
                        timeout: TimeInterval = 30) -> URLRequest? {
        guard var components = URLComponents(url: session.homeserverURL, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.percentEncodedPath.hasSuffix("/") ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = basePath + path
        components.query = nil
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        return request
    }
}
