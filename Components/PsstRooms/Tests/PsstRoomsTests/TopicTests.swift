// PSST (L2-A): topic codecs, merge / tab order and the topics view model.
import Foundation
@testable import PsstRooms
import Testing

@Suite struct TopicCodecTests {
    @Test func rootHasReadableBody() throws {
        let content = PsstTopicCodec.rootContent(title: "  Výlet\ndo Tatier ")
        #expect(content["msgtype"] as? String == "m.text")
        #expect(content["body"] as? String == "📌 Výlet do Tatier")
        #expect(PsstJSON.string(content) == #"{"body":"📌 Výlet do Tatier","eu.macet.psst.topic":{"closed":false,"title":"Výlet do Tatier"},"msgtype":"m.text"}"#)
        let parsed = try #require(PsstTopicCodec.parse(originalEventJSON: PsstJSON.string(["content": content]), latestEditEventJSON: nil))
        #expect(parsed.title == "Výlet do Tatier")
        #expect(!parsed.closed)
    }

    @Test func editRenamesAndCloses() throws {
        let root = PsstJSON.string(["content": PsstTopicCodec.rootContent(title: "Starý")])
        let edit = PsstTopicCodec.editContent(rootEventID: "$r", title: "Nový", closed: true)
        #expect(edit["body"] as? String == "* 🔒 Nový")
        let relation = try #require(edit["m.relates_to"] as? [String: Any])
        #expect(relation["rel_type"] as? String == "m.replace")
        #expect(relation["event_id"] as? String == "$r")
        #expect((edit["m.new_content"] as? [String: Any])?["body"] as? String == "🔒 Nový")
        let parsed = try #require(PsstTopicCodec.parse(originalEventJSON: root, latestEditEventJSON: PsstJSON.string(["content": edit])))
        #expect(parsed.title == "Nový")
        #expect(parsed.closed)
        // An edit of a non-topic message doesn't make it a topic
        #expect(PsstTopicCodec.parse(originalEventJSON: #"{"content":{"msgtype":"m.text","body":"hi"}}"#,
                                     latestEditEventJSON: PsstJSON.string(["content": edit])) == nil)
        // Empty titles are not topics
        #expect(PsstTopicCodec.parse(originalEventJSON: #"{"content":{"eu.macet.psst.topic":{"title":"  "}}}"#, latestEditEventJSON: nil) == nil)
        #expect(PsstTopicCodec.normalizedTitle(String(repeating: "a", count: 200)).count == PsstTopicCodec.maxTitleLength)
    }

    @Test func topicsStateRoundTrip() {
        let state = PsstTopicsState(enabled: true).settingClosed(true, rootEventID: "$a").settingClosed(true, rootEventID: "$b")
        #expect(state.json == #"{"closed":["$a","$b"],"enabled":true}"#)
        #expect(PsstTopicsState(json: state.json) == state)
        #expect(state.settingClosed(false, rootEventID: "$a").closed == ["$b"])
        #expect(PsstTopicsState(json: "{}") == PsstTopicsState(enabled: false))
        #expect(PsstTopicsState(json: #"{"enabled":1,"closed":["$x", 3, "nope"]}"#) == PsstTopicsState(enabled: true, closed: ["$x"]))
        #expect(PsstTopicsState(enabled: false).json == #"{"enabled":false}"#)
    }

    @Test func observationFromTimelineItem() {
        let root = PsstJSON.string(["content": PsstTopicCodec.rootContent(title: "Fotky")])
        let t = Date(timeIntervalSince1970: 100)
        let obs = PsstTopicObservation.parse(rootEventID: "$r", senderID: "@a:x", timestamp: t, originalEventJSON: root,
                                             latestEditEventJSON: nil, replyCount: 3, latestReplyAt: t.addingTimeInterval(10))
        #expect(obs == PsstTopicObservation(rootEventID: "$r", senderID: "@a:x", timestamp: t, title: "Fotky", closed: false,
                                            replyCount: 3, latestReplyAt: t.addingTimeInterval(10)))
    }

    @Test func mergeKeepsKnownTopicsAndOrdersTabs() {
        let t = Date(timeIntervalSince1970: 1000)
        let cached = [PsstTopic(rootEventID: "$old", title: "Old", senderID: "@a", createdAt: t.addingTimeInterval(-100)),
                      PsstTopic(rootEventID: "$r", title: "Stale title", senderID: "@a", createdAt: t)]
        let observed = [PsstTopicObservation(rootEventID: "$r", senderID: "@a", timestamp: t, title: "Fresh", closed: false,
                                             replyCount: 5, latestReplyAt: t.addingTimeInterval(50)),
                        PsstTopicObservation(rootEventID: "$closed", senderID: "@b", timestamp: t.addingTimeInterval(500), title: "Done", closed: true),
                        PsstTopicObservation(rootEventID: "$admin", senderID: "@b", timestamp: t.addingTimeInterval(400), title: "Locked", closed: false)]
        let merged = PsstTopicMerge.merge(known: cached, observed: observed, state: PsstTopicsState(enabled: true, closed: ["$admin"]))
        #expect(merged.map(\.rootEventID) == ["$r", "$old", "$closed", "$admin"])
        #expect(merged[0].title == "Fresh")
        #expect(merged[0].replyCount == 5)
        #expect(merged[3].closedByAdmin && !merged[3].closedByAuthor)
        #expect(merged[2].closedByAuthor)
    }
}

