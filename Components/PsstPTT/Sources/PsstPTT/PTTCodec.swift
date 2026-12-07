// PSST (R-2701 F): Vysielačka — wire format (byte-compatible with Android and web: compact JSON, sorted keys).
//
//   parent room   state eu.macet.psst.ptt, state key ""   {"enabled":true,"room_id":"!ptt:psst.pro","version":1}
//                                                          {"enabled":false,"version":1}
//   PTT room      create type eu.macet.psst.ptt; state eu.macet.psst.ptt_room {"parent":"!p:psst.pro","version":1}
//   floor         timeline event eu.macet.psst.ptt_floor (encrypted like any message)
//                 {"action":"take","seq":7,"version":1} / {"action":"release","seq":7,"version":1}
import CryptoKit
import Foundation
import PsstRooms

public enum PsstPTTEventType {
    /// State of the group / channel (the parent): is there a walkie-talkie, and which room carries it.
    public static let parent = "eu.macet.psst.ptt"
    /// `m.room.create` `type` of the PTT room; 27.01 hides such rooms everywhere.
    public static let roomCreateType = "eu.macet.psst.ptt"
    /// State of the PTT room pointing back to its parent.
    public static let room = "eu.macet.psst.ptt_room"
    /// Floor control timeline events.
    public static let floor = "eu.macet.psst.ptt_floor"
}

public enum PsstPTTCodec {
    public static let version = 1
}

// MARK: - Parent state

public struct PsstPTTParentState: Equatable, Sendable {
    public var isEnabled: Bool
    public var roomID: String?
    public var version: Int

    public init(isEnabled: Bool, roomID: String?, version: Int = PsstPTTCodec.version) {
        self.isEnabled = isEnabled
        self.roomID = roomID
        self.version = version
    }

    public static func on(roomID: String) -> PsstPTTParentState {
        PsstPTTParentState(isEnabled: true, roomID: roomID)
    }

    public static let off = PsstPTTParentState(isEnabled: false, roomID: nil)

    /// `nil` for an empty / foreign content. Unknown keys and newer versions are tolerated.
    public init?(json: String?) {
        guard let object = PsstJSON.object(json), let enabled = object["enabled"] as? Bool else { return nil }
        let roomID = (object["room_id"] as? String).flatMap { $0.hasPrefix("!") ? $0 : nil }
        self.init(isEnabled: enabled, roomID: roomID, version: (object["version"] as? Int) ?? PsstPTTCodec.version)
    }

    /// The walkie-talkie room when the walkie-talkie is on.
    public var activeRoomID: String? {
        isEnabled ? roomID : nil
    }

    public var object: [String: Any] {
        var object: [String: Any] = ["enabled": isEnabled, "version": version]
        // The "off" content carries no room ID (spec F).
        if isEnabled, let roomID { object["room_id"] = roomID }
        return object
    }

    public var json: String {
        PsstJSON.string(object)
    }
}

// MARK: - PTT room state

public struct PsstPTTRoomState: Equatable, Sendable {
    public var parentRoomID: String
    public var version: Int

    public init(parentRoomID: String, version: Int = PsstPTTCodec.version) {
        self.parentRoomID = parentRoomID
        self.version = version
    }

    public init?(json: String?) {
        guard let object = PsstJSON.object(json), let parent = object["parent"] as? String, !parent.isEmpty else { return nil }
        self.init(parentRoomID: parent, version: (object["version"] as? Int) ?? PsstPTTCodec.version)
    }

    public var object: [String: Any] {
        ["parent": parentRoomID, "version": version]
    }

    public var json: String {
        PsstJSON.string(object)
    }
}

// MARK: - Floor events

public struct PsstPTTFloorEvent: Equatable, Sendable {
    public enum Action: String, Sendable {
        case take
        case release
    }

    public var action: Action
    public var seq: Int
    public var version: Int

    public init(action: Action, seq: Int, version: Int = PsstPTTCodec.version) {
        self.action = action
        self.seq = seq
        self.version = version
    }

    public static func take(_ seq: Int) -> PsstPTTFloorEvent {
        PsstPTTFloorEvent(action: .take, seq: seq)
    }

