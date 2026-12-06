// PSST (R-2701): communities — creation, children (add / create / remove), admins and "remove from community", over
// small protocols the app implements on top of the Matrix SDK (mocked in tests and the gallery).
import Foundation
import PsstRooms

/// Room and state operations of the own account (implemented in the app).
@MainActor
public protocol PsstCommunityBackend: PsstChannelCreator {
    /// Creates the space (no encryption) and returns its ID.
    func createSpace(_ spec: PsstSpaceCreationSpec) async -> String?
    /// Sends a state event with a state key (m.space.child / m.space.parent).
    func sendState(roomID: String, eventType: String, stateKey: String, contentJSON: String) async -> Bool
    /// Whether the own user may send this state event type in the room (false when unknown or not joined).
    func canSendState(roomID: String, eventType: String) async -> Bool
    /// The current join rule of a joined room ("invite", "public", "restricted", "knock", …), nil when unknown.
    func joinRule(of roomID: String) async -> String?
    /// Uploads an image and returns its mxc:// URI.
    func uploadImage(_ data: Data, mimeType: String) async -> String?
}

// MARK: - Creating a community

public struct PsstCreatedCommunity: Equatable, Sendable {
    public var spaceID: String
    public var announcementsRoomID: String
    public var link: String?
}

public enum PsstCommunityCreationError: Error, Equatable {
    case invalid
    case spaceFailed
    /// The space exists but its announcements channel could not be created.
    case announcementsFailed(spaceID: String)
    /// The announcements channel exists but could not be linked to the space.
    case linkingFailed(spaceID: String)
}

public enum PsstCommunityCreationFlow {
    /// 1. the space, 2. the announcements channel (+ its discussion room) restricted to the space, 3. `m.space.child`
    /// (order "0", suggested), 4. `m.space.parent` in the channel, 5. `eu.macet.psst.community` in the space.
    @MainActor
    public static func create(_ request: PsstCommunityCreationRequest, backend: PsstCommunityBackend,
                              registry: PsstCommunitiesRegistry? = nil,
                              roomsRegistry: PsstRoomsRegistry? = nil) async -> Result<PsstCreatedCommunity, PsstCommunityCreationError> {
        guard request.isValid else { return .failure(.invalid) }
        guard let spaceID = await backend.createSpace(PsstCommunitySpecs.space(request)) else { return .failure(.spaceFailed) }

        let channel: PsstCreatedChannel
        switch await PsstChannelCreationFlow.create(PsstCommunitySpecs.announcements(request, spaceID: spaceID),
                                                    creator: backend, registry: roomsRegistry) {
        case .success(let created): channel = created
        case .failure: return .failure(.announcementsFailed(spaceID: spaceID))
        }

        let via = [request.serverName]
        let child = await backend.sendState(roomID: spaceID, eventType: PsstCommunityEventType.spaceChild, stateKey: channel.channelRoomID,
                                            contentJSON: PsstSpaceChildContent.announcements(via: via).json)
        _ = await backend.sendState(roomID: channel.channelRoomID, eventType: PsstCommunityEventType.spaceParent, stateKey: spaceID,
                                    contentJSON: PsstSpaceParentContent(via: via).json)
        let state = PsstCommunityState(announcementsRoomID: channel.channelRoomID)
        let marked = await backend.sendState(roomID: spaceID, eventType: PsstCommunityEventType.community, contentJSON: state.json)
        guard child, marked else { return .failure(.linkingFailed(spaceID: spaceID)) }

        (registry ?? .shared).markCommunity(spaceID, announcementsRoomID: channel.channelRoomID)
        return .success(PsstCreatedCommunity(spaceID: spaceID, announcementsRoomID: channel.channelRoomID,
                                             link: PsstCommunitySpecs.inviteLink(spaceID: spaceID, canonicalAlias: nil, serverName: request.serverName)))
    }
}

// MARK: - Children