@MainActor
@Suite struct TopicsViewModelTests {
    func make(manage: Bool = true) -> (PsstTopicsViewModel, PsstRoomsMock, PsstRoomsRegistry) {
        let mock = PsstRoomsMock()
        mock.canManageTopics = manage
        let registry = PsstRoomsRegistry(defaults: UserDefaults(suiteName: "psst.rooms.tests.\(UUID().uuidString)")!)
        let model = PsstTopicsViewModel(roomID: "!g", state: PsstTopicsState(enabled: true), registry: registry)
        model.backend = mock
        return (model, mock, registry)
    }

    @Test func createSendsRootAndOpensThread() async throws {
        let (model, mock, registry) = make()
        model.beginCreate()
        #expect(!model.canSaveEditor)
        model.editorTitle = "Darček"
        await model.saveEditor()
        let sent = try #require(PsstJSON.object(mock.sentMessages.first))
        #expect(sent["body"] as? String == "📌 Darček")
        #expect(mock.openedThreads == ["$topic1"])
        #expect(model.editor == nil)
        #expect(model.topics.map(\.title) == ["Darček"])
        #expect(registry.topics(in: "!g").count == 1) // cached for next time
    }

    @Test func observedTopicsAreCachedAcrossModels() {
        let (model, _, registry) = make()
        model.update(observed: [PsstTopicObservation(rootEventID: "$r", senderID: "@x", timestamp: .now, title: "T", closed: false)])
        #expect(model.topics.count == 1)
        let again = PsstTopicsViewModel(roomID: "!g", state: PsstTopicsState(enabled: true), registry: registry)
        #expect(again.topics.map(\.rootEventID) == ["$r"])
    }

    @Test func authorClosesWithAnEditAdminWithState() async throws {
        let (model, mock, _) = make()
        let own = PsstTopic(rootEventID: "$own", title: "Mine", senderID: mock.ownUserID, createdAt: .now)
        let other = PsstTopic(rootEventID: "$other", title: "Theirs", senderID: "@peter:psst.pro", createdAt: .now)
        #expect(model.canRename(own) && !model.canRename(other))
        await model.setClosed(true, topic: own)
        let edit = try #require(PsstJSON.object(mock.sentMessages.last))
        #expect((edit["m.relates_to"] as? [String: Any])?["rel_type"] as? String == "m.replace")
        #expect(mock.sentStates.isEmpty)
        await model.setClosed(true, topic: other)
        #expect(PsstTopicsState(json: mock.sentStates.last?.json) == PsstTopicsState(enabled: true, closed: ["$other"]))
        #expect(model.state.closed == ["$other"])
    }

    @Test func membersCannotCloseOthersTopics() async {
        let (model, mock, _) = make(manage: false)
        let other = PsstTopic(rootEventID: "$other", title: "Theirs", senderID: "@peter:psst.pro", createdAt: .now)
        #expect(!model.canToggleClosed(other))
        await model.setClosed(true, topic: other)
        #expect(mock.sentStates.isEmpty)
        #expect(model.errorMessage != nil)
        await model.setEnabled(false)
        #expect(mock.sentStates.isEmpty)
    }

    @Test func renameEditsTheRoot() async throws {
        let (model, mock, _) = make()
        let own = PsstTopic(rootEventID: "$own", title: "Mine", closedByAuthor: true, senderID: mock.ownUserID, createdAt: .now)
        model.beginRename(own)
        #expect(model.editorTitle == "Mine")
        model.editorTitle = "Renamed"
        await model.saveEditor()
        let edit = try #require(PsstJSON.object(mock.sentMessages.last))
        let newContent = try #require(edit["m.new_content"] as? [String: Any])
        #expect(newContent["body"] as? String == "🔒 Renamed") // stays closed
    }

    @Test func enableToggleSendsStateAndMarksRegistry() async {
        let (model, mock, registry) = make()
        await model.setEnabled(false)
        #expect(PsstTopicsState(json: mock.sentStates.last?.json).enabled == false)
        #expect(!model.isEnabled)
        await model.setEnabled(true)
        #expect(registry.kind(of: "!g") == .topics)
    }

    @Test func closedTopicsAreHiddenUntilShown() {
        let mock = PsstRoomsMock()
        let model = mock.topicsModel()
        #expect(model.closedCount == 1)
        #expect(model.visibleTopics.count == 3)
        model.showClosed = true
        #expect(model.visibleTopics.count == 4)
    }
}

@MainActor
@Suite struct RegistryAndGalleryTests {
    @Test func registryPersists() {
        let suite = "psst.rooms.tests.\(UUID().uuidString)"
        let a = PsstRoomsRegistry(defaults: UserDefaults(suiteName: suite)!)
        a.markChannel("!c", state: PsstChannelState(discussionRoomID: "!d", via: ["psst.pro"]))
        a.markDiscussion("!d", channelRoomID: "!c")
        a.setTopicsEnabled(true, in: "!g")
        a.setTopicsEnabled(true, in: "!c") // a channel stays a channel
        let b = PsstRoomsRegistry(defaults: UserDefaults(suiteName: suite)!)
        #expect(b.kind(of: "!c") == .channel)
        #expect(b.kind(of: "!d") == .discussion)
        #expect(b.kind(of: "!g") == .topics)
        #expect(b.channelState("!c") == PsstChannelState(discussionRoomID: "!d", via: ["psst.pro"]))
        b.setTopicsEnabled(false, in: "!g")
        b.clearKind("!c")
        #expect(b.kind(of: "!g") == nil)
        #expect(b.kind(of: "!c") == nil)
    }

    @Test func galleryHasEveryScreenOnce() {
        let screens = PsstRoomsGallery.screens
        #expect(screens.count == 7)
        #expect(Set(screens.map(\.id)).count == screens.count)
        #expect(screens.allSatisfy { $0.id.hasPrefix("rooms-") && !$0.title.isEmpty })
    }
}
