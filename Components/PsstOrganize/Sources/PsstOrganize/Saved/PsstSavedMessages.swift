// PSST (L2-B): saved messages (Uložené) — the account data record, the "two devices created one" resolution and the
// contents copied into the room.
//
// Account data `eu.macet.psst.saved_messages` = {"version":1, "room_id":"!…", "created_ts": <ms>} (room ID only).
// The room itself is a normal private room with the user as its only member, end-to-end encrypted from creation
// (m.room.encryption in the initial state), so other Matrix clients simply show an encrypted room "Uložené / Saved".
//
// Race: two devices without the record may both create a room before either sees the other's account data. Every
// device applies the same rule — the record with the OLDEST `created_ts` wins, ties by the smaller room ID — and
// rewrites the account data when its own record is the winner. So all devices converge on the same room. The losing
// room is not left or deleted automatically (something may already have been saved there); it simply stops being
// pinned and the user may leave it.
import Foundation

public struct PsstSavedMessagesRecord: Equatable, Sendable {
    public static let currentVersion = 1

    public var roomID: String
    /// Creation time (ms since 1970) as written by the creating device.
    public var createdTimestamp: UInt64
    public var version: Int

    public init(roomID: String, createdTimestamp: UInt64, version: Int = PsstSavedMessagesRecord.currentVersion) {
        self.roomID = roomID
        self.createdTimestamp = createdTimestamp
        self.version = version
    }

    public static func decode(_ json: String?) -> PsstSavedMessagesRecord? {
        guard let data = json?.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let roomID = object["room_id"] as? String, roomID.hasPrefix("!") else {
            return nil
        }
        let created = (object["created_ts"] as? NSNumber)?.uint64Value ?? 0
        let version = (object["version"] as? NSNumber)?.intValue ?? 1
        return PsstSavedMessagesRecord(roomID: roomID, createdTimestamp: created, version: version)
    }

    public func encoded() -> String {
        let object: [String: Any] = ["version": max(version, Self.currentVersion), "room_id": roomID, "created_ts": createdTimestamp]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    /// The record all devices agree on: oldest creation wins, then the smaller room ID. A record without a timestamp
    /// (0, e.g. written by hand or another client) counts as the oldest — it was there first.
    public static func winner(_ lhs: PsstSavedMessagesRecord, _ rhs: PsstSavedMessagesRecord) -> PsstSavedMessagesRecord {
        if lhs.createdTimestamp != rhs.createdTimestamp {
            return lhs.createdTimestamp < rhs.createdTimestamp ? lhs : rhs
        }
        return lhs.roomID <= rhs.roomID ? lhs : rhs
    }
}

/// What to do after reading the server's record, given the room this device created (if any).
public enum PsstSavedMessagesResolution: Equatable, Sendable {
    /// Use this room; the account data is already right.
    case use(PsstSavedMessagesRecord)
    /// Use this room and write it to the account data.
    case useAndWrite(PsstSavedMessagesRecord)
    /// Nothing known yet: a room has to be created (only on an explicit user action).
    case create

    public static func resolve(server: PsstSavedMessagesRecord?, createdHere: PsstSavedMessagesRecord?) -> Self {
        switch (server, createdHere) {
        case (nil, nil):
            return .create
        case (let server?, nil):
            return .use(server)
        case (nil, let local?):
            return .useAndWrite(local)
        case (let server?, let local?):
            if server.roomID == local.roomID { return .use(server) }
            let winner = PsstSavedMessagesRecord.winner(server, local)
            return winner == server ? .use(server) : .useAndWrite(local)
        }
    }

    public var record: PsstSavedMessagesRecord? {
        switch self {
        case .use(let record), .useAndWrite(let record): record
        case .create: nil
        }
    }
}

// MARK: - Copied contents

/// Where a saved message came from. Goes into the (end-to-end encrypted) saved message itself.
public struct PsstSavedMessageSource: Equatable, Sendable {
    public var roomID: String
    public var roomName: String
    public var eventID: String?
    public var senderID: String
    public var senderName: String
    public var date: Date

    public init(roomID: String, roomName: String, eventID: String?, senderID: String, senderName: String, date: Date) {
        self.roomID = roomID
        self.roomName = roomName
        self.eventID = eventID
        self.senderID = senderID
        self.senderName = senderName
        self.date = date
    }

    /// "Sender · Room · 28. 11. 2026 15:47" — the date in the device's locale.
    public func attribution(locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let sender = senderName.isEmpty ? senderID : senderName
        return PsstOrganizeL10n.tr("org_saved_attribution", sender, roomName, formatter.string(from: date))
    }

    /// Extra key in the saved event content (inside the encrypted payload).
    var metadata: [String: Any] {
        var meta: [String: Any] = ["room_id": roomID, "sender": senderID,
                                   "origin_server_ts": UInt64(max(0, date.timeIntervalSince1970 * 1000))]
        if let eventID { meta["event_id"] = eventID }
        return meta
    }
}

public enum PsstSavedMessageContent {
    /// Key added to everything psst puts into the saved room.
    public static let sourceKey = "eu.macet.psst.saved_from"

    /// A text message saved as a quote: `m.text` with a plain-text fallback body (readable in every client) and an
    /// HTML blockquote, followed by the attribution line.
    public static func quote(text: String, source: PsstSavedMessageSource,
                             locale: Locale = .current, timeZone: TimeZone = .current) -> [String: Any] {
        let attribution = source.attribution(locale: locale, timeZone: timeZone)
        let lines = text.components(separatedBy: "\n")
        let quotedBody = lines.map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n")
        let html = "<blockquote>" + lines.map(escapeHTML).joined(separator: "<br>") + "</blockquote>"
            + "<p>— " + escapeHTML(attribution) + "</p>"
        return ["msgtype": "m.text",
                "body": quotedBody + "\n\n— " + attribution,
                "format": "org.matrix.custom.html",
                "formatted_body": html,
                sourceKey: source.metadata]
    }

    /// The notice sent right after a re-sent media message, saying where it came from.
    public static func mediaAttribution(source: PsstSavedMessageSource,
                                        locale: Locale = .current, timeZone: TimeZone = .current) -> [String: Any] {
        let line = "↑ " + source.attribution(locale: locale, timeZone: timeZone)
        return ["msgtype": "m.notice", "body": line, sourceKey: source.metadata]
    }

    public static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }

    static func escapeHTML(_ string: String) -> String {
        string.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
