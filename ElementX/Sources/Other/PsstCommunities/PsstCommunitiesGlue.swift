//
// PSST (R-2701): psst 27.01 — communities (Komunity), the welcome message and forwarding a channel post with its source:
// the Matrix SDK side.
//
// All logic, codecs, view models and views live in Components/PsstCommunities (tested with `swift test`). This file
// adapts the app's client / room proxies to the package protocols and hooks into Element X's spaces screens:
//   PsstCommunitiesSDKBackend     space / room creation, state with state keys, power levels, kicks
//   PsstCommunitiesRouter         "Nová komunita" sheet (Spaces tab, "Komunity" filter of the chat list)
//   PsstCommunitySpaceSession     one per community screen (SpaceScreen): announcements first, invite link /c/,
//                                 auto-join of the announcements channel, new channel / group, admins, removal, welcome
//   PsstCommunitiesHomeFeeder     the "Komunity" filter: joined spaces with the unread sum of their rooms
//   PsstWelcomeRoomController     one per open room: the welcome card, hidden welcome events, re-posts after joins
//   PsstWelcomeSDKBackend         sending the welcome event + state
//   PsstForwardingGlue            forwarded channel posts keep their source; "Preposlané z …" line
// See DECISIONS R-2701.
//

import Combine
import Foundation
import MatrixRustSDK
import PsstCommunities
import PsstOrganize
import PsstRooms
import SwiftUI

/// State events with a state key and member state (implemented by `JoinedRoomProxy`).
protocol PsstRoomKeyedStateAccess: AnyObject {
    func psstSendStateEvent(eventType: String, stateKey: String, contentJSON: String) async -> Bool
    func psstLocalStateEvent(eventType: String, stateKey: String) async -> (contentJSON: String, timestamp: UInt64)?
    func psstSubscribeToMessageLikeEvents(eventType: String,
                                          onEvent: @escaping @Sendable (_ eventID: String, _ senderID: String, _ timestamp: UInt64, _ contentJSON: String) -> Void) -> TaskHandle
}

// MARK: - SDK backend

@MainActor
final class PsstCommunitiesSDKBackend: PsstCommunityBackend, PsstCommunityModerationBackend {
    private let clientProxy: ClientProxyProtocol
    private let channelCreator: PsstChannelSDKCreator

    init(clientProxy: ClientProxyProtocol) {
        self.clientProxy = clientProxy
        channelCreator = PsstChannelSDKCreator(clientProxy: clientProxy)
    }

    var ownUserID: String { clientProxy.userID }

    var serverName: String { PsstRoomsText.serverName(ofUserID: clientProxy.userID) ?? "psst.pro" }

    // MARK: PsstCommunityBackend

    func createRoom(_ spec: PsstRoomCreationSpec) async -> String? {
        await channelCreator.createRoom(spec)
    }

    /// The space of spec R-2701 §A. `users` stays empty: the server then gives the creator 100 (and room version 12
    /// creators may not be listed at all).
    func createSpace(_ spec: PsstSpaceCreationSpec) async -> String? {
        let parameters = CreateRoomParameters(name: spec.name,
                                              topic: spec.topic,
                                              isEncrypted: spec.isEncrypted,
                                              isDirect: false,
                                              visibility: .private, // never listed in the room directory
                                              preset: .privateChat,
                                              userIDs: [],
                                              avatarURL: spec.avatarURL.flatMap(URL.init(string:)),
                                              powerLevelContentOverride: PowerLevels(usersDefault: nil,
                                                                                     eventsDefault: spec.eventsDefault,
                                                                                     stateDefault: spec.stateDefault,
                                                                                     ban: spec.ban,
                                                                                     kick: spec.kick,
                                                                                     redact: spec.redact,
                                                                                     invite: spec.invite,
                                                                                     notifications: nil,
                                                                                     users: [:],
                                                                                     events: [:]),
                                              joinRuleOverride: spec.joinRule == .anyoneWithLink ? .public : .knock,
                                              historyVisibilityOverride: .shared,
                                              aliasLocalPart: nil,
                                              isSpace: true)
        switch await clientProxy.createRoom(parameters) {
        case .success(let roomID):
            return roomID
        case .failure(let error):
            MXLog.error("PSST: community space creation failed: \(error)")
            return nil
        }
    }

    func sendState(roomID: String, eventType: String, contentJSON: String) async -> Bool {
        await sendState(roomID: roomID, eventType: eventType, stateKey: "", contentJSON: contentJSON)
    }

