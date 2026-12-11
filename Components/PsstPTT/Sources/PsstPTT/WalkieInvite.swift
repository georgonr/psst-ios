// PSST (R-2701-IOS2): „X ťa volá na vysielačku“. When somebody takes the floor, the server sends the members of the
// walkie-talkie who haven't joined it on an iPhone a normal alert push through their iOS pusher; besides Sygnal's keys
// its userInfo carries `"psst_ptt_invite": {"room_id": <PTT room>, "sender": <user ID>}`. The NSE turns it into the
// notification (category `PSST_WALKIE_INVITE`, action „Pripojiť“); the app connects the walkie-talkie on the action or
// a tap. The NSE has the same constants in NotificationConstants (it doesn't link this package).
import Foundation

public struct PsstWalkieInvite: Equatable, Sendable {
    public static let userInfoKey = "psst_ptt_invite"
    public static let categoryIdentifier = "PSST_WALKIE_INVITE"
    public static let joinActionIdentifier = "PSST_WALKIE_JOIN"

    public var pttRoomID: String
    public var senderID: String?

    public init(pttRoomID: String, senderID: String?) {
        self.pttRoomID = pttRoomID
        self.senderID = senderID
    }

    /// `nil` when the userInfo has no (valid) invite.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let invite = userInfo[Self.userInfoKey] as? [AnyHashable: Any],
              let roomID = invite["room_id"] as? String, roomID.hasPrefix("!") else {
            return nil
        }
        let sender = (invite["sender"] as? String).flatMap { $0.hasPrefix("@") ? $0 : nil }
        self.init(pttRoomID: roomID, senderID: sender)
    }

    /// `@jana:psst.pro` → `jana`.
    public static func localpart(of userID: String) -> String {
        let withoutSigil = userID.hasPrefix("@") ? String(userID.dropFirst()) : userID
        let localpart = withoutSigil.split(separator: ":", maxSplits: 1).first.map(String.init) ?? withoutSigil
        return localpart.isEmpty ? userID : localpart
    }

    /// The first non-empty name, else the sender's localpart.
    public static func senderName(candidates: [String?], senderID: String?) -> String? {
        for candidate in candidates {
            if let name = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
        }
        return senderID.map(localpart(of:))
    }
}
