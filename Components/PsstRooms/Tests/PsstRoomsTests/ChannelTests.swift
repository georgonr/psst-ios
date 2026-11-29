// PSST (L2-A): channel codecs, power levels, creation flow, anchors and comments.
import Foundation
@testable import PsstRooms
import Testing

@Suite struct ChannelCodecTests {
    @Test func channelStateRoundTrip() throws {
        let state = PsstChannelState(discussionRoomID: "!d:psst.pro", via: ["psst.pro"])
        #expect(state.json == #"{"discussion_room":"!d:psst.pro","version":1,"via":["psst.pro"]}"#)
        #expect(PsstChannelState(json: state.json) == state)
        // Removed state ({}), foreign junk and a bad room ID
        #expect(PsstChannelState(json: "{}") == nil)
        #expect(PsstChannelState(json: "not json") == nil)
        #expect(PsstChannelState(json: ##"{"version":1,"discussion_room":"#alias:x"}"##)?.discussionRoomID == nil)
        // Newer versions stay readable
        #expect(PsstChannelState(json: #"{"version":2,"discussion_room":"!d","extra":true}"#)?.discussionRoomID == "!d")
    }

    @Test func discussionStateRoundTrip() {
        let state = PsstChannelDiscussionState(channelRoomID: "!c:psst.pro", via: ["psst.pro"])
        #expect(PsstChannelDiscussionState(json: state.json) == state)
        #expect(PsstChannelDiscussionState(json: #"{"version":1}"#) == nil)
    }

    @Test func channelRoomOnlyLetsAdminsPost() {
        let request = PsstChannelCreationRequest(name: "  Novinky ", access: .publicLink, aliasLocalPart: "Novinky", creatorUserID: "@a:psst.pro")
        let spec = PsstChannelSpecs.channelRoom(request)
        #expect(spec.isEncrypted)
        #expect(spec.name == "Novinky")
        #expect(spec.aliasLocalPart == "novinky")
        #expect(spec.joinRule == .publicJoin)
        let members = spec.powerLevels.usersDefault ?? 0
        // In an E2EE room every message, reaction and thread reply is m.room.encrypted.
        for type in ["m.room.encrypted", "m.room.message", "m.reaction", "anything.else"] {
            #expect(spec.powerLevels.levelToSend(type) > members, "\(type) must need more than a member has")
            #expect(spec.powerLevels.levelToSend(type) <= 50, "\(type) moderators must still post")
        }
        let invite = PsstChannelSpecs.channelRoom(PsstChannelCreationRequest(name: "X", access: .inviteOnly, aliasLocalPart: "x", creatorUserID: "@a:psst.pro"))
        #expect(invite.joinRule == .invite)
        #expect(invite.preset == .privateChat)
        #expect(invite.powerLevels.invite == 50)
    }

    @Test func discussionRoomLetsMembersCommentAndIsRestrictedToTheChannel() {
        let request = PsstChannelCreationRequest(name: "Novinky", creatorUserID: "@a:psst.pro")
        let spec = PsstChannelSpecs.discussionRoom(request, channelRoomID: "!c:psst.pro")
        #expect(spec.isEncrypted)
        #expect(spec.joinRule == .restricted(roomID: "!c:psst.pro"))
        #expect(spec.powerLevels.levelToSend("m.room.encrypted") == 0)
        #expect(spec.aliasLocalPart == nil)
        #expect(spec.name.contains("Novinky"))
    }

    @Test func aliasRules() {
        #expect(PsstChannelSpecs.isValidAliasLocalPart("novinky-ilava_2"))
        #expect(!PsstChannelSpecs.isValidAliasLocalPart(""))
        #expect(!PsstChannelSpecs.isValidAliasLocalPart("Novinky"))
        #expect(!PsstChannelSpecs.isValidAliasLocalPart("noviny:x"))
        #expect(!PsstChannelSpecs.isValidAliasLocalPart("čaj"))
        #expect(PsstChannelSpecs.suggestedAlias(for: "Novinky z Ilavy!") == "novinky-z-ilavy")
        #expect(PsstChannelSpecs.suggestedAlias(for: "Ďaleké Šťastie") == "daleke-stastie")
        #expect(PsstChannelSpecs.validate(PsstChannelCreationRequest(name: " ", aliasLocalPart: "Bad Alias", creatorUserID: "@a:x")) == [.missingName, .invalidAlias])
        #expect(PsstChannelSpecs.validate(PsstChannelCreationRequest(name: "Ok", creatorUserID: "@a:x")).isEmpty)
    }