    func sendState(roomID: String, eventType: String, stateKey: String, contentJSON: String) async -> Bool {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID),
              let room = proxy as? PsstRoomKeyedStateAccess else {
            return false
        }
        return await room.psstSendStateEvent(eventType: eventType, stateKey: stateKey, contentJSON: contentJSON)
    }

    func canSendState(roomID: String, eventType: String) async -> Bool {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID) else { return false }
        return proxy.infoPublisher.value.powerLevels?.canOwnUser(sendStateEvent: stateEventTypeFromString(s: eventType)) ?? false
    }

    func joinRule(of roomID: String) async -> String? {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID) else { return nil }
        return switch proxy.infoPublisher.value.joinRule {
        case .public: "public"
        case .invite: "invite"
        case .knock: "knock"
        case .restricted: "restricted"
        case .knockRestricted: "knock_restricted"
        case .custom(let rawValue): rawValue
        case .none: nil
        }
    }

    func uploadImage(_ data: Data, mimeType: String) async -> String? {
        let url = URL.temporaryDirectory.appendingPathComponent("psst-community-icon-\(UUID().uuidString)")
        do {
            try data.write(to: url)
        } catch {
            MXLog.error("PSST: could not store the community icon: \(error)")
            return nil
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let info = FileInfo(mimetype: mimeType, size: UInt64(data.count), thumbnailInfo: nil, thumbnailSource: nil)
        switch await clientProxy.uploadMedia(.file(fileURL: url, fileInfo: info)) {
        case .success(let mxc):
            return mxc
        case .failure(let error):
            MXLog.error("PSST: community icon upload failed: \(error)")
            return nil
        }
    }

    // MARK: PsstCommunityModerationBackend

    func powerSnapshot(roomID: String) async -> PsstPowerSnapshot? {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID),
              let levels = proxy.infoPublisher.value.powerLevels else {
            return nil
        }
        let info = proxy.infoPublisher.value
        var users: [String: Int] = [:]
        for (userID, level) in levels.userPowerLevels {
            users[userID] = Int(clamping: level)
        }
        return PsstPowerSnapshot(ownUserID: clientProxy.userID,
                                 users: users,
                                 usersDefault: Int(clamping: levels.values.usersDefault),
                                 kick: Int(clamping: levels.values.kick),
                                 // Only the own permission is known: 0 = allowed, max = not allowed.
                                 powerLevelsEventLevel: levels.canOwnUserEditRolesAndPermissions() ? 0 : Int.max,
                                 creators: Set(info.creators))
    }

    func membership(of userID: String, in roomID: String) async -> String? {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID),
              case .success(let member) = await proxy.getMember(userID: userID) else {
            return nil
        }
        return switch member.membership {
        case .join: "join"
        case .invite: "invite"
        case .knock: "knock"
        case .leave: "leave"
        case .ban: "ban"
        case .custom(let value): value
        }
    }

    func kick(_ userID: String, from roomID: String, reason: String) async -> Bool {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID) else { return false }
        if case .success = await proxy.kickUser(userID, reason: reason) { return true }
        return false
    }

    func setPowerLevel(_ level: Int, for userID: String, in roomID: String) async -> Bool {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID) else { return false }
        if case .success = await proxy.updatePowerLevelsForUsers([(userID: userID, powerLevel: Int64(level))]) { return true }
        return false
    }
}

// MARK: - "Nová komunita"

@MainActor
final class PsstCommunitiesRouter {
    static let shared = PsstCommunitiesRouter()

    private var clientProxy: ClientProxyProtocol?
    private weak var chatsSplitCoordinator: NavigationSplitCoordinator?
    private var openSpaceInChats: ((String) -> Void)?

    /// Called by HomeScreenViewModel (the chats tab) with the way to open a community there.
    func register(clientProxy: ClientProxyProtocol, openSpace: @escaping (String) -> Void) {
        self.clientProxy = clientProxy
        openSpaceInChats = openSpace
    }

    /// Called by ChatsTabFlowCoordinator, which owns the split coordinator the sheet is shown on.
    func register(chatsSplitCoordinator: NavigationSplitCoordinator) {
        self.chatsSplitCoordinator = chatsSplitCoordinator
    }

    /// The creation sheet on `coordinator`; `onFinish` runs once when the sheet is gone, with the new space ID (nil
    /// when cancelled or swiped away).
    func presentCreateCommunity(on coordinator: NavigationSplitCoordinator?, clientProxy: ClientProxyProtocol? = nil,
                                onFinish: @escaping (String?) -> Void) {
        guard let coordinator = coordinator ?? chatsSplitCoordinator, let clientProxy = clientProxy ?? self.clientProxy else {
            MXLog.error("PSST: new community requested before the chats tab registered")
            return
        }
        var createdSpaceID: String?
        let backend = PsstCommunitiesSDKBackend(clientProxy: clientProxy)
        let sheet = PsstCommunityCreateCoordinator(backend: backend, ownUserID: clientProxy.userID) { [weak coordinator] spaceID in
            createdSpaceID = spaceID
            coordinator?.setSheetCoordinator(nil)
        }
        coordinator.setSheetCoordinator(sheet) { onFinish(createdSpaceID) }
    }

    /// From the "Komunity" filter: create, then open the community in the chats tab.
    func createFromChats() {
        presentCreateCommunity(on: nil) { [weak self] spaceID in
            if let spaceID { self?.openSpaceInChats?(spaceID) }
        }
    }
}

