//
// PSST (L2-A): psst lab — channels (Kanály) and topics as tabs (Témy): the Matrix SDK side.
//
// All logic, codecs, view models and views live in Components/PsstRooms (tested with `swift test`). This file only
// adapts the app's room / timeline proxies to the package protocols:
//   PsstRoomsScreenSession   one per open room screen: reads the psst state of the room, sets up the channel feed
//                            (anchors from the discussion room timeline) and the topic tabs (topic roots from the room
//                            timeline), registers them in PsstRoomsRuntime for the timeline cells
//   PsstChannelSDKBackend    discussion room: join, send, reactions, comment threads
//   PsstTopicsSDKBackend     group: send topic roots / edits, topics state, open a thread
//   PsstChannelSDKCreator    room creation for the "New channel" flow
//   PsstRoomsDetailsModel    room details sections (channel info, topics toggle)
//   PsstRoomsRouter          "New channel" sheet from the home screen
// See DECISIONS.md L2-A*, LAB-TELEGRAM.md.
//

import Combine
import Foundation
import MatrixRustSDK
import PsstPTT
import PsstRooms
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Raw events with the event ID returned (implemented by `JoinedRoomProxy`, which owns the SDK room).
protocol PsstRoomRawEventSending: AnyObject {
    func psstSendRawReturningEventID(eventType: String, contentJSON: String) async -> String?
}

// MARK: - Reading psst room state

@MainActor
enum PsstRoomsState {
    /// The current content JSON of a state event type (state key ""): the server's answer when there is one, else
    /// the newest local one. nil = not set (or unknown while offline with nothing local).
    static func read(_ eventType: String, room: PsstRoomStateAccess) async -> String? {
        switch await PsstStateFetcher.shared.fetch(userID: room.ownUserID, roomID: room.id, eventType: eventType) {
        case .content(let json):
            return json
        case .notSet:
            return nil
        case .failed:
            let local = await room.psstLocalStateEvents(eventType: eventType)
            return local.max { $0.timestamp < $1.timestamp }?.contentJSON
        }
    }
}

// MARK: - Timeline mapping

