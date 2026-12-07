// PSST (R-2701): communities — event types, state contents and creation specs (shared spec R-2701 §A).
//
// A psst community is a standard Matrix space (`m.space`) that is never encrypted (it carries no messages):
//   space state  eu.macet.psst.community  ""          {"announcements":"!a…","version":1}
//   space state  m.space.child            <child ID>  {"order":"0","suggested":true,"via":["psst.pro"]} / {"via":[…]}
//   child state  m.space.parent           <space ID>  {"canonical":true,"via":["psst.pro"]}
// Removing a child sends `{}` for both. State events are not encrypted, so they carry only flags and IDs.
// The announcements channel is an ordinary psst channel (PsstRooms), restricted to the members of the space.
import Foundation
import PsstLinks
import PsstRooms

public enum PsstCommunityEventType {
    public static let community = "eu.macet.psst.community"
    public static let spaceChild = "m.space.child"
    public static let spaceParent = "m.space.parent"
    public static let joinRules = "m.room.join_rules"
    public static let powerLevels = "m.room.power_levels"
    public static let member = "m.room.member"
}

// MARK: - JSON helpers

enum CommunityJSON {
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

    static func strings(_ value: Any?) -> [String] {
        (value as? [Any])?.compactMap { $0 as? String } ?? []
    }
}

// MARK: - eu.macet.psst.community

public struct PsstCommunityState: Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var announcementsRoomID: String?

    public init(version: Int = PsstCommunityState.currentVersion, announcementsRoomID: String?) {
        self.version = version
        self.announcementsRoomID = announcementsRoomID
    }

    public init?(content: [String: Any]) {
        guard let version = CommunityJSON.int(content["version"]), version >= 1 else { return nil }
        self.version = version
        announcementsRoomID = (content["announcements"] as? String).flatMap { $0.hasPrefix("!") ? $0 : nil }
    }

    public init?(json: String?) {
        guard let content = PsstJSON.object(json) else { return nil }
        self.init(content: content)
    }

    public var content: [String: Any] {
        var content: [String: Any] = ["version": version]
        if let announcementsRoomID { content["announcements"] = announcementsRoomID }
        return content
    }

    public var json: String { PsstJSON.string(content) }
}

// MARK: - m.space.child / m.space.parent

public struct PsstSpaceChildContent: Equatable, Sendable {
    public var via: [String]
    public var order: String?
    public var suggested: Bool

    public init(via: [String], order: String? = nil, suggested: Bool = false) {
        self.via = via
        self.order = order
        self.suggested = suggested
    }

    /// nil for a removed child (`{}` or no `via`, as the Matrix spec says).
    public init?(content: [String: Any]) {
        let via = CommunityJSON.strings(content["via"])
        guard !via.isEmpty else { return nil }
        self.via = via
        order = content["order"] as? String
        suggested = CommunityJSON.bool(content["suggested"]) ?? false
    }

    public init?(json: String?) {
        guard let content = PsstJSON.object(json) else { return nil }
        self.init(content: content)
    }

    /// `suggested` is only written when true, so a plain group child is `{"via":["psst.pro"]}`.
    public var content: [String: Any] {
        var content: [String: Any] = ["via": via]
        if let order { content["order"] = order }
        if suggested { content["suggested"] = true }
        return content
    }

    public var json: String { PsstJSON.string(content) }

    /// The announcements channel: first and suggested.
    public static func announcements(via: [String]) -> PsstSpaceChildContent {
        PsstSpaceChildContent(via: via, order: "0", suggested: true)
    }
}

public struct PsstSpaceParentContent: Equatable, Sendable {
    public var via: [String]
    public var canonical: Bool

    public init(via: [String], canonical: Bool = true) {
        self.via = via
        self.canonical = canonical
    }

    public init?(content: [String: Any]) {
        let via = CommunityJSON.strings(content["via"])
        guard !via.isEmpty else { return nil }
        self.via = via
        canonical = CommunityJSON.bool(content["canonical"]) ?? false
    }

    public init?(json: String?) {
        guard let content = PsstJSON.object(json) else { return nil }
        self.init(content: content)
    }

    public var content: [String: Any] {
        var content: [String: Any] = ["via": via]
        if canonical { content["canonical"] = true }
        return content
    }

    public var json: String { PsstJSON.string(content) }
}

/// The content that removes a child or a parent link.
public enum PsstSpaceLink {
    public static let removedJSON = "{}"
}

// MARK: - m.room.join_rules

public enum PsstJoinRulesContent {
    /// Members of the space join with one tap.
    public static func restricted(toSpace spaceID: String) -> [String: Any] {
        ["join_rule": "restricted", "allow": [["type": "m.room_membership", "room_id": spaceID]]]
    }

    /// Anyone asks, an admin approves.
    public static var knock: [String: Any] { ["join_rule": "knock"] }
    public static var publicJoin: [String: Any] { ["join_rule": "public"] }

    /// The `join_rule` of a join rules content JSON.
    public static func joinRule(ofJSON json: String?) -> String? {
        PsstJSON.object(json)?["join_rule"] as? String
    }
}

// MARK: - Creating a community

/// Who can join the community (the space).
public enum PsstCommunityAccess: String, CaseIterable, Sendable {
    /// Anyone with the link (join rule `public`, not listed in the room directory). Default.
    case anyoneWithLink
    /// "Vstup na schválenie / Join on approval" (join rule `knock`).
    case onApproval
}