final class PsstCommunityCreateCoordinator: CoordinatorProtocol {
    private let backend: PsstCommunitiesSDKBackend
    private let model: PsstCommunityCreateViewModel
    private let onFinish: (String?) -> Void

    @MainActor
    init(backend: PsstCommunitiesSDKBackend, ownUserID: String, onFinish: @escaping (String?) -> Void) {
        self.backend = backend
        self.onFinish = onFinish
        model = PsstCommunityCreateViewModel(backend: backend, ownUserID: ownUserID)
        model.onCreated = { community in onFinish(community.spaceID) }
    }

    func toPresentable() -> AnyView {
        AnyView(PsstCommunityCreateView(model: model) { [onFinish] in onFinish(nil) })
    }
}

// MARK: - Community screen (SpaceScreen)

@MainActor
final class PsstCommunitySpaceSession: ObservableObject {
    enum Sheet: Identifiable {
        case newChannel(PsstChannelCreateViewModel)
        case newGroup(PsstCommunityGroupCreateViewModel)
        case members(PsstCommunityMembersModel)
        case welcome(PsstWelcomeSettingsModel)

        var id: String {
            switch self {
            case .newChannel: "channel"
            case .newGroup: "group"
            case .members: "members"
            case .welcome: "welcome"
            }
        }
    }

    @Published private(set) var announcementsRoomID: String?
    /// PL 100 in the space (manages children, admins, the welcome).
    @Published private(set) var isAdmin = false
    @Published private(set) var link: URL?
    @Published var sheet: Sheet?
    @Published var toast: String?

    let spaceID: String
    /// Set by SpaceScreenViewModel: the rooms of the space as listed now, and a reload of that list.
    var currentRooms: () -> [SpaceServiceRoom] = { [] }
    var reloadRooms: (() -> Void)?
    var openRoom: ((String) -> Void)?

    private let clientProxy: ClientProxyProtocol
    private let backend: PsstCommunitiesSDKBackend
    private var welcomeBackend: PsstWelcomeSDKBackend?

    init(spaceID: String, clientProxy: ClientProxyProtocol) {
        self.spaceID = spaceID
        self.clientProxy = clientProxy
        backend = PsstCommunitiesSDKBackend(clientProxy: clientProxy)
        announcementsRoomID = PsstCommunitiesRegistry.shared.announcementsRoomID(of: spaceID)
        Task { await load() }
    }

    var isCommunity: Bool { announcementsRoomID != nil }

    private func load() async {
        guard case .joined(let space) = await clientProxy.roomForIdentifier(spaceID) else { return }
        let info = space.infoPublisher.value
        link = PsstCommunitySpecs.inviteLink(spaceID: spaceID, canonicalAlias: info.canonicalAlias, serverName: backend.serverName)
            .flatMap(URL.init(string:))
        isAdmin = (info.powerLevels?.canOwnUser(sendStateEvent: .spaceChild) ?? false)
            && (info.powerLevels?.canOwnUserEditRolesAndPermissions() ?? false)

        guard let room = space as? PsstRoomStateAccess,
              let state = PsstCommunityState(json: await PsstRoomsState.read(PsstCommunityEventType.community, room: room)),
              let announcements = state.announcementsRoomID else {
            return
        }
        PsstCommunitiesRegistry.shared.markCommunity(spaceID, announcementsRoomID: announcements)
        announcementsRoomID = announcements
        await autoJoinAnnouncements(announcements)
    }

    /// Joining a community joins its announcements channel too (restricted to the space, so it works) — once per
    /// device, so a member who leaves the channel later stays out.
    private func autoJoinAnnouncements(_ roomID: String) async {
        if case .joined = await clientProxy.roomForIdentifier(roomID) { return }
        guard PsstCommunitiesRegistry.shared.shouldAutoJoinAnnouncements(of: spaceID) else { return }
        let via = currentRooms().first { $0.id == roomID }?.via ?? [backend.serverName]
        if case .success = await clientProxy.joinRoom(roomID, via: via.isEmpty ? [backend.serverName] : via) {
            reloadRooms?()
        } else {
            MXLog.warning("PSST: could not join the announcements channel of a community")
        }
    }

    // MARK: Actions

    func copyLink() {
        guard let link else { return }
        UIPasteboard.general.string = link.absoluteString
        toast = communitiesTr("community_link_copied")
    }

    func newChannel() {
        let model = PsstChannelCreateViewModel(creator: backend, ownUserID: backend.ownUserID)
        model.communitySpaceID = spaceID
        model.onCreated = { [weak self] channel in
            guard let self else { return }
            Task {
                _ = await PsstCommunityChildren.link(roomID: channel.channelRoomID, spaceID: self.spaceID, backend: self.backend)
                self.sheet = nil
                self.reloadRooms?()
                self.openRoom?(channel.channelRoomID)
            }
        }
        sheet = .newChannel(model)
    }