nonisolated enum PsstRoomsTimelineMapping {
    static func messageBody(_ content: TimelineItemContent) -> String? {
        guard case .msgLike(content: let msgLike) = content,
              case .message(content: let message) = msgLike.kind else {
            return nil
        }
        return message.body
    }

    static func threadInfo(_ content: TimelineItemContent) -> (replies: Int, latestAt: Date?, latestSender: String?, latestBody: String?) {
        guard case .msgLike(content: let msgLike) = content, let summary = msgLike.threadSummary else {
            return (0, nil, nil, nil)
        }
        let replies = Int(summary.numReplies())
        switch summary.latestEvent() {
        case .ready(content: let latestContent, sender: let sender, senderProfile: let profile, timestamp: let timestamp, eventOrTransactionId: _):
            var name = sender
            if case .ready(displayName: let displayName, displayNameAmbiguous: _, avatarUrl: _, status: _, call: _) = profile,
               let displayName, !displayName.isEmpty {
                name = displayName
            }
            return (replies, Date(timeIntervalSince1970: TimeInterval(timestamp / 1000)), name, messageBody(latestContent))
        default:
            return (replies, nil, nil, nil)
        }
    }

    static func reactions(_ proxy: EventTimelineItemProxy, ownUserID: String) -> [PsstReactionCount] {
        proxy.reactions.map { reaction in
            PsstReactionCount(key: reaction.key,
                              count: reaction.senders.count,
                              includesMe: reaction.senders.contains { $0.senderId == ownUserID })
        }
    }

    static func eventItems(_ items: [TimelineItemProxy]) -> [EventTimelineItemProxy] {
        items.compactMap { item -> EventTimelineItemProxy? in
            if case .event(let event) = item { return event }
            return nil
        }
    }

    /// Anchors in a discussion room timeline. Only messages whose body starts like an anchor are parsed (cheap
    /// pre-check: the factory runs for every timeline update).
    static func anchors(_ items: [TimelineItemProxy], ownUserID: String) -> [PsstChannelAnchor] {
        eventItems(items).compactMap { proxy -> PsstChannelAnchor? in
            guard let eventID = proxy.id.eventID,
                  let body = messageBody(proxy.content), body.hasPrefix("💬") else { return nil }
            let thread = threadInfo(proxy.content)
            guard var anchor = PsstChannelAnchor.parse(eventID: eventID, eventJSON: proxy.debugInfo.originalJSON,
                                                       timestamp: proxy.timestamp, replyCount: thread.replies,
                                                       reactions: reactions(proxy, ownUserID: ownUserID)) else {
                return nil
            }
            anchor.latestCommentSender = thread.latestSender
            anchor.latestCommentBody = thread.latestBody
            return anchor
        }
    }

    /// Topic roots in a group timeline (body "📌 …" or "🔒 …", confirmed by the `eu.macet.psst.topic` content).
    static func topics(_ items: [TimelineItemProxy]) -> [PsstTopicObservation] {
        eventItems(items).compactMap { proxy -> PsstTopicObservation? in
            guard let eventID = proxy.id.eventID,
                  let body = messageBody(proxy.content),
                  body.hasPrefix(PsstTopicCodec.openPrefix) || body.hasPrefix(PsstTopicCodec.closedPrefix) else { return nil }
            let thread = threadInfo(proxy.content)
            let debugInfo = proxy.debugInfo
            return PsstTopicObservation.parse(rootEventID: eventID, senderID: proxy.sender.id, timestamp: proxy.timestamp,
                                              originalEventJSON: debugInfo.originalJSON, latestEditEventJSON: debugInfo.latestEditJSON,
                                              replyCount: thread.replies, latestReplyAt: thread.latestAt)
        }
    }

    /// Comments of a thread timeline (everything except the root).
    static func thread(_ items: [TimelineItemProxy], rootEventID: String, ownUserID: String) -> PsstChannelThread {
        var comments: [PsstChannelComment] = []
        var reactions: [PsstReactionCount] = []
        for proxy in eventItems(items) {
            if proxy.id.eventID == rootEventID {
                reactions = Self.reactions(proxy, ownUserID: ownUserID)
                continue
            }
            guard let body = messageBody(proxy.content) else { continue }
            let sender = proxy.sender
            comments.append(PsstChannelComment(id: proxy.id.eventID ?? proxy.id.uniqueID.value,
                                               senderID: sender.id,
                                               senderName: sender.displayName ?? sender.id,
                                               body: body,
                                               timestamp: proxy.timestamp,
                                               isOwn: proxy.isOwn,
                                               isPending: proxy.id.eventID == nil))
        }
        return PsstChannelThread(comments: comments, reactions: reactions)
    }
}

// MARK: - Room screen session

@MainActor
final class PsstRoomsScreenSession: ObservableObject {
    @Published private(set) var channelFeed: PsstChannelFeed?
    @Published private(set) var canPostInChannel = false
    @Published private(set) var discussionOfChannel: String?
    @Published private(set) var topics: PsstTopicsViewModel?
    /// PSST (R-2701 B1): the welcome card for new members, and the re-post by admins after joins.
    @Published private(set) var welcome: PsstWelcomeRoomController?
    /// PSST (R-2701 F): the „Vysielačka“ bar while the walkie-talkie of the group / channel is on.
    @Published private(set) var ptt: PsstPTTRoomBar?

    /// Set by RoomScreenCoordinator.
    var openThread: ((String) -> Void)?
    var openRoom: ((String, [String]) -> Void)?

    private let roomProxy: JoinedRoomProxyProtocol
    private let userSession: UserSessionProtocol
    private var channelBackend: PsstChannelSDKBackend?
    private var topicsBackend: PsstTopicsSDKBackend?
    private var cancellables = Set<AnyCancellable>()
    // periphery:ignore - kept alive for the SDK state subscription
    private var stateSubscription: TaskHandle?
    private var isStopped = false