public struct PsstAddChildResult: Equatable, Sendable {
    /// `m.space.child` was sent (the room is listed in the community).
    public var added: Bool
    /// `m.space.parent` was sent in the room (only when the user may).
    public var parentSet: Bool
    /// The room was switched from `invite` to `restricted` to the space.
    public var openedToMembers: Bool
}

public enum PsstCommunityChildren {
    /// Adds an existing room: child + parent (when allowed); an `invite` room is opened to the community members when
    /// `openToMembers` and the user may change its join rules.
    @MainActor
    public static func addExisting(roomID: String, spaceID: String, openToMembers: Bool,
                                   backend: PsstCommunityBackend) async -> PsstAddChildResult {
        let via = [PsstRoomsText.serverName(ofUserID: backend.ownUserID) ?? "psst.pro"]
        let added = await backend.sendState(roomID: spaceID, eventType: PsstCommunityEventType.spaceChild, stateKey: roomID,
                                            contentJSON: PsstSpaceChildContent(via: via).json)
        guard added else { return PsstAddChildResult(added: false, parentSet: false, openedToMembers: false) }
        let parentSet = await linkParent(roomID: roomID, spaceID: spaceID, via: via, backend: backend)
        var opened = false
        if openToMembers, await backend.joinRule(of: roomID) == "invite",
           await backend.canSendState(roomID: roomID, eventType: PsstCommunityEventType.joinRules) {
            opened = await backend.sendState(roomID: roomID, eventType: PsstCommunityEventType.joinRules, stateKey: "",
                                             contentJSON: PsstJSON.string(PsstJoinRulesContent.restricted(toSpace: spaceID)))
        }
        return PsstAddChildResult(added: true, parentSet: parentSet, openedToMembers: opened)
    }

    /// After a child was added elsewhere (Element X's "add existing rooms"): the parent link and, when
    /// `openToMembers`, `invite` → `restricted` to the space. Returns whether the room was opened.
    @MainActor
    public static func linkParentAndOpen(roomID: String, spaceID: String, openToMembers: Bool, backend: PsstCommunityBackend) async -> Bool {
        let via = [PsstRoomsText.serverName(ofUserID: backend.ownUserID) ?? "psst.pro"]
        _ = await linkParent(roomID: roomID, spaceID: spaceID, via: via, backend: backend)
        guard openToMembers, await canOpenToMembers(roomID: roomID, backend: backend) else { return false }
        return await backend.sendState(roomID: roomID, eventType: PsstCommunityEventType.joinRules, stateKey: "",
                                       contentJSON: PsstJSON.string(PsstJoinRulesContent.restricted(toSpace: spaceID)))
    }

    /// Lists a room created elsewhere (e.g. the channel creation sheet) in the community: child + parent.
    @MainActor
    public static func link(roomID: String, spaceID: String, backend: PsstCommunityBackend) async -> Bool {
        let via = [PsstRoomsText.serverName(ofUserID: backend.ownUserID) ?? "psst.pro"]
        guard await backend.sendState(roomID: spaceID, eventType: PsstCommunityEventType.spaceChild, stateKey: roomID,
                                      contentJSON: PsstSpaceChildContent(via: via).json) else { return false }
        _ = await linkParent(roomID: roomID, spaceID: spaceID, via: via, backend: backend)
        return true
    }

    /// Whether the "Open to community members" option applies to a room (it is `invite` and the user may change it).
    @MainActor
    public static func canOpenToMembers(roomID: String, backend: PsstCommunityBackend) async -> Bool {
        guard await backend.joinRule(of: roomID) == "invite" else { return false }
        return await backend.canSendState(roomID: roomID, eventType: PsstCommunityEventType.joinRules)
    }