    @Test func inviteLinkUsesPsstLinks() {
        #expect(PsstChannelSpecs.inviteLink(roomID: "!c:psst.pro", canonicalAlias: "#novinky:psst.pro", serverName: "psst.pro")
            == "https://psst.pro/r/%23novinky:psst.pro")
        #expect(PsstChannelSpecs.inviteLink(roomID: "!c:psst.pro", canonicalAlias: nil, serverName: "psst.pro")
            == "https://psst.pro/r/!c:psst.pro?via=psst.pro")
    }

    @Test func anchorHasAReadableBodyAndTheReference() throws {
        let post = PsstChannelPost(eventID: "$p1", senderName: "Úrad", body: "Zajtra nepôjde voda\nna Hlavnej ulici.", timestamp: .now)
        let content = PsstChannelEvents.anchorContent(post: post, channelRoomID: "!c:psst.pro", channelName: "Ilava", via: ["psst.pro"])
        #expect(content["msgtype"] as? String == "m.text")
        let body = try #require(content["body"] as? String)
        #expect(body.contains("Ilava"))
        #expect(body.contains("Zajtra nepôjde voda na Hlavnej ulici."))
        #expect(body.contains("https://psst.pro/r/!c:psst.pro/$p1?via=psst.pro"))
        // Round trip through JSON, as the discussion timeline delivers it
        let eventJSON = PsstJSON.string(["type": "m.room.message", "event_id": "$a", "content": content])
        let anchor = try #require(PsstChannelAnchor.parse(eventID: "$a", eventJSON: eventJSON, timestamp: .now, replyCount: 2))
        #expect(anchor.post == PsstChannelPostRef(roomID: "!c:psst.pro", eventID: "$p1"))
        #expect(anchor.replyCount == 2)
        // A normal message is no anchor
        #expect(PsstChannelAnchor.parse(eventID: "$x", eventJSON: #"{"content":{"msgtype":"m.text","body":"hi"}}"#, timestamp: .now) == nil)
    }

    @Test func commentIsAStandardThreadReply() throws {
        let content = PsstChannelEvents.commentContent(body: "Super", anchorEventID: "$a", latestThreadEventID: "$c1")
        #expect(content["body"] as? String == "Super")
        #expect(content["msgtype"] as? String == "m.text")
        let relation = try #require(content["m.relates_to"] as? [String: Any])
        #expect(relation["rel_type"] as? String == "m.thread")
        #expect(relation["event_id"] as? String == "$a")
        #expect(relation["is_falling_back"] as? Bool == true)
        #expect((relation["m.in_reply_to"] as? [String: Any])?["event_id"] as? String == "$c1")
        let first = PsstChannelEvents.commentContent(body: "1st", anchorEventID: "$a", latestThreadEventID: nil)
        #expect(((first["m.relates_to"] as? [String: Any])?["m.in_reply_to"] as? [String: Any])?["event_id"] as? String == "$a")
        let reaction = PsstChannelEvents.reactionContent(key: "👍", anchorEventID: "$a")
        #expect(PsstJSON.string(reaction) == #"{"m.relates_to":{"event_id":"$a","key":"👍","rel_type":"m.annotation"}}"#)
    }

    @Test func excerpt() {
        #expect(PsstRoomsText.excerpt("a\nb") == "a b")
        #expect(PsstRoomsText.excerpt(String(repeating: "x", count: 200), limit: 10) == "xxxxxxxxxx…")
        #expect(PsstRoomsText.serverName(ofUserID: "@a:psst.pro") == "psst.pro")
        #expect(PsstRoomsText.serverName(ofUserID: "@a") == nil)
    }
}