    func newGroup() {
        let model = PsstCommunityGroupCreateViewModel(backend: backend, spaceID: spaceID)
        model.onCreated = { [weak self] roomID in
            self?.sheet = nil
            self?.reloadRooms?()
            self?.openRoom?(roomID)
        }
        sheet = .newGroup(model)
    }

    func manageMembers() async {
        guard case .joined(let space) = await clientProxy.roomForIdentifier(spaceID) else { return }
        await space.updateMembers()
        let model = PsstCommunityMembersModel(space: PsstCommunityRoomRef(id: spaceID, name: space.infoPublisher.value.displayName ?? spaceID),
                                              members: Self.members(of: space), canManage: isAdmin)
        model.backend = backend
        model.children = { [weak self] in self?.childRooms() ?? [] }
        model.reload = { [weak model] in
            await space.updateMembers()
            model?.members = Self.members(of: space)
        }
        sheet = .members(model)
    }

    func editWelcome() async {
        guard let announcements = announcementsRoomID,
              case .joined(let room) = await clientProxy.roomForIdentifier(announcements) else { return }
        let state = await PsstWelcomeRoomController.readState(room)
        let model = PsstWelcomeSettingsModel(text: PsstWelcomeRoomController.latestBodies[announcements] ?? "", state: state, isCommunity: true)
        let backend = PsstWelcomeSDKBackend(roomProxy: room)
        welcomeBackend = backend
        model.backend = backend
        model.onSaved = { [weak self] in self?.sheet = nil }
        sheet = .welcome(model)
    }

    /// The community's rooms the user is in, with the discussion rooms of its channels.
    private func childRooms() -> [PsstCommunityRoomRef] {
        var rooms: [PsstCommunityRoomRef] = []
        for room in currentRooms() where !room.isSpace && room.state == .joined {
            rooms.append(PsstCommunityRoomRef(id: room.id, name: room.name))
            if let discussion = PsstRoomsRegistry.shared.channelState(room.id)?.discussionRoomID {
                rooms.append(PsstCommunityRoomRef(id: discussion, name: roomsTr("channel_discussion_room_name", room.name)))
            }
        }
        return rooms
    }

    private static func members(of space: JoinedRoomProxyProtocol) -> [PsstCommunityMember] {
        space.membersPublisher.value
            .filter { $0.membership == .join }
            .map { member in
                let level: Int = switch member.powerLevel {
                case .infinite: PsstCommunitySpecs.adminLevel
                case .value(let value): value
                }
                return PsstCommunityMember(userID: member.userID, displayName: member.displayName, powerLevel: level,
                                           isSelf: member.userID == space.ownUserID)
            }
    }

    // MARK: Room order

    /// Announcements first, then the joined rooms, then the others (hierarchy order inside each part).
    func ordered(_ rooms: [SpaceServiceRoom]) -> [SpaceServiceRoom] {
        guard let announcementsRoomID else { return rooms }
        return PsstCommunityLayout.order(rooms, id: \.id, isJoined: { $0.state == .joined }, announcementsRoomID: announcementsRoomID)
    }

    /// The section header shown above `room` in the ordered list, if any.
    func header(before room: SpaceServiceRoom, in ordered: [SpaceServiceRoom]) -> PsstCommunitySectionHeader.Kind? {
        guard let announcementsRoomID, !room.isSpace, let index = ordered.firstIndex(where: { $0.id == room.id }) else { return nil }
        let kind: PsstCommunitySectionHeader.Kind = room.id == announcementsRoomID ? .announcements : room.state == .joined ? .joined : .others
        guard index > 0 else { return kind }
        let previous = ordered[index - 1]
        let previousKind: PsstCommunitySectionHeader.Kind = previous.id == announcementsRoomID ? .announcements : previous.state == .joined ? .joined : .others
        return previousKind == kind ? nil : kind
    }
}

/// The psst parts of the community screen: section headers, the sheets and the toast.
struct PsstCommunitySpaceSheets: ViewModifier {
    @ObservedObject var session: PsstCommunitySpaceSession

    func body(content: Content) -> some View {
        content
            .sheet(item: $session.sheet) { sheet in
                switch sheet {
                case .newChannel(let model):
                    PsstChannelCreateView(model: model) { session.sheet = nil }
                case .newGroup(let model):
                    PsstCommunityGroupCreateView(model: model) { session.sheet = nil }
                case .members(let model):
                    PsstCommunityMembersView(model: model) { session.sheet = nil }
                case .welcome(let model):
                    PsstWelcomeSettingsView(model: model) { session.sheet = nil }
                }
            }
            .alert(session.toast ?? "", isPresented: Binding(get: { session.toast != nil }, set: { if !$0 { session.toast = nil } })) {
                Button(communitiesTr("action_ok")) { session.toast = nil }
            }
    }
}

extension View {
    /// PSST (R-2701): the community sheets and toast, when the screen has a psst community session.
    @ViewBuilder
    func psstCommunitySheets(_ session: PsstCommunitySpaceSession?) -> some View {
        if let session {
            modifier(PsstCommunitySpaceSheets(session: session))
        } else {
            self
        }
    }
}

