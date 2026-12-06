// PSST (L2-A): channels — state contents, room creation specs and the discussion room events.
//
// A psst channel is TWO end-to-end encrypted rooms:
//   channel room     only admins/moderators post (events_default 50 — in an E2EE room every message, reaction and
//                    thread reply is `m.room.encrypted`, so members can send nothing there at all)
//   discussion room  members comment and react (events_default 0); join rule `restricted` to channel members, so
//                    only channel members can join it
// For every channel post that gets a comment or a reaction, an "anchor" m.room.message is posted (lazily, by the first
// commenter or reactor) into the discussion room. It carries a readable body (excerpt + psst.pro link of the post) and
// `eu.macet.psst.channel_post` {room_id, event_id}. Comments are standard thread replies (m.thread) to the anchor,
// reactions are standard m.reaction annotations of the anchor. Other clients thus see a normal group with one thread
// per commented post.
import Foundation
import PsstLinks

// MARK: - State contents

public struct PsstChannelState: Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var discussionRoomID: String?
    public var via: [String]

    public init(version: Int = PsstChannelState.currentVersion, discussionRoomID: String?, via: [String] = []) {
        self.version = version
        self.discussionRoomID = discussionRoomID
        self.via = via
    }

    public init?(content: [String: Any]) {
        // An empty content (state "removed") is not a channel.
        guard let version = PsstJSON.int(content["version"]), version >= 1 else { return nil }
        self.version = version
        discussionRoomID = (content["discussion_room"] as? String).flatMap { $0.hasPrefix("!") ? $0 : nil }
        via = (content["via"] as? [String]) ?? []
    }

    public init?(json: String?) {
        guard let content = PsstJSON.object(json) else { return nil }
        self.init(content: content)
    }

    public var content: [String: Any] {
        var content: [String: Any] = ["version": version]
        if let discussionRoomID { content["discussion_room"] = discussionRoomID }
        if !via.isEmpty { content["via"] = via }
        return content
    }

    public var json: String { PsstJSON.string(content) }
}

public struct PsstChannelDiscussionState: Equatable, Sendable {
    public var version: Int
    public var channelRoomID: String
    public var via: [String]

    public init(version: Int = PsstChannelState.currentVersion, channelRoomID: String, via: [String] = []) {
        self.version = version
        self.channelRoomID = channelRoomID
        self.via = via
    }

    public init?(content: [String: Any]) {
        guard let version = PsstJSON.int(content["version"]), version >= 1,
              let channel = content["channel_room"] as? String, channel.hasPrefix("!") else { return nil }
        self.version = version
        channelRoomID = channel
        via = (content["via"] as? [String]) ?? []
    }

    public init?(json: String?) {
        guard let content = PsstJSON.object(json) else { return nil }
        self.init(content: content)
    }

    public var content: [String: Any] {
        var content: [String: Any] = ["version": version, "channel_room": channelRoomID]
        if !via.isEmpty { content["via"] = via }
        return content
    }

    public var json: String { PsstJSON.string(content) }
}

// MARK: - Room creation

/// SDK-independent description of a room to create; the app maps it 1:1 onto MatrixRustSDK.CreateRoomParameters.
public struct PsstRoomCreationSpec: Equatable, Sendable {
    public enum JoinRule: Equatable, Sendable {
        case publicJoin
        case invite
        /// Only members of the given room may join (MSC3083 `restricted`).
        case restricted(roomID: String)
        /// PSST (R-2701): anyone may ask to join, an admin approves (`knock`).
        case knock
    }

    public enum Preset: Equatable, Sendable {
        case privateChat
        case publicChat
    }

    public var name: String
    public var topic: String?
    /// Always true: psst never creates unencrypted rooms (DECISIONS L2-A1).
    public let isEncrypted: Bool
    public var preset: Preset
    public var joinRule: JoinRule
    /// Matrix `history_visibility` — "shared" so that members see posts sent before they joined *as far as they have
    /// the keys* (E2EE: see LAB-TELEGRAM.md limits).
    public var historyVisibility: String
    /// Local part only (`#<local>:server`), nil = no address.
    public var aliasLocalPart: String?
    public var powerLevels: PsstPowerLevelsSpec

    public init(name: String, topic: String?, preset: Preset, joinRule: JoinRule, historyVisibility: String,
                aliasLocalPart: String?, powerLevels: PsstPowerLevelsSpec) {
        self.name = name
        self.topic = topic
        isEncrypted = true
        self.preset = preset
        self.joinRule = joinRule
        self.historyVisibility = historyVisibility
        self.aliasLocalPart = aliasLocalPart
        self.powerLevels = powerLevels
    }
}

