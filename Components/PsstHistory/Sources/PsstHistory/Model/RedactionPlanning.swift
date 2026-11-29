// PSST (L2-E): "clear for everyone" — who may redact what, and which events get redacted.
//
// Permissions follow the Matrix power level rules (m.room.power_levels): sending a redaction needs
// `events["m.room.redaction"]` (else `events_default`); redacting someone else's event additionally needs `redact`
// (default 50). Missing keys use the spec defaults. The app takes the decision from the Rust SDK
// (`canOwnUserRedactOwn` / `canOwnUserRedactOther`, which also knows room v12 creators) and only falls back to
// `RedactionPermissions(powerLevelsContent:…)` when the SDK has no power levels.
import Foundation

public struct RedactionPermissions: Equatable, Sendable {
    public var canRedactOwn: Bool
    public var canRedactOthers: Bool
    /// Shown in the confirmation dialog ("your level 0, deleting others needs 50").
    public var ownLevel: Int
    public var redactLevel: Int

    public init(canRedactOwn: Bool, canRedactOthers: Bool, ownLevel: Int, redactLevel: Int) {
        self.canRedactOwn = canRedactOwn
        self.canRedactOthers = canRedactOthers
        self.ownLevel = ownLevel
        self.redactLevel = redactLevel
    }

    /// From an `m.room.power_levels` content (nil = the room has no power levels event: the creator has 100,
    /// everybody else `users_default` 0, and all actions need 0 except the defaults below).
    public init(powerLevelsContent content: [String: Any]?, ownUserID: String, creatorIDs: Set<String> = []) {
        func int(_ value: Any?) -> Int? {
            if let number = value as? NSNumber { return number.intValue }
            if let string = value as? String { return Int(string) }
            return nil
        }
        let isCreator = creatorIDs.contains(ownUserID)
        guard let content else {
            // No power levels event: room creator 100, others 0; redact defaults to 50, events to 0.
            let own = isCreator ? 100 : 0
            self.init(canRedactOwn: true, canRedactOthers: own >= 50, ownLevel: own, redactLevel: 50)
            return
        }
        let users = (content["users"] as? [String: Any]) ?? [:]
        let events = (content["events"] as? [String: Any]) ?? [:]
        let usersDefault = int(content["users_default"]) ?? 0
        let eventsDefault = int(content["events_default"]) ?? 0
        let redact = int(content["redact"]) ?? 50
        let redactionEvent = int(events["m.room.redaction"]) ?? eventsDefault
        // Room v12 (MSC4289) creators are above every level and are not listed in `users`.
        let own = isCreator ? Int.max : (int(users[ownUserID]) ?? usersDefault)
        self.init(canRedactOwn: own >= redactionEvent,
                  canRedactOthers: own >= redactionEvent && own >= redact,
                  ownLevel: own,
                  redactLevel: redact)
    }
}

/// An event as seen in `/messages` (only the envelope: sender, type, timestamp — encrypted content is not needed).
public struct HistoryEventSummary: Equatable, Sendable {
    public var eventID: String
    public var sender: String
    public var type: String
    public var isState: Bool
    /// Already redacted (`unsigned.redacted_because`, or an empty content).
    public var isRedacted: Bool
    public var timestamp: UInt64

    public init(eventID: String, sender: String, type: String, isState: Bool, isRedacted: Bool, timestamp: UInt64) {
        self.eventID = eventID
        self.sender = sender
        self.type = type
        self.isState = isState
        self.isRedacted = isRedacted
        self.timestamp = timestamp
    }

    /// Parses one event of a `/messages` chunk.
    public init?(json event: [String: Any]) {
        guard let eventID = event["event_id"] as? String, let sender = event["sender"] as? String,
              let type = event["type"] as? String else { return nil }
        let unsigned = (event["unsigned"] as? [String: Any]) ?? [:]
        let content = (event["content"] as? [String: Any]) ?? [:]
        let timestamp = (event["origin_server_ts"] as? NSNumber)?.uint64Value ?? 0
        self.init(eventID: eventID, sender: sender, type: type, isState: event["state_key"] != nil,
                  isRedacted: unsigned["redacted_because"] != nil || content.isEmpty, timestamp: timestamp)
    }
}

/// What "clear for everyone" will do in this room (shown truthfully in the confirmation dialog).
public struct RedactionScope: Equatable, Sendable {
    public enum Others: Equatable, Sendable {
        /// Not a 1:1 chat: only own messages are deleted for everyone (others keep theirs).
        case notOneToOne
        /// 1:1 chat and the power levels allow it: the other person's messages are deleted too.
        case included
        /// 1:1 chat but my power level is too low: only my messages.
        case notPermitted(ownLevel: Int, requiredLevel: Int)
    }

    public var ownMessages: Bool
    public var others: Others

    public var includesOthers: Bool {
        if case .included = others { return true }
        return false
    }

    public static func resolve(permissions: RedactionPermissions, isOneToOne: Bool) -> RedactionScope {
        let others: Others = if !isOneToOne {
            .notOneToOne
        } else if permissions.canRedactOthers {
            .included
        } else {
            .notPermitted(ownLevel: permissions.ownLevel, requiredLevel: permissions.redactLevel)
        }
        return RedactionScope(ownMessages: permissions.canRedactOwn, others: others)
    }
}

public enum RedactionPlanner {
    /// Default batch size: redactions are sent one after another inside a batch, with a pause between batches.
    public static let batchSize = 20

    /// Event types never redacted: redactions themselves and state events (membership, encryption, power levels —
    /// redacting them would break the room).
    static let skippedTypes: Set<String> = ["m.room.redaction"]

    /// Whether an event is to be redacted.
    public static func shouldRedact(_ event: HistoryEventSummary, ownUserID: String, scope: RedactionScope, cutoff: UInt64) -> Bool {
        guard !event.isState, !event.isRedacted, !skippedTypes.contains(event.type), event.timestamp <= cutoff else { return false }
        if event.sender == ownUserID { return scope.ownMessages }
        return scope.includesOthers
    }

    /// The event IDs to redact, in the order given (newest first from a backwards pagination), without duplicates.
    public static func plan(_ events: [HistoryEventSummary], ownUserID: String, scope: RedactionScope, cutoff: UInt64) -> [String] {
        var seen = Set<String>()
        return events.compactMap { event in
            guard shouldRedact(event, ownUserID: ownUserID, scope: scope, cutoff: cutoff), seen.insert(event.eventID).inserted else { return nil }
            return event.eventID
        }
    }

    public static func batches(_ eventIDs: [String], size: Int = batchSize) -> [[String]] {
        guard size > 0 else { return [eventIDs] }
        return stride(from: 0, to: eventIDs.count, by: size).map { Array(eventIDs[$0..<min($0 + size, eventIDs.count)]) }
    }
}
