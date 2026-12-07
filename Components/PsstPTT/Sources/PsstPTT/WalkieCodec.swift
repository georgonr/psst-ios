// PSST (R-2701-UX): the walkie-talkie as its own feature — wire format of the rooms created from the „Vysielačka“ tab
// (spec R-2701-UX A0, byte-compatible with Android and web: compact JSON, sorted keys).
//
//   walkie room   state eu.macet.psst.walkie, state key ""   {"kind":"direct|group|community","version":1}
//                 set in createRoom's initial_state; it only says "created as a walkie-talkie" (26.12 shows an
//                 ordinary encrypted chat). The walkie-talkie itself is the R-2701 F parent state eu.macet.psst.ptt.
//
// createRoom bodies (A0.3):
//   direct     {"initial_state":[encryption, marker direct],"invite":["@other"],"is_direct":true,
//               "preset":"trusted_private_chat","visibility":"private"}
//   group      {"initial_state":[encryption, marker group],"invite":[…],"name":"…","preset":"private_chat",
//               "visibility":"private"}
//   community  {"initial_state":[encryption, marker community, join_rules restricted to the space,
//               m.space.parent (state key = space)],"name":"…","visibility":"private"}
//              then m.space.child in the space (state key = new room) {"via":["psst.pro"]}
import Foundation
import PsstRooms

public extension PsstPTTEventType {
    /// The marker of a room created from the walkie-talkie screen.
    static let walkie = "eu.macet.psst.walkie"
}

public enum PsstWalkieKind: String, Sendable, CaseIterable {
    case direct
    case group
    case community
}

/// `eu.macet.psst.walkie` content.
public struct PsstWalkieMarker: Equatable, Sendable {
    public var kind: PsstWalkieKind
    public var version: Int

    public init(kind: PsstWalkieKind, version: Int = PsstPTTCodec.version) {
        self.kind = kind
        self.version = version
    }

    /// `nil` for an empty / foreign content or an unknown kind. Unknown keys and newer versions are tolerated.
    public init?(json: String?) {
        guard let object = PsstJSON.object(json),
              let kind = (object["kind"] as? String).flatMap(PsstWalkieKind.init(rawValue:)) else {
            return nil
        }
        self.init(kind: kind, version: (object["version"] as? Int) ?? PsstPTTCodec.version)
    }

    public var object: [String: Any] {
        ["kind": kind.rawValue, "version": version]
    }

    public var json: String {
        PsstJSON.string(object)
    }
}

public enum PsstWalkieSpecs {
    public static var encryptionState: [String: Any] { [
        "type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]
    ] }

    static func markerState(_ kind: PsstWalkieKind) -> [String: Any] {
        ["type": PsstPTTEventType.walkie, "state_key": "", "content": PsstWalkieMarker(kind: kind).object]
    }

    /// 1:1 walkie-talkie with `otherUserID`.
    public static func directBody(otherUserID: String) -> [String: Any] {
        [
            "preset": "trusted_private_chat",
            "is_direct": true,
            "invite": [otherUserID],
            "visibility": "private",
            "initial_state": [encryptionState, markerState(.direct)]
        ]
    }

    /// A room with several people (the name is required in the UI).
    public static func groupBody(name: String, invite: [String]) -> [String: Any] {
        [
            "preset": "private_chat",
            "name": name,
            "invite": invite,
            "visibility": "private",
            "initial_state": [encryptionState, markerState(.group)]
        ]
    }

    /// A new room for the whole community: restricted to the members of `spaceID`, with the space as canonical parent.
    public static func communityBody(name: String, spaceID: String, via: [String]) -> [String: Any] {
        [
            "name": name,
            "visibility": "private",
            "initial_state": [
                encryptionState,
                markerState(.community),
                ["type": "m.room.join_rules", "state_key": "",
                 "content": ["allow": [["room_id": spaceID, "type": "m.room_membership"]], "join_rule": "restricted"]],
                ["type": "m.space.parent", "state_key": spaceID, "content": ["canonical": true, "via": via]]
            ]
        ]
    }

    /// The `m.space.child` content (state key = the new room) sent in the space after the community room exists.
    public static func spaceChildJSON(via: [String]) -> String {
        PsstJSON.string(["via": via])
    }

    /// `via` for rooms of a community: the server of the space (psst.pro).
    public static func via(spaceID: String) -> [String] {
        [PsstPTTSpecs.serverName(of: spaceID) ?? "psst.pro"]
    }

    /// `m.direct` account data with `roomID` added to `userID`'s DMs (other entries untouched, no duplicates).
    public static func directAccountData(_ current: [String: Any]?, adding roomID: String, for userID: String) -> [String: Any] {
        var data = current ?? [:]
        var rooms = (data[userID] as? [String]) ?? []
        if !rooms.contains(roomID) { rooms.append(roomID) }
        data[userID] = rooms
        return data
    }
}

// MARK: - Creation requests

/// What the „+ Nová vysielačka“ flow creates.
public enum PsstWalkieCreateRequest: Equatable, Sendable {
    /// (a) „S jedným kontaktom“.
    case direct(userID: String)
    /// (b) „Izba s viacerými ľuďmi“.
    case group(name: String, invite: [String])
    /// (c) „Nová izba pre celú komunitu“.
    case communityRoom(name: String, spaceID: String)
    /// (c) „Zapnúť v existujúcej skupine alebo kanáli“: only the R-2701 F enable flow, no marker.
    case existingRoom(roomID: String)

    /// The exact `POST /createRoom` body (JSON), `nil` for ``existingRoom(roomID:)``.
    public var createRoomJSON: String? {
        switch self {
        case .direct(let userID):
            PsstJSON.string(PsstWalkieSpecs.directBody(otherUserID: userID))
        case .group(let name, let invite):
            PsstJSON.string(PsstWalkieSpecs.groupBody(name: name.trimmingCharacters(in: .whitespacesAndNewlines), invite: invite))
        case .communityRoom(let name, let spaceID):
            PsstJSON.string(PsstWalkieSpecs.communityBody(name: name.trimmingCharacters(in: .whitespacesAndNewlines), spaceID: spaceID,
                                                          via: PsstWalkieSpecs.via(spaceID: spaceID)))
        case .existingRoom:
            nil
        }
    }
}