/// `m.room.power_levels` overrides (nil = server default). Mirrors MatrixRustSDK.PowerLevels.
public struct PsstPowerLevelsSpec: Equatable, Sendable {
    public var usersDefault: Int32?
    public var eventsDefault: Int32?
    public var stateDefault: Int32?
    public var ban: Int32?
    public var kick: Int32?
    public var redact: Int32?
    public var invite: Int32?
    public var events: [String: Int32]

    public init(usersDefault: Int32? = nil, eventsDefault: Int32? = nil, stateDefault: Int32? = nil, ban: Int32? = nil,
                kick: Int32? = nil, redact: Int32? = nil, invite: Int32? = nil, events: [String: Int32] = [:]) {
        self.usersDefault = usersDefault
        self.eventsDefault = eventsDefault
        self.stateDefault = stateDefault
        self.ban = ban
        self.kick = kick
        self.redact = redact
        self.invite = invite
        self.events = events
    }

    /// The level a user needs to send a message-like event of `type` (in an E2EE room every message-like event a
    /// client sends is `m.room.encrypted`).
    public func levelToSend(_ type: String, defaultEventsLevel: Int32 = 0) -> Int32 {
        events[type] ?? eventsDefault ?? defaultEventsLevel
    }
}

public enum PsstChannelAccess: String, CaseIterable, Sendable {
    /// Anyone with the psst.pro link can join (join rule `public`, not listed in the room directory).
    case publicLink
    /// Only invited people can join.
    case inviteOnly
}

public struct PsstChannelCreationRequest: Equatable, Sendable {
    public var name: String
    public var topic: String
    public var access: PsstChannelAccess
    public var aliasLocalPart: String
    public var creatorUserID: String
    /// PSST (R-2701): a channel of a community. An invite-only channel (and the announcements channel) becomes
    /// `restricted` to the members of this space; a public channel stays `public`.
    public var communitySpaceID: String?

    public init(name: String, topic: String = "", access: PsstChannelAccess = .publicLink, aliasLocalPart: String = "",
                creatorUserID: String, communitySpaceID: String? = nil) {
        self.name = name
        self.topic = topic
        self.access = access
        self.aliasLocalPart = aliasLocalPart
        self.creatorUserID = creatorUserID
        self.communitySpaceID = communitySpaceID
    }

    public var serverName: String { PsstRoomsText.serverName(ofUserID: creatorUserID) ?? "psst.pro" }

    public var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Normalized alias local part: lowercased, nil when empty.
    public var normalizedAlias: String? {
        let alias = aliasLocalPart.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return alias.isEmpty ? nil : alias
    }
}

public enum PsstChannelValidationError: Equatable, Sendable {
    case missingName
    case invalidAlias
}

public enum PsstChannelSpecs {
    /// Power level a user needs to post in the channel room.
    public static let posterLevel: Int32 = 50

    /// Matrix room alias local parts psst accepts: lower case letters, digits and `. _ = -`, at most 64 characters.
    public static func isValidAliasLocalPart(_ alias: String) -> Bool {
        guard !alias.isEmpty, alias.count <= 64 else { return false }
        return alias.unicodeScalars.allSatisfy { "abcdefghijklmnopqrstuvwxyz0123456789._=-".unicodeScalars.contains($0) }
    }