/// The psst items of the community screen's "…" menu.
struct PsstCommunitySpaceMenuItems: View {
    @ObservedObject var session: PsstCommunitySpaceSession

    var body: some View {
        if session.link != nil {
            Button { session.copyLink() } label: {
                Label(communitiesTr("community_copy_link"), systemImage: "link")
            }
        }
        if session.isAdmin {
            Button { session.newChannel() } label: {
                Label(communitiesTr("community_new_channel"), systemImage: "megaphone")
            }
            Button { session.newGroup() } label: {
                Label(communitiesTr("community_new_group"), systemImage: "bubble.left.and.bubble.right")
            }
        }
        if session.isCommunity {
            Button { Task { await session.manageMembers() } } label: {
                Label(session.isAdmin ? communitiesTr("community_members_manage") : communitiesTr("community_admins"), systemImage: "person.badge.shield.checkmark")
            }
            if session.isAdmin {
                Button { Task { await session.editWelcome() } } label: {
                    Label(communitiesTr("community_welcome"), systemImage: "hand.wave")
                }
            }
        }
    }
}

/// A child row's button in a community: "Pridať sa", "Požiadať o vstup", "Žiadosť odoslaná" (SpaceRoomCell).
enum PsstCommunityChildButtons {
    static func action(for room: SpaceServiceRoom) -> PsstCommunityChildAction {
        let joinRule: PsstJoinRuleKind = switch room.joinRule {
        case .public: .publicJoin
        case .restricted: .restricted
        case .knock: .knock
        case .knockRestricted: .knockRestricted
        case .invite: .invite
        case .custom, .none: .unknown
        }
        var membership = PsstMembershipKind.none
        if room.state == .joined {
            membership = .joined
        } else if room.state == .invited {
            membership = .invited
        } else if room.state == .knocked {
            membership = .knocked
        } else if room.state == .banned {
            membership = .banned
        }
        return PsstCommunityChildAction.for(joinRule: joinRule, membership: membership)
    }
}

// MARK: - "Add existing groups and channels": open invite-only rooms to the community

enum PsstCommunityAddOptions {
    static let openToMembersKey = "psstCommunities.openToMembers"

    static var openToMembers: Bool {
        UserDefaults.standard.object(forKey: openToMembersKey) as? Bool ?? true
    }

    /// After Element X added the child: the parent link (when allowed) and, if on, `invite` → `restricted` to the space.
    @MainActor
    static func afterAdding(roomID: String, to spaceID: String, clientProxy: ClientProxyProtocol) async {
        let backend = PsstCommunitiesSDKBackend(clientProxy: clientProxy)
        _ = await PsstCommunityChildren.linkParentAndOpen(roomID: roomID, spaceID: spaceID, openToMembers: openToMembers, backend: backend)
    }
}

/// "Sprístupniť členom komunity" (default on) in Element X's add-rooms screen.
struct PsstCommunityOpenToMembersSection: View {
    @AppStorage(PsstCommunityAddOptions.openToMembersKey) private var openToMembers = true

    var body: some View {
        Section {
            Toggle(communitiesTr("community_open_to_members"), isOn: $openToMembers)
        } footer: {
            Text(communitiesTr("community_open_to_members_footer"))
        }
    }
}

// MARK: - "Komunity" filter of the chat list

@MainActor
final class PsstCommunitiesHomeFeeder {
    static let shared = PsstCommunitiesHomeFeeder()

    private var cancellables = Set<AnyCancellable>()
    private var clientProxy: ClientProxyProtocol?

    /// Called by HomeScreenViewModel. `roomListChanges` fires whenever room summaries change (unread counts).
    func start(clientProxy: ClientProxyProtocol, roomListChanges: AnyPublisher<Void, Never>, openSpace: @escaping (String) -> Void) {
        cancellables.removeAll()
        self.clientProxy = clientProxy
        let list = PsstCommunitiesHome.shared.list
        list.open = openSpace
        list.create = { PsstCommunitiesRouter.shared.createFromChats() }
        PsstCommunitiesRouter.shared.register(clientProxy: clientProxy, openSpace: openSpace)

        let spaceService = clientProxy.spaceService
        spaceService.topLevelSpacesPublisher
            .map { _ in () }
            .merge(with: spaceService.spaceFilterPublisher.map { _ in () }, roomListChanges)
            .throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.update() }
            .store(in: &cancellables)
        update()
    }

    private func update() {
        guard let clientProxy else { return }
        let spaceService = clientProxy.spaceService
        let descendants = Dictionary(spaceService.spaceFilterPublisher.value.map { ($0.room.id, $0.descendants) }) { first, _ in first }
        let joinedSpaces = spaceService.topLevelSpacesPublisher.value.filter { $0.state == .joined }
        // PSST (R-2701-IOS C): the „Kanály“ tab lists only the channels outside my communities.
        let communityRoomIDs = joinedSpaces.reduce(into: Set<String>()) { ids, space in ids.formUnion(descendants[space.id] ?? []) }
        if PsstChannelsTabModel.shared.communityRoomIDs != communityRoomIDs {
            PsstChannelsTabModel.shared.communityRoomIDs = communityRoomIDs
        }
        let items = joinedSpaces
            .map { space -> PsstCommunityListItem in
                let rooms = descendants[space.id] ?? []
                var hasMentions = false
                let unread = PsstCommunityListItem.unreadSum(of: rooms) { roomID in
                    guard let summary = clientProxy.roomSummaryForIdentifier(roomID) else { return 0 }
                    if summary.hasUnreadMentions { hasMentions = true }
                    return Int(summary.unreadMessagesCount)
                }
                return PsstCommunityListItem(id: space.id, name: space.name, avatarURL: space.avatarURL, unreadCount: unread, hasMentions: hasMentions)
            }
        PsstCommunitiesHome.shared.list.update(items)
    }
}

