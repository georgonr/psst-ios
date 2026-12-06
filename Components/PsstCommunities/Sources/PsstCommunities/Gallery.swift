// PSST (R-2701): simulator gallery — every new screen with mock data (no network), and the in-memory backend used by
// the gallery, previews and tests.
import Foundation
import PsstRooms
import SwiftUI

public enum PsstCommunitiesGallery {
    /// Kept alive: the view models hold their backend weakly.
    @MainActor private static let sharedMock = PsstCommunitiesMock()

    @MainActor
    public static var screens: [(id: String, title: String, view: AnyView)] {
        let mock = sharedMock
        return [
            ("communities-create", communitiesTr("community_create_title"), AnyView(PsstCommunityCreateView(model: PsstCommunityCreateViewModel(backend: mock, ownUserID: mock.ownUserID)) { })),
            ("communities-screen", communitiesTr("gallery_community_screen"), AnyView(mock.communityScreen())),
            ("communities-list", communitiesTr("gallery_communities_list"), AnyView(ScrollView { PsstCommunitiesListView(model: mock.listModel()) })),
            ("communities-members", communitiesTr("community_members_manage"), AnyView(PsstCommunityMembersView(model: mock.membersModel()) { })),
            ("communities-new-group", communitiesTr("community_group_title"), AnyView(PsstCommunityGroupCreateView(model: PsstCommunityGroupCreateViewModel(backend: mock, spaceID: "!space:psst.pro")) { })),
            ("communities-welcome-settings", communitiesTr("welcome_title"), AnyView(PsstWelcomeSettingsView(model: mock.welcomeModel()) { })),
            ("communities-welcome-card", communitiesTr("gallery_welcome_card"), AnyView(mock.welcomeCard())),
            ("communities-forwarded", communitiesTr("gallery_forwarded"), AnyView(mock.forwarded()))
        ]
    }
}

/// In-memory Matrix stand-in.
@MainActor
public final class PsstCommunitiesMock: PsstCommunityBackend, PsstCommunityModerationBackend, PsstWelcomeBackend {
    public let ownUserID = "@jana:psst.pro"
    public let registry = PsstCommunitiesRegistry(defaults: UserDefaults(suiteName: "psst.communities.gallery") ?? .standard)
    public let roomsRegistry = PsstRoomsRegistry(defaults: UserDefaults(suiteName: "psst.communities.gallery.rooms") ?? .standard)

    public private(set) var createdSpaces: [PsstSpaceCreationSpec] = []
    public private(set) var createdRooms: [PsstRoomCreationSpec] = []
    /// Every state event sent: (room, type, state key, content).
    public private(set) var sentStates: [(roomID: String, type: String, stateKey: String, json: String)] = []
    public private(set) var kicks: [(userID: String, roomID: String, reason: String)] = []
    public private(set) var levelChanges: [(userID: String, level: Int, roomID: String)] = []
    public private(set) var welcomeEvents: [String] = []
    public private(set) var uploads = 0

    public var failSpace = false
    public var failRoomCreation = false
    public var deniedStateRooms: Set<String> = []
    public var joinRules: [String: String] = [:]
    public var snapshots: [String: PsstPowerSnapshot] = [:]
    public var memberships: [String: [String: String]] = [:]
    private var counter = 0

    public init() { }

    // MARK: PsstCommunityBackend

    public func createSpace(_ spec: PsstSpaceCreationSpec) async -> String? {
        guard !failSpace else { return nil }
        createdSpaces.append(spec)
        counter += 1
        return "!space\(counter):psst.pro"
    }

    public func createRoom(_ spec: PsstRoomCreationSpec) async -> String? {
        guard !failRoomCreation else { return nil }
        createdRooms.append(spec)
        counter += 1
        return "!room\(counter):psst.pro"
    }

    public func sendState(roomID: String, eventType: String, contentJSON: String) async -> Bool {
        await sendState(roomID: roomID, eventType: eventType, stateKey: "", contentJSON: contentJSON)
    }

    public func sendState(roomID: String, eventType: String, stateKey: String, contentJSON: String) async -> Bool {
        guard !deniedStateRooms.contains(roomID) else { return false }
        sentStates.append((roomID, eventType, stateKey, contentJSON))
        return true
    }

    public func canSendState(roomID: String, eventType: String) async -> Bool { !deniedStateRooms.contains(roomID) }

    public func joinRule(of roomID: String) async -> String? { joinRules[roomID] }

    public func uploadImage(_ data: Data, mimeType: String) async -> String? {
        uploads += 1
        return "mxc://psst.pro/icon\(uploads)"
    }

    // MARK: PsstCommunityModerationBackend

    public func powerSnapshot(roomID: String) async -> PsstPowerSnapshot? { snapshots[roomID] }