    /// A suggested alias local part for a channel name ("Novinky Bratislava" → "novinky-bratislava").
    public static func suggestedAlias(for name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        var result = ""
        var lastWasDash = false
        for scalar in folded.unicodeScalars {
            if "abcdefghijklmnopqrstuvwxyz0123456789".unicodeScalars.contains(scalar) {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash, !result.isEmpty {
                result += "-"
                lastWasDash = true
            }
        }
        while result.hasSuffix("-") { result.removeLast() }
        return String(result.prefix(64))
    }

    public static func validate(_ request: PsstChannelCreationRequest) -> [PsstChannelValidationError] {
        var errors: [PsstChannelValidationError] = []
        if request.trimmedName.isEmpty { errors.append(.missingName) }
        if let alias = request.normalizedAlias, !isValidAliasLocalPart(alias) { errors.append(.invalidAlias) }
        return errors
    }

    /// The channel room: E2EE, only level ≥ 50 can send anything message-like (incl. m.room.encrypted, m.reaction).
    public static func channelRoom(_ request: PsstChannelCreationRequest) -> PsstRoomCreationSpec {
        let isPublic = request.access == .publicLink
        let topic = request.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        // PSST (R-2701): a private channel of a community is open to the community members.
        let joinRule: PsstRoomCreationSpec.JoinRule = if isPublic {
            .publicJoin
        } else if let space = request.communitySpaceID {
            .restricted(roomID: space)
        } else {
            .invite
        }
        return PsstRoomCreationSpec(name: request.trimmedName,
                                    topic: topic.isEmpty ? nil : topic,
                                    preset: isPublic ? .publicChat : .privateChat,
                                    joinRule: joinRule,
                                    historyVisibility: "shared",
                                    aliasLocalPart: request.normalizedAlias,
                                    powerLevels: PsstPowerLevelsSpec(usersDefault: 0,
                                                                     eventsDefault: posterLevel,
                                                                     stateDefault: 50,
                                                                     ban: 50,
                                                                     kick: 50,
                                                                     redact: 50,
                                                                     invite: isPublic ? 0 : 50,
                                                                     events: ["m.room.encrypted": posterLevel,
                                                                              "m.room.message": posterLevel,
                                                                              "m.reaction": posterLevel,
                                                                              "m.call.member": 100,
                                                                              "org.matrix.msc3401.call.member": 100]))
    }

    /// The discussion room: E2EE, members comment and react, only channel members can join.
    public static func discussionRoom(_ request: PsstChannelCreationRequest, channelRoomID: String) -> PsstRoomCreationSpec {
        PsstRoomCreationSpec(name: roomsTr("channel_discussion_room_name", request.trimmedName),
                             topic: roomsTr("channel_discussion_room_topic", request.trimmedName),
                             preset: .privateChat,
                             joinRule: .restricted(roomID: channelRoomID),
                             historyVisibility: "shared",
                             aliasLocalPart: nil,
                             powerLevels: PsstPowerLevelsSpec(usersDefault: 0,
                                                              eventsDefault: 0,
                                                              stateDefault: 50,
                                                              invite: 50,
                                                              events: ["m.call.member": 100,
                                                                       "org.matrix.msc3401.call.member": 100]))
    }

    /// The shareable psst.pro link: by address when there is one, otherwise by room ID with `via`.
    public static func inviteLink(roomID: String, canonicalAlias: String?, serverName: String) -> String? {
        if let alias = canonicalAlias, !alias.isEmpty, let link = PsstLinks.roomAliasPermalink(alias) {
            return link
        }
        return PsstLinks.roomPermalink(roomID, via: [serverName])
    }
}

// MARK: - Discussion room events

public struct PsstChannelPostRef: Hashable, Sendable {
    public var roomID: String
    public var eventID: String

    public init(roomID: String, eventID: String) {
        self.roomID = roomID
        self.eventID = eventID
    }

    public init?(messageContent content: [String: Any]) {
        guard let ref = content[PsstRoomsEventType.channelPostKey] as? [String: Any],
              let roomID = ref["room_id"] as? String, roomID.hasPrefix("!"),
              let eventID = ref["event_id"] as? String, eventID.hasPrefix("$") else { return nil }
        self.init(roomID: roomID, eventID: eventID)
    }

    public var content: [String: Any] { ["room_id": roomID, "event_id": eventID] }
}

public enum PsstChannelEvents {
    /// The anchor message for a channel post in the discussion room (m.room.message, readable in every client).
    public static func anchorContent(post: PsstChannelPost, channelRoomID: String, channelName: String, via: [String]) -> [String: Any] {
        let link = PsstLinks.eventPermalink(post.eventID, roomID: channelRoomID, via: via) ?? ""
        let excerpt = PsstRoomsText.excerpt(post.body)
        let body = roomsTr("channel_anchor_body", channelName, excerpt, link)
        return ["msgtype": "m.text",
                "body": body,
                PsstRoomsEventType.channelPostKey: PsstChannelPostRef(roomID: channelRoomID, eventID: post.eventID).content]
    }

    /// A comment: a standard thread reply to the anchor (with the reply fallback, so non-thread clients show it as a
    /// reply to the anchor).
    public static func commentContent(body: String, anchorEventID: String, latestThreadEventID: String?) -> [String: Any] {
        ["msgtype": "m.text",
         "body": body,
         "m.relates_to": ["rel_type": "m.thread",
                          "event_id": anchorEventID,
                          "is_falling_back": true,
                          "m.in_reply_to": ["event_id": latestThreadEventID ?? anchorEventID]]]
    }

    /// A reaction to the anchor (`m.reaction`; the app normally toggles reactions through the SDK timeline instead).
    public static func reactionContent(key: String, anchorEventID: String) -> [String: Any] {
        ["m.relates_to": ["rel_type": "m.annotation", "event_id": anchorEventID, "key": key]]
    }
}