// MARK: - Welcome message

@MainActor
final class PsstWelcomeSDKBackend: PsstWelcomeBackend {
    private let roomProxy: JoinedRoomProxyProtocol

    init(roomProxy: JoinedRoomProxyProtocol) {
        self.roomProxy = roomProxy
    }

    func sendWelcomeEvent(contentJSON: String) async -> String? {
        guard let sender = roomProxy as? PsstRoomRawEventSending else { return nil }
        // Encrypted like every event of the room (sendRaw encrypts in E2EE rooms).
        let eventID = await sender.psstSendRawReturningEventID(eventType: PsstWelcomeEventType.welcome, contentJSON: contentJSON)
        if eventID != nil, let content = PsstWelcomeContent(eventJSON: contentJSON) {
            PsstWelcomeRoomController.latestBodies[roomProxy.id] = content.body
        }
        return eventID
    }

    func sendWelcomeState(contentJSON: String) async -> Bool {
        guard let room = roomProxy as? PsstRoomStateAccess else { return false }
        if case .success = await room.psstSendStateEvent(eventType: PsstWelcomeEventType.welcome, contentJSON: contentJSON) { return true }
        return false
    }
}

/// One per open room: finds welcome events (timeline history and live, decrypted), shows the card to new members and
/// re-posts the welcome after joins when the own PL ≥ 50.
@MainActor
final class PsstWelcomeRoomController: ObservableObject {
    /// The newest decrypted welcome text per room, in memory only (prefills the settings).
    static var latestBodies: [String: String] = [:]

    @Published private(set) var card: PsstWelcomeEvent?

    private let roomProxy: JoinedRoomProxyProtocol
    private var state: PsstWelcomeState?
    private var stateTimestamp: Date?
    private var ownJoinedAt: Date?
    private var timelineWelcomes: [PsstWelcomeEvent] = []
    private var liveWelcomes: [PsstWelcomeEvent] = []
    private var joins: [PsstMemberJoin] = []
    private var cancellables = Set<AnyCancellable>()
    // periphery:ignore - kept alive for the SDK subscriptions
    private var subscriptions: [TaskHandle] = []
    private var repostTask: Task<Void, Never>?

    init(roomProxy: JoinedRoomProxyProtocol) {
        self.roomProxy = roomProxy
        Task { await start() }
    }

    func stop() {
        cancellables.removeAll()
        subscriptions.removeAll()
        repostTask?.cancel()
        repostTask = nil
    }

    func dismissCard() {
        PsstWelcomeStore.shared.dismiss(roomProxy.id)
        card = nil
    }

    static func readState(_ room: JoinedRoomProxyProtocol) async -> PsstWelcomeState? {
        guard let access = room as? PsstRoomStateAccess else { return nil }
        return PsstWelcomeState(json: await PsstRoomsState.read(PsstWelcomeEventType.welcome, room: access))
    }

