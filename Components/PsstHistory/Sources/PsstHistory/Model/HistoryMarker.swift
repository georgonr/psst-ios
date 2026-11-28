// PSST (L2-E): the "history cleared" cutoff.
//
// Room account data (per user and room, synced to all the user's devices, NOT end-to-end encrypted — so it holds
// only a server timestamp and an event ID, never message content):
//   type `eu.macet.psst.history_cleared`
//   {"version": 1, "cleared_before_ts": <origin_server_ts in ms>, "cleared_before_event": "$…"}
// Everything up to and including that event (origin_server_ts <= cleared_before_ts) is hidden on every own device.
//
// The Rust SDK bindings expose neither reading nor observing custom room account data, so the apps also keep an
// index of all cleared rooms in global account data (readable at start for the room list previews):
//   type `eu.macet.psst.history_cleared_index`
//   {"version": 1, "rooms": {"!room:psst.pro": {"cleared_before_ts": …, "cleared_before_event": "$…"}}}
// The room account data stays the source of truth for a room; the index is only a hint for rooms not opened yet.
import Foundation

public struct HistoryClearedMarker: Equatable, Sendable, Codable {
    public static let eventType = "eu.macet.psst.history_cleared"
    public static let currentVersion = 1

    public var version: Int
    /// `origin_server_ts` (ms) of the newest event that is cleared (server clock, not the phone's).
    public var clearedBeforeTimestamp: UInt64
    /// The newest cleared event, if known.
    public var clearedBeforeEventID: String?

    public init(clearedBeforeTimestamp: UInt64, clearedBeforeEventID: String?, version: Int = HistoryClearedMarker.currentVersion) {
        self.version = version
        self.clearedBeforeTimestamp = clearedBeforeTimestamp
        self.clearedBeforeEventID = clearedBeforeEventID
    }

    enum CodingKeys: String, CodingKey {
        case version
        case clearedBeforeTimestamp = "cleared_before_ts"
        case clearedBeforeEventID = "cleared_before_event"
    }

    /// Lenient decoding: a missing version counts as 1, the timestamp may arrive as an integer, a float or a string.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decode(Int.self, forKey: .version)) ?? 1
        if let value = try? container.decode(UInt64.self, forKey: .clearedBeforeTimestamp) {
            clearedBeforeTimestamp = value
        } else if let value = try? container.decode(Double.self, forKey: .clearedBeforeTimestamp), value >= 0 {
            clearedBeforeTimestamp = UInt64(value)
        } else if let string = try? container.decode(String.self, forKey: .clearedBeforeTimestamp), let value = UInt64(string) {
            clearedBeforeTimestamp = value
        } else {
            throw DecodingError.dataCorruptedError(forKey: .clearedBeforeTimestamp, in: container, debugDescription: "missing cleared_before_ts")
        }
        let eventID = try? container.decode(String.self, forKey: .clearedBeforeEventID)
        clearedBeforeEventID = (eventID?.hasPrefix("$") ?? false) ? eventID : nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(clearedBeforeTimestamp, forKey: .clearedBeforeTimestamp)
        try container.encodeIfPresent(clearedBeforeEventID, forKey: .clearedBeforeEventID)
    }

    /// The account data content JSON.
    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self), let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }

    /// Parses an account data content; nil for empty `{}` (never cleared / unset) or anything invalid.
    public static func parse(_ json: String?) -> HistoryClearedMarker? {
        guard let data = json?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HistoryClearedMarker.self, from: data)
    }

    /// A cutoff only ever moves forward: the later of the two.
    public func merged(with other: HistoryClearedMarker?) -> HistoryClearedMarker {
        guard let other else { return self }
        return other.clearedBeforeTimestamp > clearedBeforeTimestamp ? other : self
    }

    /// Whether an event (origin_server_ts in ms, event ID if known) lies at or before the cutoff.
    public func hides(timestamp: UInt64, eventID: String?) -> Bool {
        if let eventID, eventID == clearedBeforeEventID { return true }
        return timestamp <= clearedBeforeTimestamp
    }

    public func hides(date: Date, eventID: String?) -> Bool {
        hides(timestamp: Self.milliseconds(date), eventID: eventID)
    }

    public static func milliseconds(_ date: Date) -> UInt64 {
        let value = date.timeIntervalSince1970 * 1000
        return value > 0 ? UInt64(value.rounded()) : 0
    }
}

/// Global account data index of all cleared rooms (see the file header).
public struct HistoryClearedIndex: Equatable, Sendable {
    public static let eventType = "eu.macet.psst.history_cleared_index"
    /// Account data content is limited to 64 KiB by the server: keep the newest entries only (~120 bytes each).
    public static let maximumRooms = 400

    public var rooms: [String: HistoryClearedMarker]

    public init(rooms: [String: HistoryClearedMarker] = [:]) {
        self.rooms = rooms
    }

    public static func parse(_ json: String?) -> HistoryClearedIndex {
        guard let data = json?.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rooms = object["rooms"] as? [String: Any] else {
            return HistoryClearedIndex()
        }
        var parsed: [String: HistoryClearedMarker] = [:]
        for (roomID, value) in rooms {
            guard roomID.hasPrefix("!"), let entry = value as? [String: Any],
                  let entryData = try? JSONSerialization.data(withJSONObject: entry),
                  let marker = try? JSONDecoder().decode(HistoryClearedMarker.self, from: entryData) else { continue }
            parsed[roomID] = marker
        }
        return HistoryClearedIndex(rooms: parsed)
    }

    public var json: String {
        let kept = rooms.sorted { $0.value.clearedBeforeTimestamp > $1.value.clearedBeforeTimestamp }.prefix(Self.maximumRooms)
        var rooms: [String: Any] = [:]
        for (roomID, marker) in kept {
            var entry: [String: Any] = ["version": marker.version, "cleared_before_ts": marker.clearedBeforeTimestamp]
            if let eventID = marker.clearedBeforeEventID { entry["cleared_before_event"] = eventID }
            rooms[roomID] = entry
        }
        let object: [String: Any] = ["version": 1, "rooms": rooms]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }

    /// Adds / advances a room's cutoff. Returns whether anything changed.
    @discardableResult
    public mutating func record(roomID: String, marker: HistoryClearedMarker) -> Bool {
        let merged = marker.merged(with: rooms[roomID])
        guard merged != rooms[roomID] else { return false }
        rooms[roomID] = merged
        return true
    }
}
