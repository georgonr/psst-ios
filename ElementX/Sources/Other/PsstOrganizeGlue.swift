//
// PSST (L2-B): psst lab — the bridge between the PsstOrganize package (folders, saved messages, no forwarding;
// all logic, codecs, view models and views, tested with `swift test` in Components/PsstOrganize) and the
// Matrix Rust SDK / Element X types.
//
//   account data  eu.macet.psst.folders, eu.macet.psst.saved_messages  (ClientProxy: PsstAccountDataAccess)
//   room state    eu.macet.psst.no_forward                             (JoinedRoomProxy: PsstRoomStateAccess)
//   room state    eu.macet.psst.channel (read only, for the "Channels" folder rule)
//
// The SDK has no observer for custom global account data, so the account data is re-read from the local store
// (filled by the sync) every 30 s while the room list is shown, on returning to the foreground and before
// every write; saved-room creation additionally reads the server copy first.
//

import Combine
import Foundation
import MatrixRustSDK
import PsstOrganize
import UIKit

// MARK: - Account data access

/// Implemented by `ClientProxy` (which owns the SDK client).
protocol PsstAccountDataAccess: AnyObject {
    var psstUserID: String { get }
    /// Homeserver URL and access token for direct client-server API reads.
    func psstSession() -> (homeserverURL: String, accessToken: String)?
    /// The content JSON of a global account data event in the local store (nil = not set / not synced yet).
    func psstAccountData(eventType: String) async -> String?
    func psstSetAccountData(eventType: String, content: String) async -> Bool
}

enum PsstAccountDataFetch {
    case content(String)
    case notSet
    case failed
}

extension PsstAccountDataAccess {
    /// `GET /_matrix/client/v3/user/{userId}/account_data/{type}` — the server copy, used before creating anything.
    func psstFetchAccountData(eventType: String) async -> PsstAccountDataFetch {
        guard let session = psstSession(), var components = URLComponents(string: session.homeserverURL) else { return .failed }
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let user = psstUserID.addingPercentEncoding(withAllowedCharacters: allowed) ?? psstUserID
        let type = eventType.addingPercentEncoding(withAllowedCharacters: allowed) ?? eventType
        let basePath = components.percentEncodedPath.hasSuffix("/") ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = basePath + "/_matrix/client/v3/user/\(user)/account_data/\(type)"
        guard let url = components.url else { return .failed }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200: return .content(String(data: data, encoding: .utf8) ?? "{}")
            case 404: return .notSet
            default: return .failed
            }
        } catch {
            MXLog.warning("PSST: account data fetch \(eventType) failed: \(error)")
            return .failed
        }
    }
}

// MARK: - Session (folders + saved messages)

@MainActor
final class PsstOrganizeSession {
    static let shared = PsstOrganizeSession()

    let folders = PsstFoldersModel()
    let saved = PsstSavedMessagesModel()

    private weak var clientProxy: ClientProxyProtocol?
    private var userID: String?
    private var cancellables = Set<AnyCancellable>()
    private var openRoomHandler: ((String) -> Void)?
    /// The saved-messages record kept for the account data, nil until known.
    private var savedRecord: PsstSavedMessagesRecord?
    private var resolveTask: Task<String?, Never>?

    private init() {
        saved.resolveRoom = { [weak self] create in await self?.resolveSavedRoom(create: create) }
        saved.openRoom = { [weak self] roomID in self?.openRoomHandler?(roomID) }
    }