    init(roomProxy: JoinedRoomProxyProtocol, userSession: UserSessionProtocol) {
        self.roomProxy = roomProxy
        self.userSession = userSession

        let info = roomProxy.infoPublisher.value
        // PSST (R-2701 F; R-2701-UX A5): DMs too — a 1:1 walkie-talkie shows the header icon / bar once it is on.
        if !info.isSpace, !PsstPTTRoomRegistry.shared.isPTTRoom(roomProxy.id) {
            ptt = PsstPTTRoomBar(roomProxy: roomProxy)
        }
        guard !info.isDirect, !info.isSpace else { return }
        welcome = PsstWelcomeRoomController(roomProxy: roomProxy) // PSST (R-2701 B1)

        // Instant UI from what this device already knows, then the real state.
        let registry = PsstRoomsRegistry.shared
        if registry.kind(of: roomProxy.id) == .channel, let state = registry.channelState(roomProxy.id) {
            setUpChannel(state)
        } else if registry.kind(of: roomProxy.id) == .topics {
            setUpTopics(PsstTopicsState(enabled: true))
        }
        Task { await load() }
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        cancellables.removeAll()
        stateSubscription = nil
        if let channelFeed { PsstRoomsRuntime.shared.unregister(feed: channelFeed) }
        if let topics { PsstRoomsRuntime.shared.unregister(topics: topics) }
        channelBackend?.stop()
        welcome?.stop() // PSST (R-2701 B1)
        ptt?.stop() // PSST (R-2701 F)
    }

    private func load() async {
        guard let room = roomProxy as? PsstRoomStateAccess else { return }
        let registry = PsstRoomsRegistry.shared

        if let state = PsstChannelState(json: await PsstRoomsState.read(PsstRoomsEventType.channel, room: room)) {
            registry.markChannel(roomProxy.id, state: state)
            setUpChannel(state)
            return
        }
        if let discussion = PsstChannelDiscussionState(json: await PsstRoomsState.read(PsstRoomsEventType.channelDiscussion, room: room)) {
            registry.markDiscussion(roomProxy.id, channelRoomID: discussion.channelRoomID)
            discussionOfChannel = discussion.channelRoomID
            return
        }
        if registry.kind(of: roomProxy.id) == .channel || registry.kind(of: roomProxy.id) == .discussion {
            registry.clearKind(roomProxy.id)
        }
        let topicsState = PsstTopicsState(json: await PsstRoomsState.read(PsstRoomsEventType.topics, room: room))
        registry.setTopicsEnabled(topicsState.enabled, in: roomProxy.id)
        setUpTopics(topicsState)
        let roomID = roomProxy.id
        stateSubscription = room.psstSubscribeToStateEvents(eventType: PsstRoomsEventType.topics) { contentJSON, _ in
            Task { @MainActor in
                PsstRoomsRuntime.shared.topicModels[roomID]?.update(state: PsstTopicsState(json: contentJSON))
            }
        }
    }

    // MARK: Channel

