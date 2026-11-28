// PSST (L2-F): wire formats of the custom contact names.
//
// 1. Account data `eu.macet.psst.private_store` (NOT end-to-end encrypted, the server can read it) holds only where the
//    names are: {"version":1,"room_id":"!…:psst.pro","created_ts":<ms>}. No names, no user IDs.
// 2. The names live in a private room with the user as its only member, encrypted from creation (m.room.encryption in
//    the initial state). Each change sends the whole map as one Megolm-encrypted `m.room.message`:
//      {"msgtype":"m.notice",
//       "body":"psst lab: súkromné nastavenia (kontaktné mená) …",           ← neutral, never a name
//       "eu.macet.psst.nicknames":{"version":1,
//                                  "names":{"@u:psst.pro":{"name":"Janko","ts":<ms>},
//                                           "@v:psst.pro":{"ts":<ms>}},          ← restored original name (tombstone)
//                                  "updated_ts":<ms>}}
//    Other Matrix clients (production psst, Element X Android, web) see an encrypted room with readable notices.
//    A plain string value ("@u:psst.pro":"Janko") is accepted too and gets `updated_ts` as its time.
import Foundation

public enum PsstContactsEventType {
    /// Global account data: the private room's ID.
    public static let privateStore = "eu.macet.psst.private_store"
    /// The field in the encrypted m.room.message that carries the map.
    public static let nicknamesField = "eu.macet.psst.nicknames"
    public static let roomMessage = "m.room.message"
}

// MARK: - Account data pointer

public struct PsstPrivateStoreRecord: Equatable, Sendable {
    public static let currentVersion = 1

    public var roomID: String
    /// Creation time (ms) as written by the creating device; used only to settle a race between two devices.
    public var createdTimestamp: UInt64

    public init(roomID: String, createdTimestamp: UInt64) {
        self.roomID = roomID
        self.createdTimestamp = createdTimestamp
    }

    public static func decode(_ json: String?) -> PsstPrivateStoreRecord? {
        guard let object = PsstJSON.object(json),
              let roomID = object["room_id"] as? String, roomID.hasPrefix("!") else {
            return nil
        }
        return PsstPrivateStoreRecord(roomID: roomID, createdTimestamp: (object["created_ts"] as? NSNumber)?.uint64Value ?? 0)
    }

    /// The account data content: version, room ID and creation time — nothing else.
    public func encoded() -> String {
        PsstJSON.string(["version": Self.currentVersion, "room_id": roomID, "created_ts": createdTimestamp])
    }

    /// Two devices created a room at the same time: everyone keeps the oldest (then the smaller room ID).
    public static func winner(_ lhs: PsstPrivateStoreRecord, _ rhs: PsstPrivateStoreRecord) -> PsstPrivateStoreRecord {
        if lhs.createdTimestamp != rhs.createdTimestamp { return lhs.createdTimestamp < rhs.createdTimestamp ? lhs : rhs }
        return lhs.roomID <= rhs.roomID ? lhs : rhs
    }
}

// MARK: - The encrypted snapshot

public enum PsstNicknameCodec {
    public static let currentVersion = 1

    /// The neutral, readable body other clients show. Never contains a name.
    public static var noticeBody: String {
        contactsTr("contacts_store_notice_body")
    }

    /// The `m.room.message` content to send (encrypted by the room) for the given map.
    public static func messageContentJSON(_ map: PsstNicknameMap) -> String {
        PsstJSON.string(["msgtype": "m.notice",
                         "body": noticeBody,
                         PsstContactsEventType.nicknamesField: payload(map)])
    }

    static func payload(_ map: PsstNicknameMap) -> [String: Any] {
        var names: [String: Any] = [:]
        for (userID, entry) in map.entries {
            var value: [String: Any] = ["ts": entry.timestamp]
            if let name = entry.name { value["name"] = name }
            names[userID] = value
        }
        return ["version": currentVersion, "names": names, "updated_ts": map.updatedTimestamp]
    }

    /// The map in an event's `content` JSON, or in a whole event JSON (`{"type":…,"sender":…,"content":{…}}`, as the
    /// timeline's original JSON). When `ownUserID` is given and the event names a sender, it must be that user:
    /// only the user's own devices write the private room.
    public static func decode(_ json: String?, ownUserID: String? = nil) -> PsstNicknameMap? {
        guard var object = PsstJSON.object(json) else { return nil }
        if let content = object["content"] as? [String: Any] {
            if let ownUserID, let sender = object["sender"] as? String, sender != ownUserID { return nil }
            if let type = object["type"] as? String, type != PsstContactsEventType.roomMessage { return nil }
            object = content
        }
        guard let payload = object[PsstContactsEventType.nicknamesField] as? [String: Any],
              let names = payload["names"] as? [String: Any] else {
            return nil
        }
        let updated = (payload["updated_ts"] as? NSNumber)?.uint64Value ?? 0
        var entries: [String: PsstNicknameEntry] = [:]
        for (userID, value) in names {
            if let name = value as? String {
                entries[userID] = PsstNicknameEntry(name: PsstNicknameValidation.normalized(name), timestamp: updated)
            } else if let value = value as? [String: Any] {
                let timestamp = (value["ts"] as? NSNumber)?.uint64Value ?? updated
                entries[userID] = PsstNicknameEntry(name: (value["name"] as? String).flatMap(PsstNicknameValidation.normalized),
                                                    timestamp: timestamp)
            }
        }
        return PsstNicknameMap(entries: entries)
    }
}

// MARK: - Local copy (this device only, never sent anywhere)

public struct PsstNicknameLocalCopy: Equatable, Sendable {
    public var map: PsstNicknameMap
    /// Local edits not yet confirmed in the private room.
    public var needsPublish: Bool
    /// The last known private room (for hiding it from the room list before the account data synced).
    public var roomID: String?

    public init(map: PsstNicknameMap = .empty, needsPublish: Bool = false, roomID: String? = nil) {
        self.map = map
        self.needsPublish = needsPublish
        self.roomID = roomID
    }

    public func encoded() -> Data {
        var object: [String: Any] = ["version": 1, "map": PsstNicknameCodec.payload(map), "needs_publish": needsPublish]
        if let roomID { object["room_id"] = roomID }
        return Data(PsstJSON.string(object).utf8)
    }

    public static func decode(_ data: Data?) -> PsstNicknameLocalCopy? {
        guard let data, let object = PsstJSON.object(String(data: data, encoding: .utf8)),
              let payload = object["map"] as? [String: Any] else {
            return nil
        }
        let map = PsstNicknameCodec.decode(PsstJSON.string([PsstContactsEventType.nicknamesField: payload])) ?? .empty
        return PsstNicknameLocalCopy(map: map,
                                     needsPublish: (object["needs_publish"] as? Bool) ?? false,
                                     roomID: object["room_id"] as? String)
    }
}

// MARK: - JSON helpers

enum PsstJSON {
    static func object(_ json: String?) -> [String: Any]? {
        guard let data = json?.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func string(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }
}
