// PSST (L2-A): simulator gallery — every new screen with mock data (no network). The main session shows them with a
// debug launch argument and screenshots each one in CI.
import SwiftUI

public enum PsstRoomsGallery {
    @MainActor
    public static var screens: [(id: String, title: String, view: AnyView)] {
        let mock = PsstRoomsMock()
        return [
            ("rooms-channel-create", roomsTr("channel_create_title"), AnyView(mock.createView())),
            ("rooms-channel-posts", roomsTr("gallery_channel_posts"), AnyView(mock.channelPostsView())),
            ("rooms-channel-comments", roomsTr("channel_comments_title"), AnyView(mock.commentsView())),
            ("rooms-channel-info", roomsTr("channel_info_header"), AnyView(mock.infoView())),
            ("rooms-topics-tabs", roomsTr("topics_title"), AnyView(mock.topicsView())),
            ("rooms-topics-editor", roomsTr("topics_new"), AnyView(mock.topicEditorView())),
            ("rooms-room-list-icons", roomsTr("gallery_room_list"), AnyView(mock.roomListView()))
        ]
    }
}

/// In-memory backend used by the gallery, previews and tests.
@MainActor
public final class PsstRoomsMock: PsstChannelBackend, PsstChannelCreator, PsstTopicsBackend {
    public let ownUserID = "@jana:psst.pro"
    public var canManageTopics = true
    public let registry = PsstRoomsRegistry(defaults: UserDefaults(suiteName: "psst.rooms.gallery") ?? .standard)

    public private(set) var sentDiscussion: [String] = []
    public private(set) var sentMessages: [String] = []
    public private(set) var sentStates: [(roomID: String, type: String, json: String)] = []
    public private(set) var createdSpecs: [PsstRoomCreationSpec] = []
    public private(set) var toggled: [(String, String)] = []
    public private(set) var openedThreads: [String] = []
    public var failSends = false
    public var thread = PsstChannelThread(comments: [], reactions: [])
    private var counter = 0

    public init() { }

    static let t0 = Date(timeIntervalSince1970: 1_795_000_000)

    let posts = [
        PsstChannelPost(eventID: "$post1", senderName: "Mestský úrad", body: "Zajtra od 8:00 do 12:00 nepôjde voda na Hlavnej ulici.", timestamp: t0),
        PsstChannelPost(eventID: "$post2", senderName: "Mestský úrad", body: "Pozývame vás na verejné stretnutie k rozpočtu v piatok o 17:00.", timestamp: t0.addingTimeInterval(3600)),
        PsstChannelPost(eventID: "$post3", senderName: "Mestský úrad", body: "Nový cestovný poriadok MHD platí od pondelka.", timestamp: t0.addingTimeInterval(7200))
    ]

    // MARK: Backends

    public func ensureDiscussionJoined() async -> Bool { !failSends }

    public func sendDiscussionMessage(contentJSON: String) async -> String? {
        guard !failSends else { return nil }
        sentDiscussion.append(contentJSON)
        counter += 1
        return "$mock\(counter)"
    }

    public func toggleReaction(anchorEventID: String, key: String) async -> Bool {
        toggled.append((anchorEventID, key))
        return !failSends
    }

    public func observeThread(anchorEventID: String, onUpdate: @escaping @MainActor (PsstChannelThread) -> Void) async -> PsstCancellable? {
        onUpdate(thread)
        return MockCancellable()
    }

    public func createRoom(_ spec: PsstRoomCreationSpec) async -> String? {
        guard !failSends else { return nil }
        createdSpecs.append(spec)
        counter += 1
        return "!room\(counter):psst.pro"
    }

    public func sendState(roomID: String, eventType: String, contentJSON: String) async -> Bool {
        sentStates.append((roomID, eventType, contentJSON))
        return !failSends
    }

    public func sendMessage(contentJSON: String) async -> String? {
        guard !failSends else { return nil }
        sentMessages.append(contentJSON)
        counter += 1
        return "$topic\(counter)"
    }

    public func sendTopicsState(contentJSON: String) async -> Bool {
        sentStates.append(("!group:psst.pro", PsstRoomsEventType.topics, contentJSON))
        return !failSends
    }

    public func openThread(rootEventID: String) {
        openedThreads.append(rootEventID)
    }

    final class MockCancellable: PsstCancellable {
        func cancel() { }
    }

    // MARK: Screens