    private func setUpChannel(_ state: PsstChannelState) {
        let info = roomProxy.infoPublisher.value
        canPostInChannel = info.powerLevels?.canOwnUserSendMessage(isEncrypted: info.isEncrypted) ?? false

        if let channelFeed {
            channelFeed.update(state: state)
        } else {
            let feed = PsstChannelFeed(channelRoomID: roomProxy.id, channelName: info.displayName ?? "",
                                       state: state, memberCount: info.joinedMembersCount)
            feed.openDiscussionRoom = { [weak self] roomID in
                self?.openRoom?(roomID, state.via)
            }
            channelFeed = feed
            PsstRoomsRuntime.shared.register(feed)

            roomProxy.infoPublisher
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak feed] info in
                    feed?.update(channelName: info.displayName ?? "", memberCount: info.joinedMembersCount)
                    self?.canPostInChannel = info.powerLevels?.canOwnUserSendMessage(isEncrypted: info.isEncrypted) ?? false
                }
                .store(in: &cancellables)
        }

        guard let feed = channelFeed, let discussionRoomID = state.discussionRoomID, channelBackend?.discussionRoomID != discussionRoomID else {
            return
        }
        channelBackend?.stop()
        let backend = PsstChannelSDKBackend(clientProxy: userSession.clientProxy, discussionRoomID: discussionRoomID,
                                            via: state.via, ownUserID: roomProxy.ownUserID, feed: feed)
        channelBackend = backend
        feed.backend = backend
        Task { await backend.start() }
    }

    // MARK: Topics

    private func setUpTopics(_ state: PsstTopicsState) {
        if let topics {
            topics.update(state: state)
            return
        }
        let model = PsstTopicsViewModel(roomID: roomProxy.id, state: state)
        let backend = PsstTopicsSDKBackend(roomProxy: roomProxy) { [weak self] rootEventID in
            self?.openThread?(rootEventID)
        }
        topicsBackend = backend
        model.backend = backend
        topics = model
        PsstRoomsRuntime.shared.register(model)

        // Topic roots in the loaded room timeline (the room screen subscribed the timeline before creating us).
        let ownTimeline = roomProxy.timeline
        ownTimeline.timelineItemProvider.updatePublisher
            // On the main queue (pagination states may arrive on any thread), at most every 0.2 s.
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .map { items, _ in PsstRoomsTimelineMapping.topics(items) }
            .sink { [weak model] observed in model?.update(observed: observed) }
            .store(in: &cancellables)
        model.update(observed: PsstRoomsTimelineMapping.topics(ownTimeline.timelineItemProvider.itemProxies))
    }
}

// MARK: - Channel backend (discussion room)

@MainActor
final class PsstChannelSDKBackend: PsstChannelBackend {
    let discussionRoomID: String
    let ownUserID: String
    private let via: [String]
    private let clientProxy: ClientProxyProtocol
    private weak var feed: PsstChannelFeed?
    private var discussion: JoinedRoomProxyProtocol?
    private var cancellables = Set<AnyCancellable>()
    private var openThreads: [String: TimelineProxyProtocol] = [:]
    private var joinTask: Task<Bool, Never>?

    init(clientProxy: ClientProxyProtocol, discussionRoomID: String, via: [String], ownUserID: String, feed: PsstChannelFeed) {
        self.clientProxy = clientProxy
        self.discussionRoomID = discussionRoomID
        self.via = via
        self.ownUserID = ownUserID
        self.feed = feed
    }

    /// Joins the discussion room (psst lab joins it automatically for channel members, see DECISIONS) and follows
    /// the anchors in its timeline.
    func start() async {
        guard await ensureDiscussionJoined(), let discussion else { return }
        let timeline = discussion.timeline
        timeline.timelineItemProvider.updatePublisher
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .map { [ownUserID] items, _ in PsstRoomsTimelineMapping.anchors(items, ownUserID: ownUserID) }
            .sink { [weak self] anchors in self?.feed?.update(anchors: anchors) }
            .store(in: &cancellables)
        feed?.update(anchors: PsstRoomsTimelineMapping.anchors(timeline.timelineItemProvider.itemProxies, ownUserID: ownUserID))
        // Load some history so that older posts show their comments too.
        _ = await timeline.paginateBackwards(requestSize: 100)
    }

    func stop() {
        cancellables.removeAll()
        openThreads.removeAll()
    }

    func ensureDiscussionJoined() async -> Bool {
        if discussion != nil { return true }
        // start() and the comments sheet may ask at the same time: join / subscribe only once.
        if let joinTask { return await joinTask.value }
        let task = Task { await self.joinDiscussion() }
        joinTask = task
        let joined = await task.value
        joinTask = nil
        return joined
    }