    private func start() async {
        state = await Self.readState(roomProxy)
        if let access = roomProxy as? PsstRoomStateAccess {
            stateTimestamp = await access.psstLocalStateEvents(eventType: PsstWelcomeEventType.welcome)
                .map(\.timestamp).max().map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
        }
        if let keyed = roomProxy as? PsstRoomKeyedStateAccess {
            if let member = await keyed.psstLocalStateEvent(eventType: PsstCommunityEventType.member, stateKey: roomProxy.ownUserID), member.timestamp > 0 {
                ownJoinedAt = Date(timeIntervalSince1970: TimeInterval(member.timestamp) / 1000)
            }
            let roomID = roomProxy.id
            subscriptions.append(keyed.psstSubscribeToMessageLikeEvents(eventType: PsstWelcomeEventType.welcome) { [weak self] eventID, senderID, timestamp, contentJSON in
                guard let content = PsstWelcomeContent(eventJSON: contentJSON) else { return }
                let event = PsstWelcomeEvent(eventID: eventID, senderID: senderID,
                                             timestamp: Date(timeIntervalSince1970: TimeInterval(timestamp) / 1000), content: content)
                Task { @MainActor in
                    guard let self, self.roomProxy.id == roomID else { return }
                    self.liveWelcomes.removeAll { $0.eventID == event.eventID }
                    self.liveWelcomes.append(event)
                    self.evaluate()
                }
            })
        }

        let timeline = roomProxy.timeline
        timeline.timelineItemProvider.updatePublisher
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] items, _ in self?.scan(items) }
            .store(in: &cancellables)
        scan(timeline.timelineItemProvider.itemProxies)
    }

    private func scan(_ items: [TimelineItemProxy]) {
        let found = PsstWelcomeTimelineMapping.scan(items)
        timelineWelcomes = found.welcomes
        joins = found.joins
        evaluate()
    }

    private var welcomes: [PsstWelcomeEvent] {
        var byID: [String: PsstWelcomeEvent] = [:]
        for event in timelineWelcomes + liveWelcomes { byID[event.eventID] = event }
        return Array(byID.values)
    }

    private func evaluate() {
        let welcomes = welcomes
        if let newest = welcomes.max(by: { $0.timestamp < $1.timestamp }) {
            Self.latestBodies[roomProxy.id] = newest.content.body
        }
        card = PsstWelcomeDisplay.card(events: welcomes, ownJoinedAt: ownJoinedAt, state: state,
                                       isDismissed: PsstWelcomeStore.shared.isDismissed(roomProxy.id))
        scheduleRepostIfDue()
    }

    private var ownLevel: Int {
        let info = roomProxy.infoPublisher.value
        if info.creators.contains(roomProxy.ownUserID) { return Int.max }
        guard let levels = info.powerLevels else { return 0 }
        return Int(clamping: levels.userPowerLevels[roomProxy.ownUserID] ?? levels.values.usersDefault)
    }

    private func isRepostDue(now: Date) -> Bool {
        let latestWelcomeAt = (welcomes.map(\.timestamp) + [stateTimestamp].compactMap { $0 }).max()
        return PsstWelcomeRepost.isDue(state: state, ownLevel: ownLevel, ownUserID: roomProxy.ownUserID, joins: joins,
                                       latestWelcomeAt: latestWelcomeAt, lastRepostAt: PsstWelcomeStore.shared.lastRepost(in: roomProxy.id), now: now)
    }

    /// Waits a random 5–60 s, checks again (another admin may have re-posted meanwhile), then re-posts.
    private func scheduleRepostIfDue() {
        guard repostTask == nil, isRepostDue(now: .now) else { return }
        var generator = SystemRandomNumberGenerator()
        let delay = PsstWelcomeRepost.randomDelay(using: &generator)
        repostTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            defer { self.repostTask = nil }
            self.state = await Self.readState(self.roomProxy)
            self.scan(self.roomProxy.timeline.timelineItemProvider.itemProxies)
            guard self.isRepostDue(now: .now), let state = self.state,
                  let content = PsstWelcomeRepost.repostContent(state: state, events: self.welcomes),
                  let sender = self.roomProxy as? PsstRoomRawEventSending else {
                return
            }
            if await sender.psstSendRawReturningEventID(eventType: PsstWelcomeEventType.welcome, contentJSON: content.json) != nil {
                PsstWelcomeStore.shared.recordRepost(in: self.roomProxy.id, at: .now)
            }
        }
    }
}

nonisolated enum PsstWelcomeTimelineMapping {
    /// Welcome events (custom message-like events, hidden by the item factory) and joins of members in a timeline.
    static func scan(_ items: [TimelineItemProxy]) -> (welcomes: [PsstWelcomeEvent], joins: [PsstMemberJoin]) {
        var welcomes: [PsstWelcomeEvent] = []
        var joins: [PsstMemberJoin] = []
        for item in items {
            guard case .event(let proxy) = item else { continue }
            switch proxy.content {
            case .msgLike(let msgLike):
                guard case .other = msgLike.kind, let eventID = proxy.id.eventID else { continue }
                let json = proxy.debugInfo.originalJSON
                guard let json, json.contains(PsstWelcomeEventType.welcome), let content = PsstWelcomeContent(eventJSON: json) else { continue }
                welcomes.append(PsstWelcomeEvent(eventID: eventID, senderID: proxy.sender.id, timestamp: proxy.timestamp, content: content))
            case .roomMembership(let userID, _, let change, _):
                if change == .joined || change == .invitationAccepted || change == .knockAccepted {
                    joins.append(PsstMemberJoin(userID: userID, timestamp: proxy.timestamp))
                }
            default:
                continue
            }
        }
        return (welcomes, joins)
    }
}

/// The welcome card above the timeline.
struct PsstWelcomeCardHost: View {
    @ObservedObject var controller: PsstWelcomeRoomController

    var body: some View {
        if let card = controller.card {
            PsstWelcomeCard(body: card.content.body) { controller.dismissCard() }
        }
    }
}

