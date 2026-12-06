// PSST (R-2701): communities — the community screen (children with one-tap join / request), the "Komunity" chat list
// filter, and what this device remembers about communities.
import Combine
import Foundation

public enum PsstJoinRuleKind: String, Sendable {
    case publicJoin
    case restricted
    case knock
    case knockRestricted
    case invite
    case unknown
}

public enum PsstMembershipKind: String, Sendable {
    case joined
    case invited
    case knocked
    case banned
    case none
}

/// A room of a community as listed by `/hierarchy` (max_depth 1).
public struct PsstCommunityChild: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var memberCount: Int
    public var joinRule: PsstJoinRuleKind
    public var membership: PsstMembershipKind
    public var isSpace: Bool
    public var isChannel: Bool

    public init(id: String, name: String, memberCount: Int, joinRule: PsstJoinRuleKind, membership: PsstMembershipKind,
                isSpace: Bool = false, isChannel: Bool = false) {
        self.id = id
        self.name = name
        self.memberCount = memberCount
        self.joinRule = joinRule
        self.membership = membership
        self.isSpace = isSpace
        self.isChannel = isChannel
    }

    public var action: PsstCommunityChildAction { PsstCommunityChildAction.for(joinRule: joinRule, membership: membership) }
}

/// The button of a child row.
public enum PsstCommunityChildAction: Equatable, Sendable {
    /// "Otvoriť / Open" — already joined.
    case open
    /// "Pridať sa / Join" — public, restricted to the space (the user is a member) or invited.
    case join
    /// "Požiadať o vstup / Request to join" — knock.
    case requestToJoin
    /// "Žiadosť odoslaná / Request sent".
    case pending
    /// Invite-only or banned: nothing to tap.
    case unavailable

    public static func `for`(joinRule: PsstJoinRuleKind, membership: PsstMembershipKind) -> PsstCommunityChildAction {
        switch membership {
        case .joined: return .open
        case .knocked: return .pending
        case .banned: return .unavailable
        case .invited: return .join
        case .none: break
        }
        switch joinRule {
        case .publicJoin, .restricted, .knockRestricted: return .join
        case .knock: return .requestToJoin
        case .invite, .unknown: return .unavailable
        }
    }

    public var title: String? {
        switch self {
        case .open: communitiesTr("community_child_open")
        case .join: communitiesTr("community_child_join")
        case .requestToJoin: communitiesTr("community_child_request")
        case .pending: communitiesTr("community_child_pending")
        case .unavailable: nil
        }
    }
}

/// The community screen order: announcements first, then the joined rooms, then "other groups and channels".
public struct PsstCommunityLayout: Equatable, Sendable {
    public var announcements: PsstCommunityChild?
    public var joined: [PsstCommunityChild]
    public var others: [PsstCommunityChild]

    /// Keeps the hierarchy order inside each section; sub-spaces are left out (communities are one level deep).
    public init(children: [PsstCommunityChild], announcementsRoomID: String?) {
        var announcements: PsstCommunityChild?
        var joined: [PsstCommunityChild] = []
        var others: [PsstCommunityChild] = []
        var seen = Set<String>()
        for child in children where !child.isSpace && seen.insert(child.id).inserted {
            if child.id == announcementsRoomID {
                announcements = child
            } else if child.membership == .joined {
                joined.append(child)
            } else {
                others.append(child)
            }
        }
        self.announcements = announcements
        self.joined = joined
        self.others = others
    }

    /// The flat order for list screens.
    public var ordered: [PsstCommunityChild] { (announcements.map { [$0] } ?? []) + joined + others }

    /// Generic version for any row type (e.g. the app's space rooms): announcements, joined, others.
    public static func order<Row>(_ rows: [Row], id: (Row) -> String, isJoined: (Row) -> Bool, announcementsRoomID: String?) -> [Row] {
        let announcements = rows.filter { id($0) == announcementsRoomID }
        let rest = rows.filter { id($0) != announcementsRoomID }
        return announcements + rest.filter(isJoined) + rest.filter { !isJoined($0) }
    }
}

// MARK: - "Komunity" chat list filter

public struct PsstCommunityListItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var avatarURL: URL?
    /// Sum of the unread messages of its joined rooms.
    public var unreadCount: Int
    public var hasMentions: Bool

    public init(id: String, name: String, avatarURL: URL? = nil, unreadCount: Int = 0, hasMentions: Bool = false) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
        self.unreadCount = unreadCount
        self.hasMentions = hasMentions
    }

    /// Sum over the rooms of the community (each room counted once).
    public static func unreadSum(of roomIDs: Set<String>, unread: (String) -> Int) -> Int {
        roomIDs.reduce(0) { $0 + max(0, unread($1)) }
    }
}

@MainActor
public final class PsstCommunitiesListModel: ObservableObject {
    @Published public var items: [PsstCommunityListItem]
    /// Set by the app: opens the community screen.
    public var open: ((String) -> Void)?
    /// Set by the app: "Nová komunita".
    public var create: (() -> Void)?

    public init(items: [PsstCommunityListItem] = []) {
        self.items = items
    }

    public func update(_ items: [PsstCommunityListItem]) {
        let sorted = items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if sorted != self.items { self.items = sorted }
    }
}

/// Whether the chat list shows the "Komunity" filter (the list of communities instead of the rooms).
@MainActor
public final class PsstCommunitiesHome: ObservableObject {
    public static let shared = PsstCommunitiesHome()

    @Published public var isShowingCommunities = false
    public let list = PsstCommunitiesListModel()

    public init() { }
}

// MARK: - What this device knows

/// Communities seen on this device: the announcements channel of each space, the spaces whose announcements were
/// joined automatically once (so leaving the channel later is respected). Only room IDs (UserDefaults).
@MainActor
public final class PsstCommunitiesRegistry: ObservableObject {
    public static let shared = PsstCommunitiesRegistry(defaults: .standard)

    struct Stored: Codable, Equatable {
        var announcements: [String: String] = [:]
        var autoJoined: Set<String> = []
    }

    @Published private(set) var stored: Stored
    private let defaults: UserDefaults
    private let key = "psstCommunitiesRegistry.v1"

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key), let decoded = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = decoded
        } else {
            stored = Stored()
        }
    }

    public func announcementsRoomID(of spaceID: String) -> String? { stored.announcements[spaceID] }

    public func isCommunity(_ spaceID: String) -> Bool { stored.announcements[spaceID] != nil }

    /// The space whose announcements channel this room is.
    public func community(ofAnnouncements roomID: String) -> String? {
        stored.announcements.first { $0.value == roomID }?.key
    }

    public func markCommunity(_ spaceID: String, announcementsRoomID: String) {
        mutate { $0.announcements[spaceID] = announcementsRoomID }
    }

    /// Returns true the first time for a space: the caller then joins the announcements channel.
    public func shouldAutoJoinAnnouncements(of spaceID: String) -> Bool {
        guard !stored.autoJoined.contains(spaceID) else { return false }
        mutate { $0.autoJoined.insert(spaceID) }
        return true
    }

    private func mutate(_ change: (inout Stored) -> Void) {
        var copy = stored
        change(&copy)
        guard copy != stored else { return }
        stored = copy
        if let data = try? JSONEncoder().encode(copy) {
            defaults.set(data, forKey: key)
        }
    }
}