    private func joinDiscussion() async -> Bool {
        if case .joined(let proxy) = await clientProxy.roomForIdentifier(discussionRoomID) {
            await proxy.subscribeForUpdates()
            discussion = proxy
            return true
        }
        guard case .success = await clientProxy.joinRoom(discussionRoomID, via: via) else {
            MXLog.warning("PSST lab: could not join the discussion room of a channel")
            return false
        }
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(discussionRoomID) else { return false }
        await proxy.subscribeForUpdates()
        discussion = proxy
        return true
    }

    func sendDiscussionMessage(contentJSON: String) async -> String? {
        guard await ensureDiscussionJoined(), let sender = discussion as? PsstRoomRawEventSending else { return nil }
        return await sender.psstSendRawReturningEventID(eventType: PsstRoomsEventType.roomMessage, contentJSON: contentJSON)
    }

    func toggleReaction(anchorEventID: String, key: String) async -> Bool {
        guard await ensureDiscussionJoined(), let discussion else { return false }
        // The thread timeline contains the anchor (its root) even when the live timeline hasn't loaded it.
        if let threadTimeline = openThreads[anchorEventID],
           case .success = await threadTimeline.toggleReaction(key, to: .eventID(anchorEventID)) {
            return true
        }
        if case .success = await discussion.timeline.toggleReaction(key, to: .eventID(anchorEventID)) {
            return true
        }
        return false
    }

    func observeThread(anchorEventID: String, onUpdate: @escaping @MainActor (PsstChannelThread) -> Void) async -> PsstCancellable? {
        guard await ensureDiscussionJoined(), let discussion,
              case .success(let timeline) = await discussion.threadTimeline(eventID: anchorEventID) else {
            return nil
        }
        openThreads[anchorEventID] = timeline
        let ownUserID = ownUserID
        let observation = PsstCombineCancellable()
        timeline.timelineItemProvider.updatePublisher
            .receive(on: DispatchQueue.main)
            .map { items, _ in PsstRoomsTimelineMapping.thread(items, rootEventID: anchorEventID, ownUserID: ownUserID) }
            .sink { thread in onUpdate(thread) }
            .store(in: &observation.cancellables)
        onUpdate(PsstRoomsTimelineMapping.thread(timeline.timelineItemProvider.itemProxies, rootEventID: anchorEventID, ownUserID: ownUserID))
        observation.onCancel = { [weak self] in self?.openThreads[anchorEventID] = nil }
        return observation
    }
}

@MainActor
final class PsstCombineCancellable: PsstCancellable {
    var cancellables = Set<AnyCancellable>()
    var onCancel: (() -> Void)?

    func cancel() {
        cancellables.removeAll()
        onCancel?()
        onCancel = nil
    }
}

// MARK: - Topics backend

@MainActor
final class PsstTopicsSDKBackend: PsstTopicsBackend {
    private let roomProxy: JoinedRoomProxyProtocol
    private let onOpenThread: (String) -> Void

    init(roomProxy: JoinedRoomProxyProtocol, onOpenThread: @escaping (String) -> Void) {
        self.roomProxy = roomProxy
        self.onOpenThread = onOpenThread
    }

    var ownUserID: String { roomProxy.ownUserID }

    var canManageTopics: Bool {
        roomProxy.infoPublisher.value.powerLevels?.canOwnUser(sendStateEvent: stateEventTypeFromString(s: PsstRoomsEventType.topics)) ?? false
    }

    func sendMessage(contentJSON: String) async -> String? {
        guard let sender = roomProxy as? PsstRoomRawEventSending else { return nil }
        return await sender.psstSendRawReturningEventID(eventType: PsstRoomsEventType.roomMessage, contentJSON: contentJSON)
    }

    func sendTopicsState(contentJSON: String) async -> Bool {
        guard let room = roomProxy as? PsstRoomStateAccess else { return false }
        if case .success = await room.psstSendStateEvent(eventType: PsstRoomsEventType.topics, contentJSON: contentJSON) {
            return true
        }
        return false
    }