    public static func release(_ seq: Int) -> PsstPTTFloorEvent {
        PsstPTTFloorEvent(action: .release, seq: seq)
    }

    public init?(json: String?) {
        guard let object = PsstJSON.object(json),
              let action = (object["action"] as? String).flatMap(Action.init(rawValue:)),
              let seq = object["seq"] as? Int else {
            return nil
        }
        self.init(action: action, seq: seq, version: (object["version"] as? Int) ?? PsstPTTCodec.version)
    }

    public var json: String {
        PsstJSON.string(["action": action.rawValue, "seq": seq, "version": version])
    }
}

// MARK: - The PTT room

public enum PsstPTTSpecs {
    /// The name of every PTT room (never shown: the room is hidden, but other clients may list it).
    public static let roomName = "Vysielačka"

    /// The body of `POST /_matrix/client/v3/createRoom` for the PTT room of `parentRoomID` (spec F). No `users` in the
    /// power levels: room version 12 rejects the creator there, and the server gives the creator 100 anyway.
    public static func createRoomBody(parentRoomID: String) -> [String: Any] {
        [
            "creation_content": ["type": PsstPTTEventType.roomCreateType],
            "name": roomName,
            "preset": "private_chat",
            "visibility": "private",
            "initial_state": [
                ["type": "m.room.join_rules", "state_key": "",
                 "content": ["allow": [["room_id": parentRoomID, "type": "m.room_membership"]], "join_rule": "restricted"]],
                ["type": "m.room.history_visibility", "state_key": "", "content": ["history_visibility": "joined"]],
                ["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]],
                ["type": PsstPTTEventType.room, "state_key": "", "content": PsstPTTRoomState(parentRoomID: parentRoomID).object]
            ],
            "power_level_content_override": [
                "events_default": 0,
                "state_default": 50,
                "invite": 50,
                "events": ["org.matrix.msc3401.call.member": 0, "m.call.member": 0]
            ]
        ]
    }

    public static func createRoomJSON(parentRoomID: String) -> String {
        PsstJSON.string(createRoomBody(parentRoomID: parentRoomID))
    }

    /// Whether an `m.room.create` content (JSON) is the one of a PTT room.
    public static func isPTTRoomCreateContent(_ json: String?) -> Bool {
        (PsstJSON.object(json)?["type"] as? String) == PsstPTTEventType.roomCreateType
    }

    /// Room push rule that keeps every event of the PTT room silent (`PUT …/pushrules/global/room/<ptt>`).
    public static let silentPushRuleJSON = #"{"actions":[]}"#

    /// The server part of a Matrix ID or room ID, for `via`.
    public static func serverName(of id: String) -> String? {
        guard let colon = id.firstIndex(of: ":") else { return nil }
        let server = id[id.index(after: colon)...]
        return server.isEmpty ? nil : String(server)
    }

    // MARK: Apple PushToTalk channel

    /// RFC 4122 URL namespace, the namespace of every channel UUID (spec F).
    public static let channelNamespace = UUID(uuidString: "6ba7b811-9dad-11d1-80b4-00c04fd430c8")!

    /// The PushToTalk channel UUID of a PTT room: UUIDv5(namespace, room ID).
    public static func channelUUID(roomID: String) -> UUID {
        uuidV5(namespace: channelNamespace, name: roomID)
    }

    static func uuidV5(namespace: UUID, name: String) -> UUID {
        var data = withUnsafeBytes(of: namespace.uuid) { Data($0) }
        data.append(Data(name.utf8))
        var bytes = Array(Insecure.SHA1.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// The ephemeral APNs token as lowercase hex, as `/_psst/ptt/register` expects it.
    public static func hexToken(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - The wake push

/// What the psst-wake server puts into a `pushtotalk` push: the PTT room and who took the floor.
public struct PsstPTTPushPayload: Equatable, Sendable {
    public var roomID: String?
    public var senderID: String?

    public init(roomID: String?, senderID: String?) {
        self.roomID = roomID
        self.senderID = senderID
    }

    public init(_ payload: [String: Any]) {
        self.init(roomID: payload["room_id"] as? String, senderID: payload["sender"] as? String)
    }
}
