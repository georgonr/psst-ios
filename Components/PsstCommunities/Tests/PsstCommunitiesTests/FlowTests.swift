// PSST (R-2701): community creation, children, admins and removal against the in-memory backend.
import Foundation
@testable import PsstCommunities
import PsstRooms
import Testing

@MainActor
@Suite struct CommunityFlowTests {
    func freshMock() -> PsstCommunitiesMock { PsstCommunitiesMock() }

    func registry() -> PsstCommunitiesRegistry {
        let suite = "psst.communities.tests.\(UUID().uuidString)"
        return PsstCommunitiesRegistry(defaults: UserDefaults(suiteName: suite)!)
    }

    func roomsRegistry() -> PsstRoomsRegistry {
        PsstRoomsRegistry(defaults: UserDefaults(suiteName: "psst.communities.tests.rooms.\(UUID().uuidString)")!)
    }

    @Test func createsSpaceAnnouncementsAndLinks() async throws {
        let mock = freshMock()
        let registry = registry()
        let request = PsstCommunityCreationRequest(name: "ZŠ Hlavná", description: "", creatorUserID: mock.ownUserID,
                                                   avatarURL: "mxc://psst.pro/i", announcementsName: "Oznámenia")
        let result = await PsstCommunityCreationFlow.create(request, backend: mock, registry: registry, roomsRegistry: roomsRegistry())
        let community = try result.get()
        #expect(mock.createdSpaces.count == 1)
        #expect(mock.createdSpaces[0].avatarURL == "mxc://psst.pro/i")
        // channel + discussion room
        #expect(mock.createdRooms.count == 2)
        #expect(mock.createdRooms[0].name == "Oznámenia")
        #expect(mock.createdRooms[0].joinRule == .restricted(roomID: community.spaceID))
        #expect(mock.createdRooms[1].joinRule == .restricted(roomID: community.announcementsRoomID))

        let child = try #require(mock.sentStates.first { $0.type == "m.space.child" })
        #expect(child.roomID == community.spaceID)
        #expect(child.stateKey == community.announcementsRoomID)
        #expect(child.json == #"{"order":"0","suggested":true,"via":["psst.pro"]}"#)
        let parent = try #require(mock.sentStates.first { $0.type == "m.space.parent" })
        #expect(parent.roomID == community.announcementsRoomID)
        #expect(parent.stateKey == community.spaceID)
        #expect(parent.json == #"{"canonical":true,"via":["psst.pro"]}"#)
        let marker = try #require(mock.sentStates.first { $0.type == "eu.macet.psst.community" })
        #expect(marker.roomID == community.spaceID)
        #expect(marker.stateKey == "")
        #expect(marker.json == "{\"announcements\":\"\(community.announcementsRoomID)\",\"version\":1}")
        // the channel links of PsstRooms are unchanged
        #expect(mock.sentStates.contains { $0.type == "eu.macet.psst.channel" && $0.roomID == community.announcementsRoomID })
        #expect(registry.announcementsRoomID(of: community.spaceID) == community.announcementsRoomID)
        #expect(community.link == "https://psst.pro/c/\(community.spaceID)?via=psst.pro")
    }

    @Test func creationFailures() async {
        let mock = freshMock()
        #expect(await PsstCommunityCreationFlow.create(PsstCommunityCreationRequest(name: "  ", creatorUserID: mock.ownUserID), backend: mock, registry: registry()) == .failure(.invalid))
        mock.failSpace = true
        #expect(await PsstCommunityCreationFlow.create(PsstCommunityCreationRequest(name: "A", creatorUserID: mock.ownUserID), backend: mock, registry: registry()) == .failure(.spaceFailed))
        mock.failSpace = false
        mock.failRoomCreation = true
        let result = await PsstCommunityCreationFlow.create(PsstCommunityCreationRequest(name: "A", creatorUserID: mock.ownUserID), backend: mock,
                                                            registry: registry(), roomsRegistry: roomsRegistry())
        guard case .failure(.announcementsFailed(let space)) = result else { Issue.record("expected announcementsFailed"); return }
        #expect(space.hasPrefix("!space"))
    }

    @Test func addExistingInviteRoomOpensItToMembers() async {
        let mock = freshMock()
        mock.joinRules["!g:psst.pro"] = "invite"
        let result = await PsstCommunityChildren.addExisting(roomID: "!g:psst.pro", spaceID: "!s:psst.pro", openToMembers: true, backend: mock)
        #expect(result == PsstAddChildResult(added: true, parentSet: true, openedToMembers: true))
        #expect(mock.sentStates.map(\.type) == ["m.space.child", "m.space.parent", "m.room.join_rules"])
        #expect(mock.sentStates[0].json == #"{"via":["psst.pro"]}"#)
        #expect(mock.sentStates[2].json == #"{"allow":[{"room_id":"!s:psst.pro","type":"m.room_membership"}],"join_rule":"restricted"}"#)
    }