    func openThread(rootEventID: String) {
        onOpenThread(rootEventID)
    }
}

// MARK: - Channel creation

@MainActor
final class PsstChannelSDKCreator: PsstChannelCreator {
    private let clientProxy: ClientProxyProtocol

    init(clientProxy: ClientProxyProtocol) {
        self.clientProxy = clientProxy
    }

    var ownUserID: String { clientProxy.userID }

    func createRoom(_ spec: PsstRoomCreationSpec) async -> String? {
        let joinRule: JoinRule = switch spec.joinRule {
        case .publicJoin: .public
        case .invite: .invite
        case .restricted(let roomID): .restricted(rules: [.roomMembership(roomID: roomID)])
        case .knock: .knock // PSST (R-2701): "private — on approval" groups of a community
        }
        let levels = spec.powerLevels
        let parameters = CreateRoomParameters(name: spec.name,
                                              topic: spec.topic,
                                              isEncrypted: spec.isEncrypted,
                                              isDirect: false,
                                              visibility: .private, // never listed in the room directory
                                              preset: spec.preset == .publicChat ? .publicChat : .privateChat,
                                              userIDs: [],
                                              avatarURL: nil,
                                              powerLevelContentOverride: PowerLevels(usersDefault: levels.usersDefault,
                                                                                     eventsDefault: levels.eventsDefault,
                                                                                     stateDefault: levels.stateDefault,
                                                                                     ban: levels.ban,
                                                                                     kick: levels.kick,
                                                                                     redact: levels.redact,
                                                                                     invite: levels.invite,
                                                                                     notifications: nil,
                                                                                     users: [:],
                                                                                     events: levels.events),
                                              joinRuleOverride: joinRule,
                                              historyVisibilityOverride: .shared,
                                              aliasLocalPart: spec.aliasLocalPart,
                                              isSpace: false)
        switch await clientProxy.createRoom(parameters) {
        case .success(let roomID):
            return roomID
        case .failure(let error):
            MXLog.error("PSST lab: channel room creation failed: \(error)")
            return nil
        }
    }

    func sendState(roomID: String, eventType: String, contentJSON: String) async -> Bool {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID),
              let room = proxy as? PsstRoomStateAccess else {
            return false
        }
        if case .success = await room.psstSendStateEvent(eventType: eventType, contentJSON: contentJSON) {
            return true
        }
        return false
    }
}

// MARK: - Room details

@MainActor
final class PsstRoomsDetailsModel: ObservableObject {
    @Published private(set) var channelInfo: PsstChannelInfoModel?
    @Published private(set) var topics: PsstTopicsViewModel?
    /// PSST (R-2701 B1): "Uvítacia správa" for admins (groups and channels; not DMs).
    let welcome: PsstWelcomeDetailsModel?
    /// PSST (R-2701 F): the „Vysielačka“ toggle for admins (groups and channels; not DMs).
    let ptt: PsstPTTDetailsModel?

    private let roomProxy: JoinedRoomProxyProtocol
    private let notificationSettings: NotificationSettingsProxyProtocol
    private var topicsBackend: PsstTopicsSDKBackend?

    init(roomProxy: JoinedRoomProxyProtocol, notificationSettings: NotificationSettingsProxyProtocol) {
        self.roomProxy = roomProxy
        self.notificationSettings = notificationSettings
        let info = roomProxy.infoPublisher.value
        welcome = info.isDirect || info.isSpace ? nil : PsstWelcomeDetailsModel(roomProxy: roomProxy)
        ptt = info.isDirect || info.isSpace ? nil : PsstPTTDetailsModel(roomProxy: roomProxy)
        Task { await load() }
    }