    /// Called by the home screen; safe to call repeatedly.
    func configure(clientProxy: ClientProxyProtocol, openRoom: @escaping (String) -> Void) {
        openRoomHandler = openRoom
        guard clientProxy.userID != userID || self.clientProxy == nil else { return }
        self.clientProxy = clientProxy
        userID = clientProxy.userID
        cancellables.removeAll()
        savedRecord = nil
        folders.applyRemote(json: nil)
        folders.selectedFolderID = nil
        saved.update(PsstSavedRowState())

        let account = clientProxy as? PsstAccountDataAccess
        folders.persist = { [weak account] json in
            await account?.psstSetAccountData(eventType: PsstOrganizeEventType.folders, content: json) ?? false
        }
        let ownUserID = clientProxy.userID
        folders.channelLookup = { roomID -> Bool? in
            switch await PsstStateFetcher.shared.fetch(userID: ownUserID, roomID: roomID, eventType: PsstOrganizeEventType.channel) {
            case .content(let json):
                return PsstOrganizeSession.isChannelContent(json)
            case .notSet:
                return false
            case .failed:
                return nil
            }
        }

        // PSST (R-2701-IOS C): the „Kanály“ tab lists all channels, not only those of a channel folder.
        folders.detectsAllChannels = true

        clientProxy.staticRoomSummaryProvider.roomListPublisher
            .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] summaries in self?.updateRooms(summaries) }
            .store(in: &cancellables)

        Timer.publish(every: 30, on: .main, in: .common)
            .autoconnect()
            .map { _ in () }
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification).map { _ in () })
            .sink { [weak self] _ in Task { await self?.refreshAccountData() } }
            .store(in: &cancellables)

        Task { await refreshAccountData() }
    }

    /// A channel's state content (any non-empty object counts; the channels feature owns its schema).
    nonisolated static func isChannelContent(_ json: String) -> Bool {
        guard let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return !object.isEmpty
    }

    // MARK: Home screen helpers

    /// The saved room is pinned (and left out of the regular list) only in the plain "All" list.
    func showsPinnedSaved(isSearching: Bool, hasSpaceFilter: Bool, isFiltering: Bool) -> Bool {
        !isSearching && !hasSpaceFilter && !isFiltering && folders.selectedFolderID == nil
    }

    var pinnedSavedRoomID: String? { saved.roomID }

    // MARK: Rooms

    private func updateRooms(_ summaries: [RoomSummary]) {
        folders.updateChats(summaries.compactMap { summary -> PsstChatInfo? in
            guard summary.isJoined, !summary.isSpace, !summary.isTombstoned else { return nil }
            return PsstChatInfo(id: summary.id,
                                name: summary.name,
                                kind: summary.isDirect ? .direct : .group,
                                isUnread: summary.hasUnreadNotifications || summary.hasUnreadMentions || summary.isMarkedUnread,
                                isMuted: summary.isMuted)
        })
        updateSavedRow(summaries)
    }

    private func updateSavedRow(_ summaries: [RoomSummary]? = nil) {
        guard let roomID = savedRecord?.roomID else {
            saved.update(PsstSavedRowState())
            return
        }
        let list = summaries ?? clientProxy?.staticRoomSummaryProvider.roomListPublisher.value ?? []
        guard let summary = list.first(where: { $0.id == roomID }), summary.isJoined else {
            saved.update(PsstSavedRowState()) // left or not synced yet → offer to (re)create
            return
        }
        saved.update(PsstSavedRowState(roomID: roomID,
                                       lastMessage: summary.lastMessage.map { String($0.characters) },
                                       lastMessageDate: summary.lastMessageDate,
                                       unreadCount: Int(summary.unreadMessagesCount)))
    }

    // MARK: Account data

    private var createdHereKey: String { "psstSavedMessagesCreatedHere.\(userID ?? "")" }

    private var createdHere: PsstSavedMessagesRecord? {
        get { PsstSavedMessagesRecord.decode(UserDefaults.standard.string(forKey: createdHereKey)) }
        set { UserDefaults.standard.set(newValue?.encoded(), forKey: createdHereKey) }
    }

    func refreshAccountData() async {
        guard let account = clientProxy as? PsstAccountDataAccess else { return }
        folders.applyRemote(json: await account.psstAccountData(eventType: PsstOrganizeEventType.folders))

        let local = PsstSavedMessagesRecord.decode(await account.psstAccountData(eventType: PsstOrganizeEventType.savedMessages))
        // Only a room this device created and is still in may compete (a left room must never win back).
        let joinedIDs = Set((clientProxy?.staticRoomSummaryProvider.roomListPublisher.value ?? []).filter(\.isJoined).map(\.id))
        let mine = createdHere.flatMap { joinedIDs.contains($0.roomID) ? $0 : nil }
        guard resolveTask == nil else { return } // a creation is in progress; it applies the result itself
        await apply(PsstSavedMessagesResolution.resolve(server: local, createdHere: mine), account: account)
    }

    private func apply(_ resolution: PsstSavedMessagesResolution, account: PsstAccountDataAccess) async {
        if case .useAndWrite(let record) = resolution {
            _ = await account.psstSetAccountData(eventType: PsstOrganizeEventType.savedMessages, content: record.encoded())
        }
        savedRecord = resolution.record
        folders.savedRoomID = savedRecord?.roomID
        updateSavedRow()
    }

    /// The saved room's ID: from the server's account data (authoritative), or — when `create` is true and there is
    /// none (or the user has left it) — a newly created encrypted room. Re-checks the server after creating so that
    /// a room created by another device at the same time is detected (oldest wins, see PsstSavedMessagesRecord).
    func resolveSavedRoom(create: Bool) async -> String? {
        if let resolveTask { return await resolveTask.value } // tap on the row and "Save" at the same time: one room
        let task = Task { await performResolveSavedRoom(create: create) }
        resolveTask = task
        let roomID = await task.value
        resolveTask = nil
        return roomID
    }

    private func performResolveSavedRoom(create: Bool) async -> String? {
        guard let clientProxy, let account = clientProxy as? PsstAccountDataAccess else { return nil }

        var server: PsstSavedMessagesRecord?
        switch await account.psstFetchAccountData(eventType: PsstOrganizeEventType.savedMessages) {
        case .content(let json): server = PsstSavedMessagesRecord.decode(json)
        case .notSet: server = nil
        case .failed: server = PsstSavedMessagesRecord.decode(await account.psstAccountData(eventType: PsstOrganizeEventType.savedMessages))
        }

        // A recorded room the user is no longer in can't be used (a private room without members is dead).
        if let record = server, await !isJoined(record.roomID, clientProxy: clientProxy) { server = nil }
        var mine = createdHere
        if let record = mine, await !isJoined(record.roomID, clientProxy: clientProxy) {
            mine = nil
            createdHere = nil
        }

        let resolution = PsstSavedMessagesResolution.resolve(server: server, createdHere: mine)
        if resolution != .create {
            await apply(resolution, account: account)
            return savedRecord?.roomID
        }
        guard create else { return nil }

        let parameters = CreateRoomParameters(name: PsstOrganizeL10n.tr("org_saved_room_name"),
                                              topic: PsstOrganizeL10n.tr("org_saved_room_topic"),
                                              isEncrypted: true, // m.room.encryption in the initial state
                                              isDirect: false,
                                              visibility: .private,
                                              preset: .privateChat,
                                              userIDs: [], // only the user
                                              avatarURL: nil,
                                              powerLevelContentOverride: nil,
                                              joinRuleOverride: nil,
                                              historyVisibilityOverride: nil,
                                              aliasLocalPart: nil,
                                              isSpace: false)
        guard case .success(let roomID) = await clientProxy.createRoom(parameters) else { return nil }
        let record = PsstSavedMessagesRecord(roomID: roomID, createdTimestamp: UInt64(Date.now.timeIntervalSince1970 * 1000))
        createdHere = record

        // Race check: another device may have written its room in the meantime.
        var latest: PsstSavedMessagesRecord?
        if case .content(let json) = await account.psstFetchAccountData(eventType: PsstOrganizeEventType.savedMessages) {
            latest = PsstSavedMessagesRecord.decode(json)
        }
        await apply(PsstSavedMessagesResolution.resolve(server: latest, createdHere: record), account: account)
        return savedRecord?.roomID
    }

    private func isJoined(_ roomID: String, clientProxy: ClientProxyProtocol) async -> Bool {
        if case .joined = await clientProxy.roomForIdentifier(roomID) { return true }
        return false
    }

    // MARK: Saving a message

    /// Copies a message into the saved room: text as a quote (sender · room · time), media by re-sending the same
    /// encrypted content (Element X's forwarding path — the file stays the same encrypted upload) plus a notice.
    func save(_ item: EventBasedTimelineItemProtocol, from roomProxy: JoinedRoomProxyProtocol,
              timelineController: TimelineControllerProtocol) async -> Bool {
        guard item.isForwardable, !PsstNoForwardStore.shared.isEnabled(roomProxy.id),
              let clientProxy, let savedRoomID = await resolveSavedRoom(create: true),
              case let .joined(target) = await clientProxy.roomForIdentifier(savedRoomID),
              let rawTarget = target as? PsstRoomStateAccess else {
            return false
        }

        let source = PsstSavedMessageSource(roomID: roomProxy.id,
                                            roomName: roomProxy.infoPublisher.value.displayName ?? roomProxy.id,
                                            eventID: item.id.eventID,
                                            senderID: item.sender.id,
                                            senderName: item.sender.displayName ?? "",
                                            date: item.timestamp)

        if item is TextRoomTimelineItem || item is NoticeRoomTimelineItem || item is EmoteRoomTimelineItem {
            let content = PsstSavedMessageContent.quote(text: item.body, source: source)
            return await rawTarget.psstSendMessageEvent(eventType: "m.room.message", contentJSON: PsstSavedMessageContent.json(content)).isSuccess
        }

        guard let content = await timelineController.messageEventContent(for: item.id),
              case .success = await target.timeline.sendMessageEventContent(content) else {
            return false
        }
        let notice = PsstSavedMessageContent.mediaAttribution(source: source)
        _ = await rawTarget.psstSendMessageEvent(eventType: "m.room.message", contentJSON: PsstSavedMessageContent.json(notice))
        return true
    }
}

