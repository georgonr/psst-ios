// PSST (L2-A): event types, content keys and JSON helpers shared by channels and topics.
//
// Everything is standard Matrix: rooms, m.room.message (m.text) with readable `body`, m.thread relations, m.replace
// edits, m.reaction annotations. psst only adds:
//   state   eu.macet.psst.channel             (channel room)     {"version":1,"discussion_room":"!d…","via":["psst.pro"]}
//   state   eu.macet.psst.channel_discussion  (discussion room)  {"version":1,"channel_room":"!c…","via":["psst.pro"]}
//   content eu.macet.psst.channel_post        (anchor message in the discussion room) {"room_id":"!c…","event_id":"$p…"}
//   state   eu.macet.psst.topics              (group)            {"enabled":true,"closed":["$root…"]}
//   content eu.macet.psst.topic               (topic root message and its m.replace edits) {"title":"…","closed":false}
// State events are not encrypted, so they carry only flags and IDs — never titles or texts.
import Foundation

public enum PsstRoomsEventType {
    public static let roomMessage = "m.room.message"
    public static let reaction = "m.reaction"

    public static let channel = "eu.macet.psst.channel"
    public static let channelDiscussion = "eu.macet.psst.channel_discussion"
    public static let channelPostKey = "eu.macet.psst.channel_post"

    public static let topics = "eu.macet.psst.topics"
    public static let topicKey = "eu.macet.psst.topic"
}

public enum PsstJSON {
    public static func object(_ json: String?) -> [String: Any]? {
        guard let data = json?.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Compact JSON with sorted keys (stable output, easy to test).
    public static func string(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    /// The `content` of a full event JSON (as found in the timeline debug info), or the object itself when it already
    /// is a content (no `content` key but a `msgtype`/`body`).
    public static func content(ofEvent json: String?) -> [String: Any]? {
        guard let event = object(json) else { return nil }
        if let content = event["content"] as? [String: Any] { return content }
        return event
    }

    static func bool(_ value: Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }
}

/// Text helpers for the readable fallback bodies.
public enum PsstRoomsText {
    /// The first `limit` characters of a single-line version of `text`, with an ellipsis when cut.
    public static func excerpt(_ text: String, limit: Int = 120) -> String {
        let singleLine = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard singleLine.count > limit else { return singleLine }
        return String(singleLine.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The server part of a Matrix user ID (`@alice:psst.pro` → `psst.pro`).
    public static func serverName(ofUserID userID: String) -> String? {
        guard let colon = userID.firstIndex(of: ":") else { return nil }
        let server = userID[userID.index(after: colon)...]
        return server.isEmpty ? nil : String(server)
    }
}