    private func load() async {
        guard let room = roomProxy as? PsstRoomStateAccess else { return }
        let info = roomProxy.infoPublisher.value
        if let state = PsstChannelState(json: await PsstRoomsState.read(PsstRoomsEventType.channel, room: room)) {
            let server = PsstRoomsText.serverName(ofUserID: roomProxy.ownUserID) ?? "psst.pro"
            let model = PsstChannelInfoModel(memberCount: info.joinedMembersCount,
                                             link: PsstChannelSpecs.inviteLink(roomID: roomProxy.id, canonicalAlias: info.canonicalAlias,
                                                                               serverName: server),
                                             isMuted: await isMuted(roomProxy.id, isEncrypted: info.isEncrypted),
                                             discussionRoomID: state.discussionRoomID)
            let channelID = roomProxy.id
            let discussionID = state.discussionRoomID
            let settings = notificationSettings
            model.setMuted = { muted in
                await PsstRoomsDetailsModel.setMuted(muted, roomIDs: [channelID] + (discussionID.map { [$0] } ?? []), settings: settings)
            }
            #if canImport(UIKit)
            model.copyToPasteboard = { UIPasteboard.general.string = $0 }
            #endif
            channelInfo = model
            return
        }
        if PsstChannelDiscussionState(json: await PsstRoomsState.read(PsstRoomsEventType.channelDiscussion, room: room)) != nil {
            return
        }
        guard !info.isDirect else { return }
        let topicsState = PsstTopicsState(json: await PsstRoomsState.read(PsstRoomsEventType.topics, room: room))
        let model = PsstTopicsViewModel(roomID: roomProxy.id, state: topicsState)
        let backend = PsstTopicsSDKBackend(roomProxy: roomProxy) { _ in }
        topicsBackend = backend
        model.backend = backend
        topics = model
    }

    private func isMuted(_ roomID: String, isEncrypted: Bool) async -> Bool {
        guard let settings = try? await notificationSettings.getNotificationSettings(roomId: roomID, isEncrypted: isEncrypted, isOneToOne: false) else {
            return false
        }
        return settings.mode == .mute
    }

    private static func setMuted(_ muted: Bool, roomIDs: [String], settings: NotificationSettingsProxyProtocol) async -> Bool {
        do {
            // The channel must follow; the discussion room is best effort (the user may not have joined it yet).
            for (index, roomID) in roomIDs.enumerated() {
                do {
                    if muted {
                        try await settings.setNotificationMode(roomId: roomID, mode: .mute)
                    } else {
                        try await settings.restoreDefaultNotificationMode(roomId: roomID)
                    }
                } catch where index > 0 {
                    MXLog.warning("PSST lab: changing the discussion notification mode failed: \(error)")
                }
            }
            return true
        } catch {
            MXLog.error("PSST lab: changing the channel notification mode failed: \(error)")
            return false
        }
    }
}

struct PsstRoomsDetailsSections: View {
    @ObservedObject var model: PsstRoomsDetailsModel

    var body: some View {
        if let channelInfo = model.channelInfo {
            PsstChannelInfoSection(model: channelInfo)
        }
        if let topics = model.topics {
            PsstTopicsSettingsSection(model: topics)
        }
        if let welcome = model.welcome {
            PsstWelcomeDetailsSection(model: welcome) // PSST (R-2701 B1)
        }
        if let ptt = model.ptt {
            PsstPTTDetailsSection(model: ptt) // PSST (R-2701 F)
        }
    }
}

// MARK: - Room screen

extension View {
    /// PSST (L2-A): channel / discussion banner and topic tabs above the timeline, the comments sheet.
    func psstRooms(_ session: PsstRoomsScreenSession?) -> some View {
        modifier(PsstRoomsScreenModifier(session: session))
    }
}

private struct PsstRoomsScreenModifier: ViewModifier {
    let session: PsstRoomsScreenSession?

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if let session {
                    PsstRoomsTopBarHost(session: session)
                }
            }
            .background {
                if let session {
                    PsstRoomsCommentsHost(session: session)
                }
            }
    }
}