    @Test func addExistingWithoutPowerInTheRoomStillListsIt() async {
        let mock = freshMock()
        mock.joinRules["!g:psst.pro"] = "invite"
        mock.deniedStateRooms = ["!g:psst.pro"]
        let result = await PsstCommunityChildren.addExisting(roomID: "!g:psst.pro", spaceID: "!s:psst.pro", openToMembers: true, backend: mock)
        #expect(result == PsstAddChildResult(added: true, parentSet: false, openedToMembers: false))
        #expect(mock.sentStates.map(\.type) == ["m.space.child"])
    }

    @Test func addExistingPublicRoomKeepsItsJoinRule() async {
        let mock = freshMock()
        mock.joinRules["!g:psst.pro"] = "public"
        let result = await PsstCommunityChildren.addExisting(roomID: "!g:psst.pro", spaceID: "!s:psst.pro", openToMembers: true, backend: mock)
        #expect(result.openedToMembers == false)
        #expect(await PsstCommunityChildren.canOpenToMembers(roomID: "!g:psst.pro", backend: mock) == false)
        let notOpened = await PsstCommunityChildren.addExisting(roomID: "!h:psst.pro", spaceID: "!s:psst.pro", openToMembers: false, backend: mock)
        #expect(notOpened.openedToMembers == false)
    }

    @Test func newGroupAndChannelAreChildren() async throws {
        let mock = freshMock()
        let group = await PsstCommunityChildren.createGroup(name: "Rada", topic: nil, visibility: .onApproval, spaceID: "!s:psst.pro", backend: mock)
        #expect(group != nil)
        #expect(mock.createdRooms.last?.joinRule == .knock)
        #expect(mock.sentStates.contains { $0.type == "m.space.child" && $0.stateKey == group })

        let request = PsstChannelCreationRequest(name: "Jedáleň", access: .inviteOnly, creatorUserID: mock.ownUserID)
        let channel = try await PsstCommunityChildren.createChannel(request, spaceID: "!s:psst.pro", backend: mock, roomsRegistry: roomsRegistry()).get()
        #expect(mock.createdRooms.first { $0.name == "Jedáleň" }?.joinRule == .restricted(roomID: "!s:psst.pro"))
        #expect(mock.sentStates.contains { $0.type == "m.space.child" && $0.stateKey == channel.channelRoomID && $0.roomID == "!s:psst.pro" })
        #expect(mock.sentStates.contains { $0.type == "m.space.parent" && $0.roomID == channel.channelRoomID })
    }

