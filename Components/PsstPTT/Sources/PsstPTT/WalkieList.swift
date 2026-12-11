// PSST (R-2701-UX A0.2, A0.5, A2): what the „Vysielačka“ tab lists and in which order, the row texts, and the reuse rule
// of 1:1 walkie-talkies — pure logic, filled by the app from the room list, the room state and the PTT rooms.
import Foundation

/// What the app knows about one room.
public struct PsstWalkieRoomInput: Equatable, Sendable {
    public var roomID: String
    public var name: String
    public var avatarURL: URL?
    public var isInvite: Bool
    public var isDirect: Bool
    public var marker: PsstWalkieMarker?
    /// `eu.macet.psst.ptt` of the room, `nil` when not set / unknown.
    public var parent: PsstPTTParentState?
    public var lastActivity: Date?
    /// A hidden PTT room itself (never listed).
    public var isPTTRoom: Bool
    /// Users with a current RTC membership in the PTT room; `nil` while this device hasn't joined the PTT room (no live
    /// status then, only „Pripojiť“).
    public var connectedUserIDs: [String]?
    /// The floor holder, when known.
    public var speakerUserID: String?
    /// This device is connected to this walkie-talkie.
    public var isMeConnected: Bool

    public init(roomID: String, name: String, avatarURL: URL? = nil, isInvite: Bool = false, isDirect: Bool = false,
                marker: PsstWalkieMarker? = nil, parent: PsstPTTParentState? = nil, lastActivity: Date? = nil,
                isPTTRoom: Bool = false, connectedUserIDs: [String]? = nil, speakerUserID: String? = nil, isMeConnected: Bool = false) {
        self.roomID = roomID
        self.name = name
        self.avatarURL = avatarURL
        self.isInvite = isInvite
        self.isDirect = isDirect
        self.marker = marker
        self.parent = parent
        self.lastActivity = lastActivity
        self.isPTTRoom = isPTTRoom
        self.connectedUserIDs = connectedUserIDs
        self.speakerUserID = speakerUserID
        self.isMeConnected = isMeConnected
    }

    /// Listed in the tab: joined rooms whose walkie-talkie is on, and invites to rooms with the marker.
    public var isListed: Bool {
        guard !isPTTRoom else { return false }
        return isInvite ? marker != nil : parent?.activeRoomID != nil
    }

    public var hasLiveStatus: Bool {
        connectedUserIDs != nil
    }

    public var isAnyoneConnected: Bool {
        !(connectedUserIDs ?? []).isEmpty
    }
}

public enum PsstWalkieList {
    /// The listed rooms: invites first (newest first), then: me connected, then anyone connected, then by last
    /// activity (newest first), then by name.
    public static func rows(_ rooms: [PsstWalkieRoomInput]) -> [PsstWalkieRoomInput] {
        rooms.filter(\.isListed).sorted(by: isOrderedBefore)
    }

    static func isOrderedBefore(_ lhs: PsstWalkieRoomInput, _ rhs: PsstWalkieRoomInput) -> Bool {
        if lhs.isInvite != rhs.isInvite { return lhs.isInvite }
        if lhs.isMeConnected != rhs.isMeConnected { return lhs.isMeConnected }
        if lhs.isAnyoneConnected != rhs.isAnyoneConnected { return lhs.isAnyoneConnected }
        let left = lhs.lastActivity ?? .distantPast, right = rhs.lastActivity ?? .distantPast
        if left != right { return left > right }
        let byName = lhs.name.localizedStandardCompare(rhs.name)
        if byName != .orderedSame { return byName == .orderedAscending }
        return lhs.roomID < rhs.roomID
    }

    /// The row subtitle: „Hovorí Ana“ (highlighted), „Pripojení: Ana, Ben“, „Nikto nie je pripojený“, or nothing without
    /// live status.
    public static func subtitle(_ room: PsstWalkieRoomInput, name: (String) -> String) -> (text: String, isHighlighted: Bool)? {
        if let speaker = room.speakerUserID {
            return (pttTr("walkie_speaking", name(speaker)), true)
        }
        guard let connected = room.connectedUserIDs else { return nil }
        if connected.isEmpty {
            return (pttTr("walkie_nobody_connected"), false)
        }
        return (pttTr("walkie_connected_names", connectedNames(connected, name: name)), false)
    }

    /// PSST (R-2701-IOS2): „Jana, Peter, Eva +2“ — the first `limit` names, then how many more.
    public static func connectedNames(_ userIDs: [String], name: (String) -> String, limit: Int = 3) -> String {
        let unique = uniqueOrdered(userIDs)
        let shown = unique.prefix(max(1, limit)).map(name).joined(separator: ", ")
        let more = unique.count - min(unique.count, max(1, limit))
        return more > 0 ? "\(shown) +\(more)" : shown
    }

    /// PSST (R-2701-IOS2): who is connected to a walkie-talkie — the people in its live call (`live`, from the RTC
    /// memberships of a joined PTT room) and the people who have it joined on an iPhone (`registered`, from the
    /// server's `/_psst/ptt/members`), live ones first. `nil` when neither is known.
    public static func mergeConnected(live: [String]?, registered: [String]?) -> [String]? {
        guard live != nil || registered != nil else { return nil }
        return uniqueOrdered((live ?? []) + (registered ?? []))
    }

    /// PSST (R-2701-IOS2): the parent room of a PTT room from the known parent → PTT room pairs.
    public static func parentRoomID(ofPTTRoom pttRoomID: String, pairs: [String: String]) -> String? {
        pairs.filter { $0.value == pttRoomID }.keys.sorted().first
    }

    /// The marker without `eu.macet.psst.ptt` means "finish setup" (step 2 of the creation failed); only the creator /
    /// PL ≥ 50 does it, when the room is opened.
    public static func needsSetupCompletion(marker: PsstWalkieMarker?, parent: PsstPTTParentState?, canChangeState: Bool) -> Bool {
        marker != nil && parent == nil && canChangeState
    }

    /// A candidate for the 1:1 reuse rule.
    public struct DirectCandidate: Equatable, Sendable {
        public var roomID: String
        public var marker: PsstWalkieMarker?
        /// Joined and invited members, the own user included or not.
        public var memberIDs: [String]

        public init(roomID: String, marker: PsstWalkieMarker?, memberIDs: [String]) {
            self.roomID = roomID
            self.marker = marker
            self.memberIDs = memberIDs
        }
    }

    /// A joined / invited room with marker kind `direct` whose only other member (joined or invited) is `userID`.
    public static func reusableDirectRoom(with userID: String, ownUserID: String, candidates: [DirectCandidate]) -> String? {
        candidates.first { candidate in
            candidate.marker?.kind == .direct && Set(candidate.memberIDs).subtracting([ownUserID]) == [userID]
        }?.roomID
    }

    static func uniqueOrdered(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}
