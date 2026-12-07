// PSST (R-2701): community screen order, one-tap join buttons, chat list items, registry, welcome logic.
import Foundation
@testable import PsstCommunities
import Testing

@MainActor
@Suite struct CommunityModelTests {
    @Test func childActions() {
        #expect(PsstCommunityChildAction.for(joinRule: .restricted, membership: .none) == .join)
        #expect(PsstCommunityChildAction.for(joinRule: .publicJoin, membership: .none) == .join)
        #expect(PsstCommunityChildAction.for(joinRule: .knockRestricted, membership: .none) == .join)
        #expect(PsstCommunityChildAction.for(joinRule: .knock, membership: .none) == .requestToJoin)
        #expect(PsstCommunityChildAction.for(joinRule: .knock, membership: .knocked) == .pending)
        #expect(PsstCommunityChildAction.for(joinRule: .invite, membership: .none) == .unavailable)
        #expect(PsstCommunityChildAction.for(joinRule: .invite, membership: .invited) == .join)
        #expect(PsstCommunityChildAction.for(joinRule: .knock, membership: .joined) == .open)
        #expect(PsstCommunityChildAction.for(joinRule: .publicJoin, membership: .banned) == .unavailable)
        #expect(PsstCommunityChildAction.requestToJoin.title == communitiesTr("community_child_request"))
        #expect(PsstCommunityChildAction.unavailable.title == nil)
    }

    @Test func layoutPutsAnnouncementsFirstThenJoinedThenOthers() {
        let children = [
            PsstCommunityChild(id: "!g2", name: "B", memberCount: 1, joinRule: .restricted, membership: .none),
            PsstCommunityChild(id: "!g1", name: "A", memberCount: 1, joinRule: .restricted, membership: .joined),
            PsstCommunityChild(id: "!ann", name: "Oznámenia", memberCount: 9, joinRule: .restricted, membership: .none, isChannel: true),
            PsstCommunityChild(id: "!sub", name: "Sub", memberCount: 1, joinRule: .restricted, membership: .none, isSpace: true),
            PsstCommunityChild(id: "!g1", name: "A", memberCount: 1, joinRule: .restricted, membership: .joined)
        ]
        let layout = PsstCommunityLayout(children: children, announcementsRoomID: "!ann")
        #expect(layout.announcements?.id == "!ann")
        #expect(layout.joined.map(\.id) == ["!g1"])
        #expect(layout.others.map(\.id) == ["!g2"])
        #expect(layout.ordered.map(\.id) == ["!ann", "!g1", "!g2"])
        let generic = PsstCommunityLayout.order(["x", "ann", "j"], id: { $0 }, isJoined: { $0 == "j" }, announcementsRoomID: "ann")
        #expect(generic == ["ann", "j", "x"])
    }

    @Test func listItemsSortAndSumUnread() {
        #expect(PsstCommunityListItem.unreadSum(of: ["!a", "!b", "!c"]) { ["!a": 2, "!b": 3][$0] ?? 0 } == 5)
        let model = PsstCommunitiesListModel()
        model.update([PsstCommunityListItem(id: "2", name: "Žilina"), PsstCommunityListItem(id: "1", name: "Bratislava")])
        #expect(model.items.map(\.id) == ["1", "2"])
    }

    @Test func registryRemembersCommunitiesAndAutoJoinsOnce() {
        let defaults = UserDefaults(suiteName: "psst.communities.registry.\(UUID().uuidString)")!
        let registry = PsstCommunitiesRegistry(defaults: defaults)
        registry.markCommunity("!s", announcementsRoomID: "!a")
        #expect(registry.isCommunity("!s"))
        #expect(registry.community(ofAnnouncements: "!a") == "!s")
        #expect(registry.shouldAutoJoinAnnouncements(of: "!s"))
        #expect(!registry.shouldAutoJoinAnnouncements(of: "!s"))
        let reloaded = PsstCommunitiesRegistry(defaults: defaults)
        #expect(reloaded.announcementsRoomID(of: "!s") == "!a")
        #expect(!reloaded.shouldAutoJoinAnnouncements(of: "!s"))
    }
}