    @Test func removingAChildSendsEmptyContents() async {
        let mock = freshMock()
        #expect(await PsstCommunityChildren.remove(roomID: "!g:psst.pro", spaceID: "!s:psst.pro", backend: mock))
        #expect(mock.sentStates.map { "\($0.roomID) \($0.type) \($0.stateKey) \($0.json)" }
            == ["!s:psst.pro m.space.child !g:psst.pro {}", "!g:psst.pro m.space.parent !s:psst.pro {}"])
    }

    // MARK: Admins and removal

    static let space = PsstCommunityRoomRef(id: "!s", name: "ZŠ")
    static let announcements = PsstCommunityRoomRef(id: "!a", name: "Oznámenia")
    static let discussion = PsstCommunityRoomRef(id: "!d", name: "Oznámenia – diskusia")
    static let group = PsstCommunityRoomRef(id: "!g", name: "Rodičia")

    func moderationMock() -> PsstCommunitiesMock {
        let mock = freshMock()
        let me = mock.ownUserID
        mock.snapshots = [
            "!s": PsstPowerSnapshot(ownUserID: me, users: [me: 100, "@eva:psst.pro": 0], kick: 100),
            "!a": PsstPowerSnapshot(ownUserID: me, users: [me: 100], kick: 50),
            "!d": PsstPowerSnapshot(ownUserID: me, users: [me: 100], kick: 50),
            // a group where Jana is only a member
            "!g": PsstPowerSnapshot(ownUserID: me, users: [me: 0, "@peter:psst.pro": 100], kick: 50)
        ]
        mock.memberships = ["!s": ["@eva:psst.pro": "join"], "!a": ["@eva:psst.pro": "join"], "!d": ["@eva:psst.pro": "invite"],
                            "!g": ["@eva:psst.pro": "knock"]]
        return mock
    }

    @Test func makeAdminSetsLevel100WhereAllowed() async {
        let mock = moderationMock()
        let result = await PsstCommunityModeration.setAdmin("@eva:psst.pro", isAdmin: true, space: Self.space,
                                                            children: [Self.announcements, Self.discussion, Self.group], backend: mock)
        #expect(result.succeeded.map(\.id) == ["!s", "!a", "!d"])
        #expect(result.failed.map(\.id) == ["!g"])
        #expect(mock.levelChanges.allSatisfy { $0.level == 100 && $0.userID == "@eva:psst.pro" })
    }

    @Test func removeAdminSetsLevel0AndSkipsRoomsWhereNotRaised() async {
        let mock = moderationMock()
        _ = await PsstCommunityModeration.setAdmin("@eva:psst.pro", isAdmin: true, space: Self.space, children: [Self.announcements], backend: mock)
        // Jana (100) cannot demote another 100 under the Matrix rules unless she is a v12 creator.
        let blocked = await PsstCommunityModeration.setAdmin("@eva:psst.pro", isAdmin: false, space: Self.space, children: [Self.announcements], backend: mock)
        #expect(blocked.failed.map(\.id) == ["!s"])
        mock.snapshots["!s"]?.creators = [mock.ownUserID]
        mock.snapshots["!a"]?.creators = [mock.ownUserID]
        let removed = await PsstCommunityModeration.setAdmin("@eva:psst.pro", isAdmin: false, space: Self.space,
                                                             children: [Self.announcements, Self.discussion], backend: mock)
        #expect(removed.succeeded.map(\.id) == ["!s", "!a"]) // !d: Eva was never raised there
        #expect(removed.isComplete)
    }

    @Test func spaceFailureStopsTheAdminChange() async {
        let mock = moderationMock()
        mock.snapshots["!s"] = PsstPowerSnapshot(ownUserID: mock.ownUserID, users: [mock.ownUserID: 50])
        let result = await PsstCommunityModeration.setAdmin("@eva:psst.pro", isAdmin: true, space: Self.space, children: [Self.announcements], backend: mock)
        #expect(result.failed.map(\.id) == ["!s"])
        #expect(mock.levelChanges.isEmpty)
    }

    @Test func removeFromCommunityKicksEverywhereAndReportsFailures() async {
        let mock = moderationMock()
        let result = await PsstCommunityModeration.removeFromCommunity("@eva:psst.pro", space: Self.space,
                                                                       children: [Self.announcements, Self.discussion, Self.group],
                                                                       reason: "Odstránený z komunity", backend: mock)
        #expect(mock.kicks.map(\.roomID) == ["!a", "!d", "!s"]) // space last
        #expect(mock.kicks.allSatisfy { $0.reason == "Odstránený z komunity" })
        #expect(result.failed.map(\.name) == ["Rodičia"])
        #expect(PsstCommunityMembersModel.message(for: result).contains("Rodičia"))
    }

    @Test func removeSkipsRoomsTheMemberIsNotIn() async {
        let mock = moderationMock()
        mock.memberships["!g"] = ["@eva:psst.pro": "leave"]
        let result = await PsstCommunityModeration.removeFromCommunity("@eva:psst.pro", space: Self.space, children: [Self.group], backend: mock)
        #expect(result.isComplete)
        #expect(mock.kicks.map(\.roomID) == ["!s"])
    }

    @Test func powerRules() {
        let snapshot = PsstPowerSnapshot(ownUserID: "@me", users: ["@me": 100, "@peer": 100, "@mod": 50], kick: 50)
        #expect(snapshot.canKick("@mod"))
        #expect(!snapshot.canKick("@peer"))
        #expect(!snapshot.canKick("@me"))
        #expect(snapshot.canSetLevel(100, for: "@mod"))
        #expect(!snapshot.canSetLevel(0, for: "@peer"))
        #expect(snapshot.canSetLevel(0, for: "@me"))
        let moderator = PsstPowerSnapshot(ownUserID: "@mod", users: ["@mod": 50], kick: 50)
        #expect(!moderator.canSetLevel(100, for: "@x"))
        #expect(moderator.canKick("@x"))
    }

    @Test func createViewModelUploadsIconAndReportsPartialFailure() async {
        let mock = freshMock()
        let model = PsstCommunityCreateViewModel(backend: mock, ownUserID: mock.ownUserID)
        #expect(!model.canCreate)
        model.name = "Hasiči"
        model.iconData = Data([0x89, 0x50, 0x4E, 0x47, 0, 0])
        var opened: String?
        model.onCreated = { opened = $0.spaceID }
        mock.failRoomCreation = true
        await model.create()
        #expect(mock.uploads == 1)
        #expect(model.errorMessage == communitiesTr("community_create_failed_announcements"))
        model.acknowledgeError()
        #expect(opened?.hasPrefix("!space") == true)
        #expect(PsstCommunityCreateViewModel.mimeType(of: Data([0xFF, 0xD8, 0xFF])) == "image/jpeg")
    }
}