private extension Result {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}

// MARK: - No forwarding

extension TimelineItemMenuAction {
    /// Actions that are taken away in a room with `eu.macet.psst.no_forward` on.
    var psstIsRestrictedByNoForward: Bool {
        switch self {
        case .forward, .copy, .copyCaption, .translate, .downloadMedia, .psstSaveToSaved:
            true
        default:
            false
        }
    }
}

enum PsstNoForwardSync {
    /// Loads the room's value (local store, then the server) and follows its changes. Keep the handles.
    static func start(_ roomProxy: JoinedRoomProxyProtocol) -> [TaskHandle] {
        guard let room = roomProxy as? PsstRoomStateAccess else { return [] }
        let roomID = room.id
        let userID = room.ownUserID
        let eventType = PsstOrganizeEventType.noForward

        let handle = room.psstSubscribeToStateEvents(eventType: eventType) { contentJSON, timestamp in
            PsstNoForwardStore.shared.apply(roomID: roomID, enabled: PsstNoForwardContent.isEnabled(json: contentJSON), timestamp: timestamp)
        }

        Task {
            for event in await room.psstLocalStateEvents(eventType: eventType) {
                PsstNoForwardStore.shared.apply(roomID: roomID, enabled: PsstNoForwardContent.isEnabled(json: event.contentJSON), timestamp: event.timestamp)
            }
            switch await PsstStateFetcher.shared.fetch(userID: userID, roomID: roomID, eventType: eventType) {
            case .content(let json):
                PsstNoForwardStore.shared.apply(roomID: roomID, enabled: PsstNoForwardContent.isEnabled(json: json), timestamp: 0)
            case .notSet:
                PsstNoForwardStore.shared.apply(roomID: roomID, enabled: false, timestamp: 0)
            case .failed:
                break // offline: keep what is known
            }
        }
        return handle.map { [$0] } ?? []
    }

    /// The room details toggle, wired to the room (admins only — power level for the state event).
    static func makeSettingModel(roomProxy: JoinedRoomProxyProtocol) -> PsstNoForwardSettingModel {
        let canEdit = (roomProxy is PsstRoomStateAccess)
            && (roomProxy.infoPublisher.value.powerLevels?.canOwnUser(sendStateEvent: stateEventTypeFromString(s: PsstOrganizeEventType.noForward)) ?? false)
        let model = PsstNoForwardSettingModel(roomID: roomProxy.id, canEdit: canEdit)
        model.keepAlive = start(roomProxy)
        model.send = { enabled in
            guard let room = roomProxy as? PsstRoomStateAccess else { return false }
            if case .success = await room.psstSendStateEvent(eventType: PsstOrganizeEventType.noForward,
                                                              contentJSON: PsstNoForwardContent.json(enabled: enabled)) {
                return true
            }
            return false
        }
        return model
    }
}