@MainActor
@Suite struct WelcomeLogicTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let on = PsstWelcomeState(enabled: true, eventID: "$orig")

    func event(_ id: String, at offset: TimeInterval, body: String = "Vitajte", repostOf: String? = nil) -> PsstWelcomeEvent {
        PsstWelcomeEvent(eventID: id, senderID: "@admin", timestamp: t0.addingTimeInterval(offset), content: PsstWelcomeContent(body: body, repostOf: repostOf))
    }

    @Test func repostIsDueAfterAJoinNewerThanTheLatestWelcome() {
        let joins = [PsstMemberJoin(userID: "@new", timestamp: t0.addingTimeInterval(100))]
        #expect(PsstWelcomeRepost.isDue(state: on, ownLevel: 50, ownUserID: "@admin", joins: joins, latestWelcomeAt: t0, lastRepostAt: nil, now: t0.addingTimeInterval(200)))
        // the latest welcome is newer than the join
        #expect(!PsstWelcomeRepost.isDue(state: on, ownLevel: 100, ownUserID: "@admin", joins: joins, latestWelcomeAt: t0.addingTimeInterval(150), lastRepostAt: nil, now: t0.addingTimeInterval(200)))
        // own joins don't count
        #expect(!PsstWelcomeRepost.isDue(state: on, ownLevel: 100, ownUserID: "@new", joins: joins, latestWelcomeAt: t0, lastRepostAt: nil, now: t0.addingTimeInterval(200)))
        // below PL 50
        #expect(!PsstWelcomeRepost.isDue(state: on, ownLevel: 0, ownUserID: "@admin", joins: joins, latestWelcomeAt: t0, lastRepostAt: nil, now: t0.addingTimeInterval(200)))
        // switched off / no state
        #expect(!PsstWelcomeRepost.isDue(state: .off, ownLevel: 100, ownUserID: "@admin", joins: joins, latestWelcomeAt: t0, lastRepostAt: nil, now: t0.addingTimeInterval(200)))
        #expect(!PsstWelcomeRepost.isDue(state: nil, ownLevel: 100, ownUserID: "@admin", joins: joins, latestWelcomeAt: t0, lastRepostAt: nil, now: t0.addingTimeInterval(200)))
    }

    @Test func atMostOneRepostPerTenMinutes() {
        let joins = [PsstMemberJoin(userID: "@new", timestamp: t0.addingTimeInterval(1000))]
        let now = t0.addingTimeInterval(1100)
        #expect(!PsstWelcomeRepost.isDue(state: on, ownLevel: 100, ownUserID: "@admin", joins: joins, latestWelcomeAt: t0, lastRepostAt: now.addingTimeInterval(-599), now: now))
        #expect(PsstWelcomeRepost.isDue(state: on, ownLevel: 100, ownUserID: "@admin", joins: joins, latestWelcomeAt: t0, lastRepostAt: now.addingTimeInterval(-600), now: now))
    }

    @Test func repostRepeatsTheNewestBodyAndPointsAtTheOriginal() {
        let events = [event("$orig", at: 0, body: "Prvá"), event("$r1", at: 50, body: "Prvá", repostOf: "$orig")]
        #expect(PsstWelcomeRepost.repostContent(state: on, events: events)?.json == #"{"body":"Prvá","repost_of":"$orig","version":1}"#)
        #expect(PsstWelcomeRepost.repostContent(state: on, events: []) == nil)
        #expect(PsstWelcomeRepost.repostContent(state: .off, events: events) == nil)
    }

    @Test func randomDelayIsBetween5And60Seconds() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let delay = PsstWelcomeRepost.randomDelay(using: &generator)
            #expect(delay >= 5 && delay <= 60)
        }
    }

    @Test func cardShowsTheNewestWelcomeAfterTheOwnJoin() {
        let events = [event("$orig", at: 0, body: "old"), event("$r1", at: 500, body: "new", repostOf: "$orig"), event("$r0", at: 300, body: "mid", repostOf: "$orig")]
        #expect(PsstWelcomeDisplay.card(events: events, ownJoinedAt: t0.addingTimeInterval(200), state: on, isDismissed: false)?.eventID == "$r1")
        #expect(PsstWelcomeDisplay.card(events: events, ownJoinedAt: t0.addingTimeInterval(600), state: on, isDismissed: false) == nil)
        #expect(PsstWelcomeDisplay.card(events: events, ownJoinedAt: t0, state: on, isDismissed: true) == nil)
        #expect(PsstWelcomeDisplay.card(events: events, ownJoinedAt: t0, state: .off, isDismissed: false) == nil)
        #expect(PsstWelcomeDisplay.card(events: events, ownJoinedAt: nil, state: on, isDismissed: false) == nil)
        // QA BUG5: a member who was already there when the welcome ($orig at 0) was set never gets the card;
        // one who joined later (and cannot read $orig) gets the newest re-post
        let stateWithOriginal = PsstWelcomeState(enabled: true, eventID: "$orig")
        #expect(PsstWelcomeDisplay.card(events: events, ownJoinedAt: t0.addingTimeInterval(-10), state: stateWithOriginal, isDismissed: false) == nil)
        #expect(PsstWelcomeDisplay.card(events: Array(events.dropFirst()), ownJoinedAt: t0.addingTimeInterval(200), state: stateWithOriginal,
                                        isDismissed: false)?.eventID == "$r1")
    }

    @Test func storeRemembersDismissalAndReposts() {
        let store = PsstWelcomeStore(defaults: UserDefaults(suiteName: "psst.welcome.\(UUID().uuidString)")!)
        #expect(!store.isDismissed("!r"))
        store.dismiss("!r")
        #expect(store.isDismissed("!r"))
        #expect(store.lastRepost(in: "!r") == nil)
        store.recordRepost(in: "!r", at: t0)
        #expect(store.lastRepost(in: "!r") == t0)
    }

    @Test func settingsSendEventThenState() async {
        let mock = PsstCommunitiesMock()
        let model = PsstWelcomeSettingsModel(state: nil)
        model.backend = mock
        #expect(!model.canSave)
        model.isEnabled = true
        model.text = "  Vitajte!  "
        #expect(model.canSave)
        await model.save()
        #expect(mock.welcomeEvents == [#"{"body":"Vitajte!","version":1}"#])
        #expect(mock.sentStates.last?.json == #"{"enabled":true,"event_id":"$welcome1","version":1}"#)
        model.isEnabled = false
        #expect(model.canSave)
        await model.save()
        #expect(mock.sentStates.last?.json == #"{"enabled":false,"version":1}"#)
        model.text = String(repeating: "x", count: 1001)
        model.isEnabled = true
        #expect(!model.canSave)
    }
}