    /// A new encrypted group, listed in the community. Returns its room ID.
    @MainActor
    public static func createGroup(name: String, topic: String?, visibility: PsstCommunityGroupVisibility, spaceID: String,
                                   backend: PsstCommunityBackend) async -> String? {
        let spec = PsstCommunitySpecs.group(name: name, topic: topic, visibility: visibility, spaceID: spaceID)
        guard !spec.name.isEmpty, let roomID = await backend.createRoom(spec),
              await link(roomID: roomID, spaceID: spaceID, backend: backend) else { return nil }
        return roomID
    }

    /// A new channel (existing channel creation), listed in the community. A private channel is restricted to the
    /// space, a public one stays `public`.
    @MainActor
    public static func createChannel(_ request: PsstChannelCreationRequest, spaceID: String, backend: PsstCommunityBackend,
                                     roomsRegistry: PsstRoomsRegistry? = nil) async -> Result<PsstCreatedChannel, PsstChannelCreationError> {
        var request = request
        request.communitySpaceID = spaceID
        let result = await PsstChannelCreationFlow.create(request, creator: backend, registry: roomsRegistry)
        guard case .success(let channel) = result else { return result }
        guard await link(roomID: channel.channelRoomID, spaceID: spaceID, backend: backend) else { return .failure(.linkingFailed) }
        return result
    }

    /// Removes a child: `{}` as `m.space.child`, and `{}` as its `m.space.parent` when allowed.
    @MainActor
    public static func remove(roomID: String, spaceID: String, backend: PsstCommunityBackend) async -> Bool {
        guard await backend.sendState(roomID: spaceID, eventType: PsstCommunityEventType.spaceChild, stateKey: roomID,
                                      contentJSON: PsstSpaceLink.removedJSON) else { return false }
        if await backend.canSendState(roomID: roomID, eventType: PsstCommunityEventType.spaceParent) {
            _ = await backend.sendState(roomID: roomID, eventType: PsstCommunityEventType.spaceParent, stateKey: spaceID,
                                        contentJSON: PsstSpaceLink.removedJSON)
        }
        return true
    }

    @MainActor
    static func linkParent(roomID: String, spaceID: String, via: [String], backend: PsstCommunityBackend) async -> Bool {
        guard await backend.canSendState(roomID: roomID, eventType: PsstCommunityEventType.spaceParent) else { return false }
        return await backend.sendState(roomID: roomID, eventType: PsstCommunityEventType.spaceParent, stateKey: spaceID,
                                       contentJSON: PsstSpaceParentContent(via: via).json)
    }
}

// MARK: - Power levels and moderation

/// The `m.room.power_levels` of a room as far as moderation needs it.
public struct PsstPowerSnapshot: Equatable, Sendable {
    public var ownUserID: String
    public var users: [String: Int]
    public var usersDefault: Int
    public var kick: Int
    /// Level needed to send `m.room.power_levels`.
    public var powerLevelsEventLevel: Int
    /// Room version 12 creators (infinite power, never in `users`).
    public var creators: Set<String>

    public init(ownUserID: String, users: [String: Int], usersDefault: Int = 0, kick: Int = 50, powerLevelsEventLevel: Int = 100,
                creators: Set<String> = []) {
        self.ownUserID = ownUserID
        self.users = users
        self.usersDefault = usersDefault
        self.kick = kick
        self.powerLevelsEventLevel = powerLevelsEventLevel
        self.creators = creators
    }

    public func level(of userID: String) -> Int {
        creators.contains(userID) ? Int.max : (users[userID] ?? usersDefault)
    }

    public var ownLevel: Int { level(of: ownUserID) }

    /// Matrix auth rules: own level ≥ kick, and the target's level is below the own one.
    public func canKick(_ userID: String) -> Bool {
        userID != ownUserID && !creators.contains(userID) && ownLevel >= kick && level(of: userID) < ownLevel
    }

    /// Matrix auth rules: own level ≥ the power levels event level, the new level ≤ own level, and another user's
    /// current level is below the own one.
    public func canSetLevel(_ newLevel: Int, for userID: String) -> Bool {
        guard !creators.contains(userID), ownLevel >= powerLevelsEventLevel, newLevel <= ownLevel else { return false }
        return userID == ownUserID || level(of: userID) < ownLevel
    }
}

