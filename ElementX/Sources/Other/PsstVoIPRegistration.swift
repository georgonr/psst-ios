//
// PSST (R-2701-IOS2 A, DECISIONS D151): calls ring through PushKit.
//
// The NSE cannot hand a call to CallKit (`reportNewIncomingVoIPPushPayload` needs the notification filtering
// entitlement, which the App Store profile does not have), so the psst server sends a real VoIP push when someone
// starts a one-to-one call. For that it needs this device's PushKit VoIP token: registered at every launch and for
// every signed-in account (POST /_psst/voip/register {"token": hex}, the device comes from the access token), and
// unregistered when iOS invalidates it. The server payload is {"psst_voip": {...}} and is turned into the app's own
// `VoIPPushPayload` here, so ElementCallManager reports every push to CallKit at once, exactly as before.
//

import Foundation

nonisolated enum PsstVoIPRegistration {
    private static let tokenKey = "psst.voip.token"
    private static let retryDelays: [Double] = [2, 5, 10, 30]

    /// The current PushKit VoIP token (hex), if iOS has given one.
    static var tokenHex: String? {
        UserDefaults.standard.string(forKey: tokenKey)
    }

    /// From `pushRegistry(_:didUpdate:for:)`: stores the token and registers it for the given accounts.
    static func tokenUpdated(_ token: Data, userIDs: [String]) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(hex, forKey: tokenKey)
        for userID in userIDs {
            register(userID: userID)
        }
    }

    /// From `pushRegistry(_:didInvalidatePushTokenFor:)`.
    static func tokenInvalidated(userIDs: [String]) {
        UserDefaults.standard.removeObject(forKey: tokenKey)
        for userID in userIDs {
            send(action: "unregister", userID: userID, token: nil, attempt: 0)
        }
    }

    /// Idempotent on the server, so it simply runs whenever an account's call service appears (every launch), which
    /// also covers a new build, a reinstall and a restored server.
    static func register(userID: String) {
        guard let hex = tokenHex else { return }
        send(action: "register", userID: userID, token: hex, attempt: 0)
    }

    /// The server's VoIP push as the app's own payload; nil when the push is not psst's.
    static func payload(from dictionary: [AnyHashable: Any]) -> VoIPPushPayload? {
        guard let ring = dictionary["psst_voip"] as? [String: Any],
              let roomID = ring["room_id"] as? String,
              let receiverID = ring["receiver"] as? String else {
            return nil
        }
        let callID = (ring["call_id"] as? String) ?? "psst-voip-\(roomID)"
        let expiresMs = (ring["expires_ms"] as? NSNumber)?.doubleValue ?? (Date().timeIntervalSince1970 * 1000 + 45000)
        let name = (ring["caller_name"] as? String) ?? (ring["sender"] as? String)
        return VoIPPushPayload(roomID: roomID,
                               roomDisplayName: name,
                               rtcNotificationID: callID,
                               receiverID: receiverID,
                               expirationDate: Date(timeIntervalSince1970: expiresMs / 1000),
                               isVoiceCall: (ring["intent"] as? String) == "audio")
    }

    // MARK: - Private

    private static func send(action: String, userID: String, token: String?, attempt: Int) {
        guard let session = PsstStateFetcher.shared.session(userID: userID),
              var components = URLComponents(string: session.homeserverURL) else {
            // Launched by a push before the account's session is restored: try again a little later.
            if attempt < retryDelays.count {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + retryDelays[attempt]) {
                    send(action: action, userID: userID, token: token, attempt: attempt + 1)
                }
            }
            return
        }
        let basePath = components.percentEncodedPath.hasSuffix("/") ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = basePath + "/_psst/voip/" + action
        components.query = nil
        guard let url = components.url else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = [String: String]()
        if let token {
            body["token"] = token
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: request) { _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let error {
                MXLog.info("PSST VoIP: \(action) failed: \(error.localizedDescription)")
            } else if status != 204 {
                MXLog.info("PSST VoIP: \(action) answered HTTP \(status)")
            }
            if error != nil || status >= 500 || status == 0, attempt < retryDelays.count {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + retryDelays[attempt]) {
                    send(action: action, userID: userID, token: token, attempt: attempt + 1)
                }
            }
        }.resume()
    }
}
