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