/// "Uvítacia správa" in the room details of a group or channel (admins only).
@MainActor
final class PsstWelcomeDetailsModel: ObservableObject {
    @Published private(set) var canEdit = false
    @Published var settings: PsstWelcomeSettingsModel?

    private let roomProxy: JoinedRoomProxyProtocol
    private var backend: PsstWelcomeSDKBackend?

    init(roomProxy: JoinedRoomProxyProtocol) {
        self.roomProxy = roomProxy
        let info = roomProxy.infoPublisher.value
        canEdit = !info.isDirect && !info.isSpace
            && (info.powerLevels?.canOwnUser(sendStateEvent: stateEventTypeFromString(s: PsstWelcomeEventType.welcome)) ?? false)
    }

    func open() async {
        let state = await PsstWelcomeRoomController.readState(roomProxy)
        let model = PsstWelcomeSettingsModel(text: PsstWelcomeRoomController.latestBodies[roomProxy.id] ?? "", state: state)
        let backend = PsstWelcomeSDKBackend(roomProxy: roomProxy)
        self.backend = backend
        model.backend = backend
        model.onSaved = { [weak self] in self?.settings = nil }
        settings = model
    }
}

struct PsstWelcomeDetailsSection: View {
    @ObservedObject var model: PsstWelcomeDetailsModel

    var body: some View {
        if model.canEdit {
            Section {
                Button { Task { await model.open() } } label: {
                    Label(communitiesTr("welcome_title"), systemImage: "hand.wave")
                }
            }
            .sheet(isPresented: Binding(get: { model.settings != nil }, set: { if !$0 { model.settings = nil } })) {
                if let settings = model.settings {
                    PsstWelcomeSettingsView(model: settings) { model.settings = nil }
                }
            }
        }
    }
}

// MARK: - Forwarding with source

@MainActor
enum PsstForwardingGlue {
    /// Raw contents for forwarding posts of a channel (nil when the room is not a channel: Element X forwards as before).
    static func rawContents(for itemIDs: [TimelineItemIdentifier], roomProxy: JoinedRoomProxyProtocol,
                            debugInfo: (TimelineItemIdentifier) -> TimelineItemDebugInfo) -> [String]? {
        guard PsstRoomsRegistry.shared.kind(of: roomProxy.id) == .channel else { return nil }
        let info = roomProxy.infoPublisher.value
        let via = PsstRoomsRegistry.shared.channelState(roomProxy.id)?.via.nilIfEmpty
            ?? [PsstRoomsText.serverName(ofUserID: roomProxy.ownUserID) ?? "psst.pro"]
        var contents: [String] = []
        for itemID in itemIDs {
            let debug = debugInfo(itemID)
            guard let eventID = itemID.eventID,
                  let original = PsstForwarding.currentContent(originalEventJSON: debug.originalJSON, latestEditJSON: debug.latestEditJSON) else {
                return nil // fall back to Element X's forwarding for everything
            }
            let content = PsstForwarding.forwardedContent(originalContent: original, channelRoomID: roomProxy.id,
                                                          channelName: info.displayName ?? roomProxy.id, postEventID: eventID, via: via)
            contents.append(PsstJSON.string(content))
        }
        return contents
    }

    /// Sends the raw contents (encrypted by the room like any message). Returns false on any failure.
    static func send(_ contents: [String], to roomProxy: JoinedRoomProxyProtocol) async -> Bool {
        guard let room = roomProxy as? PsstRoomStateAccess else { return false }
        for content in contents {
            guard case .success = await room.psstSendMessageEvent(eventType: PsstRoomsEventType.roomMessage, contentJSON: content) else {
                return false
            }
        }
        return true
    }

    /// Remembers the source of a forwarded message for its bubble (called while building timeline items).
    nonisolated static func record(eventID: String?, eventJSON: String?, body: String?) {
        guard let eventID, let source = PsstForwardedFrom(eventJSON: eventJSON) else { return }
        let name = body.flatMap(PsstForwarding.channelName(fromBody:))
        Task { @MainActor in
            PsstForwardedSources.shared.record(eventID: eventID, source: source, channelName: name)
        }
    }

    /// Cheap pre-check before reading the event JSON: text with the footer, or media (no footer).
    nonisolated static func mayBeForwarded(body: String?, isMedia: Bool) -> Bool {
        isMedia || (body?.contains("\n\n\u{2014} ") ?? false)
    }
}

/// "Preposlané z <kanál>" above a forwarded message (TimelineItemBubbledStylerView).
struct PsstForwardedFromHost: View {
    let eventID: String
    @ObservedObject private var sources = PsstForwardedSources.shared
    @Environment(\.openURL) private var openURL

    init(eventID: String) {
        self.eventID = eventID
    }

    var body: some View {
        if let entry = sources.entry(for: eventID) {
            PsstForwardedFromLabel(channelName: entry.channelName) {
                if let link = entry.source.permalink.flatMap(URL.init(string:)) { openURL(link) }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
    }
}

private extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}