@MainActor
@Suite struct ChannelFlowTests {
    func registry() -> PsstRoomsRegistry {
        let name = "psst.rooms.tests.\(UUID().uuidString)"
        return PsstRoomsRegistry(defaults: UserDefaults(suiteName: name)!)
    }

    @Test func creationCreatesTwoLinkedRooms() async throws {
        let mock = PsstRoomsMock()
        let registry = registry()
        let request = PsstChannelCreationRequest(name: "Novinky", aliasLocalPart: "novinky", creatorUserID: mock.ownUserID)
        let created = try await PsstChannelCreationFlow.create(request, creator: mock, registry: registry).get()
        #expect(mock.createdSpecs.count == 2)
        #expect(mock.createdSpecs.allSatisfy { $0.isEncrypted })
        #expect(mock.createdSpecs[1].joinRule == .restricted(roomID: created.channelRoomID))
        #expect(mock.sentStates.count == 2)
        #expect(mock.sentStates[0].roomID == created.channelRoomID)
        #expect(mock.sentStates[0].type == "eu.macet.psst.channel")
        #expect(PsstChannelState(json: mock.sentStates[0].json)?.discussionRoomID == created.discussionRoomID)
        #expect(mock.sentStates[1].type == "eu.macet.psst.channel_discussion")
        #expect(PsstChannelDiscussionState(json: mock.sentStates[1].json)?.channelRoomID == created.channelRoomID)
        #expect(created.link == "https://psst.pro/r/%23novinky:psst.pro")
        #expect(registry.kind(of: created.channelRoomID) == .channel)
        #expect(registry.kind(of: created.discussionRoomID) == .discussion)
        #expect(registry.channel(forDiscussion: created.discussionRoomID) == created.channelRoomID)
        // persisted
        #expect(registry.channelState(created.channelRoomID)?.discussionRoomID == created.discussionRoomID)
    }

    @Test func creationFailures() async {
        let mock = PsstRoomsMock()
        let invalid = await PsstChannelCreationFlow.create(PsstChannelCreationRequest(name: "", creatorUserID: "@a:x"), creator: mock, registry: registry())
        #expect(invalid == .failure(.invalid([.missingName])))
        mock.failSends = true
        let failed = await PsstChannelCreationFlow.create(PsstChannelCreationRequest(name: "X", creatorUserID: "@a:x"), creator: mock, registry: registry())
        #expect(failed == .failure(.channelRoomFailed))
    }

    @Test func createViewModelSuggestsAliasAndCreates() async {
        let mock = PsstRoomsMock()
        let model = PsstChannelCreateViewModel(creator: mock, ownUserID: mock.ownUserID)
        #expect(!model.canCreate)
        model.name = "Mesto Ilava"
        #expect(model.aliasLocalPart == "mesto-ilava")
        #expect(model.linkPreview == "https://psst.pro/r/%23mesto-ilava:psst.pro")
        model.aliasEditedByUser("ilava")
        model.name = "Mesto Ilava oficiálne"
        #expect(model.aliasLocalPart == "ilava") // no longer overwritten
        model.access = .inviteOnly
        #expect(model.request.normalizedAlias == nil) // invite-only channels get no address
        var createdID: String?
        model.onCreated = { createdID = $0.channelRoomID }
        await model.create()
        #expect(createdID != nil)
        #expect(model.errorMessage == nil)
    }

    @Test func earliestAnchorWins() {
        let ref = PsstChannelPostRef(roomID: "!c", eventID: "$p")
        let t = Date(timeIntervalSince1970: 1000)
        let late = PsstChannelAnchor(eventID: "$late", post: ref, timestamp: t.addingTimeInterval(5), replyCount: 1)
        let early = PsstChannelAnchor(eventID: "$early", post: ref, timestamp: t, replyCount: 4,
                                      reactions: [PsstReactionCount(key: "👍", count: 1, includesMe: false),
                                                  PsstReactionCount(key: "❤️", count: 3, includesMe: true),
                                                  PsstReactionCount(key: "x", count: 0, includesMe: false)])
        let foreign = PsstChannelAnchor(eventID: "$f", post: PsstChannelPostRef(roomID: "!other", eventID: "$p2"), timestamp: t)
        let summaries = PsstChannelMerge.summaries(anchors: [late, early, foreign], channelRoomID: "!c")
        #expect(summaries.count == 1)
        #expect(summaries["$p"]?.anchorEventID == "$early")
        #expect(summaries["$p"]?.commentCount == 4)
        #expect(summaries["$p"]?.reactions.map(\.key) == ["❤️", "👍"])
    }