private struct PsstRoomsTopBarHost: View {
    @ObservedObject var session: PsstRoomsScreenSession

    var body: some View {
        VStack(spacing: 0) {
            PsstRoomTopBar(feed: session.channelFeed,
                           canPostInChannel: session.canPostInChannel,
                           discussionOfChannel: session.discussionOfChannel,
                           topics: session.topics) { [weak session] roomID in
                session?.openRoom?(roomID, [])
            }
            if let ptt = session.ptt {
                PsstPTTRoomBarHost(bar: ptt) // PSST (R-2701 F)
            }
            if let welcome = session.welcome {
                PsstWelcomeCardHost(controller: welcome) // PSST (R-2701 B1)
            }
        }
    }
}

private struct PsstRoomsCommentsHost: View {
    @ObservedObject var session: PsstRoomsScreenSession

    var body: some View {
        if let feed = session.channelFeed {
            PsstChannelCommentsHost(feed: feed)
        }
    }
}

// MARK: - "New channel" from the home screen

@MainActor
final class PsstRoomsRouter {
    static let shared = PsstRoomsRouter()

    private weak var navigationSplitCoordinator: NavigationSplitCoordinator?
    private var clientProxy: ClientProxyProtocol?
    private var openRoom: ((String) -> Void)?

    /// Called by ChatsTabFlowCoordinator, which owns the split coordinator of the chats tab.
    func register(_ coordinator: NavigationSplitCoordinator, clientProxy: ClientProxyProtocol, openRoom: @escaping (String) -> Void) {
        navigationSplitCoordinator = coordinator
        self.clientProxy = clientProxy
        self.openRoom = openRoom
    }

    /// PSST (R-2701-IOS C): `presenter` shows the sheet in another tab (the „Kanály“ tab); `onCreated` replaces opening the
    /// new channel in the chats tab.
    func openCreateChannel(on presenter: NavigationSplitCoordinator? = nil, onCreated: ((String) -> Void)? = nil) {
        guard let presenter = presenter ?? navigationSplitCoordinator, let clientProxy else {
            MXLog.error("PSST lab: new channel requested before the chats tab registered")
            return
        }
        let creator = PsstChannelSDKCreator(clientProxy: clientProxy)
        let coordinator = PsstChannelCreateCoordinator(creator: creator, ownUserID: clientProxy.userID) { [weak self, weak presenter] roomID in
            presenter?.setSheetCoordinator(nil)
            guard let roomID else { return }
            if let onCreated {
                onCreated(roomID)
            } else {
                self?.openRoom?(roomID)
            }
        }
        presenter.setSheetCoordinator(coordinator)
    }
}

final class PsstChannelCreateCoordinator: CoordinatorProtocol {
    private let creator: PsstChannelSDKCreator
    private let model: PsstChannelCreateViewModel
    private let onFinish: (String?) -> Void

    init(creator: PsstChannelSDKCreator, ownUserID: String, onFinish: @escaping (String?) -> Void) {
        self.creator = creator
        self.onFinish = onFinish
        model = PsstChannelCreateViewModel(creator: creator, ownUserID: ownUserID)
        model.onCreated = { channel in onFinish(channel.channelRoomID) }
    }

    func toPresentable() -> AnyView {
        AnyView(PsstChannelCreateView(model: model) { [onFinish] in onFinish(nil) })
    }
}

// MARK: - Room list

/// The channel / discussion / topics icon after the room name (HomeScreenRoomCell).
struct PsstRoomsListIcon: View {
    let roomID: String?

    var body: some View {
        PsstRoomKindIcon(roomID: roomID)
    }
}

/// The "New channel" toolbar button of the home screen.
struct PsstRoomsNewChannelButton: View {
    var body: some View {
        Button {
            PsstRoomsRouter.shared.openCreateChannel()
        } label: {
            Image(systemName: "megaphone")
        }
        .accessibilityLabel(roomsTr("home_new_channel"))
    }
}