/// Moderation on top of the Matrix SDK (implemented in the app).
@MainActor
public protocol PsstCommunityModerationBackend: AnyObject {
    var ownUserID: String { get }
    /// nil when the user is not in the room or its power levels are unknown.
    func powerSnapshot(roomID: String) async -> PsstPowerSnapshot?
    /// "join", "invite", "knock", "leave", "ban" or nil.
    func membership(of userID: String, in roomID: String) async -> String?
    func kick(_ userID: String, from roomID: String, reason: String) async -> Bool
    func setPowerLevel(_ level: Int, for userID: String, in roomID: String) async -> Bool
}

public struct PsstCommunityRoomRef: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct PsstModerationResult: Equatable, Sendable {
    public var succeeded: [PsstCommunityRoomRef] = []
    /// Rooms where the user lacks the power (or the request failed).
    public var failed: [PsstCommunityRoomRef] = []

    public var isComplete: Bool { failed.isEmpty }
}

public enum PsstCommunityModeration {
    /// Admin = PL 100 in the space and in every child where the actor may set it (at least announcements + discussion).
    /// Removing an admin sets PL 0 in the same rooms. The space goes first; when it fails nothing else is changed.
    @MainActor
    public static func setAdmin(_ userID: String, isAdmin: Bool, space: PsstCommunityRoomRef, children: [PsstCommunityRoomRef],
                                backend: PsstCommunityModerationBackend) async -> PsstModerationResult {
        let target = isAdmin ? PsstCommunitySpecs.adminLevel : 0
        var result = PsstModerationResult()
        guard await apply(target, to: userID, in: space, backend: backend) else {
            result.failed.append(space)
            return result
        }
        result.succeeded.append(space)
        for room in children where room.id != space.id {
            guard let snapshot = await backend.powerSnapshot(roomID: room.id) else { continue } // not joined: nothing to do
            if snapshot.level(of: userID) == target { continue }
            // Removing: only rooms where the user actually is above 0 because of the community.
            if !isAdmin, snapshot.level(of: userID) < target { continue }
            if await apply(target, to: userID, in: room, backend: backend) {
                result.succeeded.append(room)
            } else {
                result.failed.append(room)
            }
        }
        return result
    }

    /// Kicks the member from every child where they are joined, invited or knocking and the actor may kick, then from
    /// the space. Rooms where the actor lacks the power are reported as failed.
    @MainActor
    public static func removeFromCommunity(_ userID: String, space: PsstCommunityRoomRef, children: [PsstCommunityRoomRef],
                                           reason: String = PsstCommunitySpecs.removalReason,
                                           backend: PsstCommunityModerationBackend) async -> PsstModerationResult {
        var result = PsstModerationResult()
        for room in children where room.id != space.id {
            guard let membership = await backend.membership(of: userID, in: room.id),
                  ["join", "invite", "knock"].contains(membership) else { continue }
            if let snapshot = await backend.powerSnapshot(roomID: room.id), snapshot.canKick(userID),
               await backend.kick(userID, from: room.id, reason: reason) {
                result.succeeded.append(room)
            } else {
                result.failed.append(room)
            }
        }
        if let snapshot = await backend.powerSnapshot(roomID: space.id), snapshot.canKick(userID),
           await backend.kick(userID, from: space.id, reason: reason) {
            result.succeeded.append(space)
        } else {
            result.failed.append(space)
        }
        return result
    }

    @MainActor
    private static func apply(_ level: Int, to userID: String, in room: PsstCommunityRoomRef,
                              backend: PsstCommunityModerationBackend) async -> Bool {
        guard let snapshot = await backend.powerSnapshot(roomID: room.id), snapshot.canSetLevel(level, for: userID) else { return false }
        if snapshot.level(of: userID) == level { return true }
        return await backend.setPowerLevel(level, for: userID, in: room.id)
    }
}