public struct PsstCommunityCreationRequest: Equatable, Sendable {
    public var name: String
    public var description: String
    public var access: PsstCommunityAccess
    public var creatorUserID: String
    /// mxc:// URI of the uploaded icon.
    public var avatarURL: String?
    /// The name of the announcements channel, in the creator's UI language (SK „Oznámenia“, EN “Announcements”).
    public var announcementsName: String

    public init(name: String, description: String = "", access: PsstCommunityAccess = .anyoneWithLink, creatorUserID: String,
                avatarURL: String? = nil, announcementsName: String = communitiesTr("community_announcements_name")) {
        self.name = name
        self.description = description
        self.access = access
        self.creatorUserID = creatorUserID
        self.avatarURL = avatarURL
        self.announcementsName = announcementsName
    }

    public var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedDescription: String { description.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var serverName: String { PsstRoomsText.serverName(ofUserID: creatorUserID) ?? "psst.pro" }
    public var isValid: Bool { !trimmedName.isEmpty }
}

/// The space to create; the app maps it 1:1 onto the SDK's CreateRoomParameters (isSpace, no encryption).
public struct PsstSpaceCreationSpec: Equatable, Sendable {
    public var name: String
    public var topic: String?
    public var avatarURL: String?
    public var joinRule: PsstCommunityAccess
    public let historyVisibility = "shared"
    public let isEncrypted = false
    public let eventsDefault: Int32 = 100
    public let stateDefault: Int32 = 100
    public let kick: Int32 = 100
    public let ban: Int32 = 100
    public let redact: Int32 = 100
    public var creatorUserID: String

    /// `invite` is 0 for a `public` join rule (anyone may bring people in), otherwise 100.
    public var invite: Int32 { joinRule == .anyoneWithLink ? 0 : 100 }
    public var joinRuleValue: String { joinRule == .anyoneWithLink ? "public" : "knock" }

    /// The `POST /createRoom` body of spec R-2701 §A (the reference the SDK mapping must produce).
    public var createRoomBody: [String: Any] {
        var body: [String: Any] = [
            "creation_content": ["type": "m.space"],
            "name": name,
            "preset": "private_chat",
            "visibility": "private",
            "initial_state": [
                ["type": "m.room.join_rules", "state_key": "", "content": ["join_rule": joinRuleValue]],
                ["type": "m.room.history_visibility", "state_key": "", "content": ["history_visibility": historyVisibility]]
            ],
            "power_level_content_override": ["events_default": eventsDefault, "state_default": stateDefault, "invite": invite,
                                             "kick": kick, "ban": ban, "redact": redact]
            // PSST (R-2701): no `users` — room version 12 (the psst.pro default) rejects the creator in content.users;
            // without the key the server keeps the creator at 100 (v1–v11) or makes them the privileged creator (v12).
        ]
        if let topic { body["topic"] = topic }
        return body
    }
}

/// How a new group of a community is opened to its members.
public enum PsstCommunityGroupVisibility: String, CaseIterable, Sendable {
    /// "Pre členov komunity" (default): join rule `restricted` to the space, one tap to join.
    case members
    /// "Súkromná — na schválenie": join rule `knock`, members request to join.
    case onApproval
}

public enum PsstCommunitySpecs {
    /// Space power level of a community admin.
    public static let adminLevel = 100
    /// Reason of the kicks of "Odstrániť z komunity", in the actor's UI language.
    public static var removalReason: String { communitiesTr("community_remove_reason") }
    public static let maxNameLength = 255

    public static func space(_ request: PsstCommunityCreationRequest) -> PsstSpaceCreationSpec {
        let description = request.trimmedDescription
        return PsstSpaceCreationSpec(name: request.trimmedName,
                                     topic: description.isEmpty ? nil : description,
                                     avatarURL: request.avatarURL,
                                     joinRule: request.access,
                                     creatorUserID: request.creatorUserID)
    }

    /// The announcements channel: a psst channel restricted to the space members; only PL ≥ 50 post.
    public static func announcements(_ request: PsstCommunityCreationRequest, spaceID: String) -> PsstChannelCreationRequest {
        PsstChannelCreationRequest(name: request.announcementsName,
                                   topic: "",
                                   access: .inviteOnly,
                                   aliasLocalPart: "",
                                   creatorUserID: request.creatorUserID,
                                   communitySpaceID: spaceID)
    }

    /// A new encrypted group of the community (same as a normal psst group, plus the community join rule).
    public static func group(name: String, topic: String?, visibility: PsstCommunityGroupVisibility, spaceID: String) -> PsstRoomCreationSpec {
        let topic = topic?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PsstRoomCreationSpec(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                    topic: topic?.isEmpty == false ? topic : nil,
                                    preset: .privateChat,
                                    joinRule: visibility == .members ? .restricted(roomID: spaceID) : .knock,
                                    historyVisibility: "shared",
                                    aliasLocalPart: nil,
                                    powerLevels: PsstPowerLevelsSpec())
    }

    /// https://psst.pro/c/<alias or ID>?via=<server>
    public static func inviteLink(spaceID: String, canonicalAlias: String?, serverName: String) -> String? {
        if let alias = canonicalAlias, !alias.isEmpty, let link = PsstLinks.communityPermalink(alias, via: [serverName]) {
            return link
        }
        return PsstLinks.communityPermalink(spaceID, via: [serverName])
    }
}