    func feed() -> PsstChannelFeed {
        let feed = PsstChannelFeed(channelRoomID: "!channel:psst.pro", channelName: "Mesto Ilava",
                                   state: PsstChannelState(discussionRoomID: "!discussion:psst.pro", via: ["psst.pro"]), memberCount: 1284)
        feed.backend = self
        feed.openDiscussionRoom = { _ in }
        feed.update(anchors: [
            PsstChannelAnchor(eventID: "$a1", post: PsstChannelPostRef(roomID: "!channel:psst.pro", eventID: "$post1"), timestamp: Self.t0,
                              replyCount: 12, reactions: [PsstReactionCount(key: "👍", count: 31, includesMe: true),
                                                         PsstReactionCount(key: "😢", count: 4, includesMe: false)],
                              latestCommentSender: "Peter", latestCommentBody: "Platí to aj pre Štúrovu?"),
            PsstChannelAnchor(eventID: "$a2", post: PsstChannelPostRef(roomID: "!channel:psst.pro", eventID: "$post2"), timestamp: Self.t0,
                              replyCount: 3, reactions: [PsstReactionCount(key: "❤️", count: 8, includesMe: false)])
        ])
        return feed
    }

    func createView() -> some View {
        let model = PsstChannelCreateViewModel(creator: self, ownUserID: ownUserID)
        model.name = "Novinky z Ilavy"
        model.topic = "Oznamy mestského úradu"
        return PsstChannelCreateView(model: model, onCancel: { })
    }

    func channelPostsView() -> some View {
        let feed = feed()
        return VStack(spacing: 0) {
            PsstChannelBanner(feed: feed, canPost: false)
            List(posts) { post in
                VStack(alignment: .leading, spacing: 6) {
                    Text(post.senderName).font(.footnote.weight(.semibold))
                    Text(post.body)
                    PsstChannelPostFooterView(summary: feed.summary(for: post.eventID)) { }
                }
                .padding(.vertical, 4)
            }
            .listStyle(.plain)
        }
    }

    func commentsView() -> some View {
        let feed = feed()
        let comments = [
            PsstChannelComment(id: "$c1", senderID: "@peter:psst.pro", senderName: "Peter", body: "Platí to aj pre Štúrovu?",
                               timestamp: Self.t0.addingTimeInterval(600), isOwn: false),
            PsstChannelComment(id: "$c2", senderID: "@jana:psst.pro", senderName: "Jana", body: "Áno, podľa mapy na webe mesta.",
                               timestamp: Self.t0.addingTimeInterval(900), isOwn: true),
            PsstChannelComment(id: "$c3", senderID: "@eva:psst.pro", senderName: "Eva", body: "Ďakujeme za info 🙏",
                               timestamp: Self.t0.addingTimeInterval(1200), isOwn: false, isPending: true)
        ]
        let model = PsstChannelCommentsViewModel(post: posts[0], feed: feed, comments: comments,
                                                 reactions: feed.summary(for: "$post1").reactions)
        return PsstChannelCommentsView(model: model, onClose: { })
    }

    func infoView() -> some View {
        let model = PsstChannelInfoModel(memberCount: 1284, link: "https://psst.pro/r/%23novinky-ilava:psst.pro",
                                         isMuted: false, discussionRoomID: "!discussion:psst.pro")
        model.setMuted = { _ in true }
        model.openDiscussion = { _ in }
        return Form { PsstChannelInfoSection(model: model) }
    }

    func topicsModel() -> PsstTopicsViewModel {
        let topics = [
            PsstTopic(rootEventID: "$t1", title: "Výlet do Tatier", senderID: ownUserID, createdAt: Self.t0, replyCount: 24,
                      lastActivity: Self.t0.addingTimeInterval(5000)),
            PsstTopic(rootEventID: "$t2", title: "Nákupy na chatu", senderID: "@peter:psst.pro", createdAt: Self.t0, replyCount: 7,
                      lastActivity: Self.t0.addingTimeInterval(4000)),
            PsstTopic(rootEventID: "$t3", title: "Fotky", senderID: "@eva:psst.pro", createdAt: Self.t0, replyCount: 0),
            PsstTopic(rootEventID: "$t4", title: "Termín (vybavené)", closedByAuthor: true, senderID: ownUserID, createdAt: Self.t0, replyCount: 15)
        ]
        let model = PsstTopicsViewModel(roomID: "!group:psst.pro", state: PsstTopicsState(enabled: true), topics: topics, registry: registry)
        model.backend = self
        return model
    }

    func topicsView() -> some View {
        let model = topicsModel()
        return VStack(spacing: 0) {
            PsstTopicsBar(model: model)
            List {
                Text(verbatim: "Peter: Kto ide v sobotu?")
                Text(verbatim: "Eva: Ja ✋")
            }
            .listStyle(.plain)
            Form { PsstTopicsSettingsSection(model: model) }
                .frame(height: 180)
        }
    }

    func topicEditorView() -> some View {
        let model = topicsModel()
        model.editorTitle = "Darček pre Mišu"
        return PsstTopicEditorView(model: model, editor: .create)
    }

    func roomListView() -> some View {
        List(PsstRoomKind.allCases, id: \.self) { kind in
            HStack(spacing: 6) {
                Text(PsstRoomKindIcon.label(for: kind)).font(.headline)
                Image(systemName: PsstRoomKindIcon.systemImage(for: kind)).foregroundStyle(.secondary)
            }
        }
    }
}