    public func membership(of userID: String, in roomID: String) async -> String? { memberships[roomID]?[userID] }

    public func kick(_ userID: String, from roomID: String, reason: String) async -> Bool {
        kicks.append((userID, roomID, reason))
        memberships[roomID]?[userID] = "leave"
        return true
    }

    public func setPowerLevel(_ level: Int, for userID: String, in roomID: String) async -> Bool {
        levelChanges.append((userID, level, roomID))
        snapshots[roomID]?.users[userID] = level
        return true
    }

    // MARK: PsstWelcomeBackend

    public func sendWelcomeEvent(contentJSON: String) async -> String? {
        welcomeEvents.append(contentJSON)
        return "$welcome\(welcomeEvents.count)"
    }

    public func sendWelcomeState(contentJSON: String) async -> Bool {
        await sendState(roomID: "!room:psst.pro", eventType: PsstWelcomeEventType.welcome, stateKey: "", contentJSON: contentJSON)
    }

    // MARK: Gallery screens

    static let children = [
        PsstCommunityChild(id: "!ann", name: "Oznámenia", memberCount: 128, joinRule: .restricted, membership: .joined, isChannel: true),
        PsstCommunityChild(id: "!g1", name: "Rodičia 3.B", memberCount: 24, joinRule: .restricted, membership: .joined),
        PsstCommunityChild(id: "!g2", name: "Futbalový krúžok", memberCount: 12, joinRule: .restricted, membership: .none),
        PsstCommunityChild(id: "!g3", name: "Rada školy", memberCount: 7, joinRule: .knock, membership: .none),
        PsstCommunityChild(id: "!g4", name: "Školská jedáleň", memberCount: 3, joinRule: .knock, membership: .knocked, isChannel: true)
    ]

    func communityScreen() -> some View {
        let layout = PsstCommunityLayout(children: Self.children, announcementsRoomID: "!ann")
        return ScrollView {
            VStack(spacing: 0) {
                if let announcements = layout.announcements {
                    PsstCommunitySectionHeader(.announcements)
                    PsstCommunityChildRow(child: announcements) { _ in }.padding(.horizontal, 16)
                }
                PsstCommunitySectionHeader(.joined)
                ForEach(layout.joined) { PsstCommunityChildRow(child: $0) { _ in }.padding(.horizontal, 16).padding(.vertical, 6) }
                PsstCommunitySectionHeader(.others)
                ForEach(layout.others) { PsstCommunityChildRow(child: $0) { _ in }.padding(.horizontal, 16).padding(.vertical, 6) }
            }
        }
    }

    func listModel() -> PsstCommunitiesListModel {
        let model = PsstCommunitiesListModel()
        model.update([PsstCommunityListItem(id: "!s1", name: "ZŠ Hlavná", unreadCount: 5),
                      PsstCommunityListItem(id: "!s2", name: "Bytový dom Dlhá 12", unreadCount: 0),
                      PsstCommunityListItem(id: "!s3", name: "Hasiči Senec", unreadCount: 2, hasMentions: true)])
        model.create = { }
        return model
    }

    func membersModel() -> PsstCommunityMembersModel {
        let model = PsstCommunityMembersModel(space: PsstCommunityRoomRef(id: "!space", name: "ZŠ Hlavná"),
                                              members: [PsstCommunityMember(userID: ownUserID, displayName: "Jana", powerLevel: 100, isSelf: true),
                                                        PsstCommunityMember(userID: "@peter:psst.pro", displayName: "Peter", powerLevel: 100, isSelf: false),
                                                        PsstCommunityMember(userID: "@eva:psst.pro", displayName: "Eva", powerLevel: 0, isSelf: false),
                                                        PsstCommunityMember(userID: "@milan:psst.pro", displayName: nil, powerLevel: 0, isSelf: false)],
                                              canManage: true)
        model.backend = self
        return model
    }

    func welcomeModel() -> PsstWelcomeSettingsModel {
        let model = PsstWelcomeSettingsModel(text: "Vitajte v komunite ZŠ Hlavná! Pravidlá nájdete v Oznámeniach.",
                                             state: PsstWelcomeState(enabled: true, eventID: "$w"), isCommunity: true)
        model.backend = self
        return model
    }

    func welcomeCard() -> some View {
        VStack {
            PsstWelcomeCard(body: "Vitajte v komunite ZŠ Hlavná! Pravidlá nájdete v Oznámeniach.") { }
            Spacer()
        }
    }

    func forwarded() -> some View {
        VStack(alignment: .leading, spacing: 4) {
            PsstForwardedFromLabel(channelName: "Mestský úrad") { }
            Text(verbatim: "Zajtra od 8:00 do 12:00 nepôjde voda na Hlavnej ulici.")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.12)))
        .padding()
    }
}