    @Test func firstCommentCreatesTheAnchorThenReplies() async throws {
        let mock = PsstRoomsMock()
        let feed = PsstChannelFeed(channelRoomID: "!c:psst.pro", channelName: "Ilava",
                                   state: PsstChannelState(discussionRoomID: "!d:psst.pro", via: ["psst.pro"]))
        feed.backend = mock
        let post = PsstChannelPost(eventID: "$p", senderName: "Úrad", body: "Oznam", timestamp: .now)
        feed.openComments(for: post)
        #expect(feed.openedPost == post)
        let model = PsstChannelCommentsViewModel(post: post, feed: feed)
        await model.start() // no anchor yet: nothing observed
        #expect(mock.sentDiscussion.isEmpty)
        model.draft = "  Ďakujem  "
        #expect(model.canSend)
        await model.send()
        #expect(mock.sentDiscussion.count == 2)
        let anchor = try #require(PsstJSON.object(mock.sentDiscussion[0]))
        #expect(PsstChannelPostRef(messageContent: anchor) == PsstChannelPostRef(roomID: "!c:psst.pro", eventID: "$p"))
        let comment = try #require(PsstJSON.object(mock.sentDiscussion[1]))
        #expect(comment["body"] as? String == "Ďakujem")
        #expect((comment["m.relates_to"] as? [String: Any])?["event_id"] as? String == "$mock1")
        #expect(model.draft.isEmpty)
        #expect(feed.summary(for: "$p").anchorEventID == "$mock1")

        // second comment reuses the anchor
        model.draft = "Ešte"
        await model.send()
        #expect(mock.sentDiscussion.count == 3)
    }

    @Test func reactionsAreOptimisticAndRolledBack() async {
        let mock = PsstRoomsMock()
        let feed = PsstChannelFeed(channelRoomID: "!c", channelName: "C", state: PsstChannelState(discussionRoomID: "!d"))
        feed.backend = mock
        feed.update(anchors: [PsstChannelAnchor(eventID: "$a", post: PsstChannelPostRef(roomID: "!c", eventID: "$p"), timestamp: .now,
                                                reactions: [PsstReactionCount(key: "👍", count: 2, includesMe: false)])])
        let model = PsstChannelCommentsViewModel(post: PsstChannelPost(eventID: "$p", senderName: "A", body: "B", timestamp: .now), feed: feed)
        mock.thread = PsstChannelThread(comments: [], reactions: [PsstReactionCount(key: "👍", count: 2, includesMe: false)])
        await model.start()
        await model.toggleReaction("👍")
        #expect(model.reactions.first == PsstReactionCount(key: "👍", count: 3, includesMe: true))
        #expect(mock.toggled.first?.0 == "$a")
        mock.failSends = true
        await model.toggleReaction("🙏")
        #expect(!model.reactions.contains { $0.key == "🙏" })
        #expect(model.errorMessage != nil)
    }

    @Test func noDiscussionNoComments() {
        let feed = PsstChannelFeed(channelRoomID: "!c", channelName: "C", state: nil)
        feed.openComments(for: PsstChannelPost(eventID: "$p", senderName: "A", body: "B", timestamp: .now))
        #expect(feed.openedPost == nil)
        #expect(feed.summary(for: "$p") == .empty)
    }

    @Test func runtimeKeepsTheNewerFeed() {
        let runtime = PsstRoomsRuntime()
        let a = PsstChannelFeed(channelRoomID: "!c", channelName: "C", state: nil)
        let b = PsstChannelFeed(channelRoomID: "!c", channelName: "C", state: nil)
        runtime.register(a)
        runtime.register(b)
        runtime.unregister(feed: a)
        #expect(runtime.feed(for: "!c") === b)
        runtime.unregister(feed: b)
        #expect(runtime.feed(for: "!c") == nil)
    }
}
