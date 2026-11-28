//
// PSST (L2-E): psst lab — clear chat history without leaving the chat. All logic, models and screens live in
// Components/PsstHistory (tested with `swift test`); this file only connects them to the session (homeserver URL and
// access token, room info / power levels from the SDK), the navigation (a sheet on the chats split coordinator, like
// PsstToolsBridge), the timeline (items before the cutoff are not shown), the room list preview and the local search
// index of PsstTools. See DECISIONS.md L2-E…, LAB-TELEGRAM.md.
//

import Combine
import Foundation
import MatrixRustSDK
import PsstHistory
import PsstTools
import SwiftUI

/// Hosts the clear-history sheet as a coordinator.
final class PsstHistoryHostCoordinator: CoordinatorProtocol {
    private let view: AnyView

    init(_ view: AnyView) {
        self.view = view
    }

    func toPresentable() -> AnyView {
        view
    }
}

@MainActor
final class PsstHistoryRouter {
    static let shared = PsstHistoryRouter()

    private weak var navigationSplitCoordinator: NavigationSplitCoordinator?
    private var clientProxy: ClientProxyProtocol?
    /// Models of clears that are running (kept while the sheet is closed, so reopening shows the progress).
    private var models: [String: ClearHistoryModel] = [:]

    /// Called by ChatsTabFlowCoordinator, which owns the split coordinator of the chats tab.
    func register(_ coordinator: NavigationSplitCoordinator, clientProxy: ClientProxyProtocol) {
        navigationSplitCoordinator = coordinator
        let isNewAccount = self.clientProxy?.userID != clientProxy.userID
        self.clientProxy = clientProxy
        guard isNewAccount else { return }

        let userID = clientProxy.userID
        // Local copies outside the timeline: the psst lab search index drops the room's rows up to the cutoff.
        HistoryCutoffStore.shared.setAdvanceHandler { roomID, marker in
            SearchIndexFeeder.shared.removeRoom(accountID: userID, roomID: roomID, upTo: marker.clearedBeforeTimestamp)
        }
        let service = PsstHistoryGlue.service(userID: userID)
        Task {
            // Cutoffs set on another device (for the room list previews), then "for everyone" clears that were
            // interrupted (app closed): they continue with the same cutoff, already redacted events are skipped.
            await service.refreshIndex()
            for job in HistoryRedactionJobStore.shared.pending where models[job.roomID] == nil {
                MXLog.info("PSST history: resuming the clear of \(job.roomID)")
                _ = try? await service.run(job) { _ in }
            }
        }
    }

    /// Room list (context menu, swipe) and room details.
    func presentClearHistory(roomID: String) {
        if let model = models[roomID], model.isWorking {
            present(model)
            return
        }
        guard let clientProxy else {
            MXLog.error("PSST history: requested before the chats tab registered")
            return
        }
        Task {
            guard case .joined(let roomProxy) = await clientProxy.roomForIdentifier(roomID) else { return }
            let info = roomProxy.infoPublisher.value
            let ownUserID = roomProxy.ownUserID
            // The decision comes from the room's current power levels as the SDK knows them (it also handles room v12
            // creators); without power levels the conservative fallback of the package is used.
            let permissions: RedactionPermissions
            if let powerLevels = info.powerLevels {
                let values = powerLevels.values
                let ownLevel = powerLevels.userPowerLevels[ownUserID] ?? values.usersDefault
                permissions = RedactionPermissions(canRedactOwn: powerLevels.canOwnUserRedactOwn(),
                                                   canRedactOthers: powerLevels.canOwnUserRedactOther(),
                                                   ownLevel: Int(clamping: ownLevel),
                                                   redactLevel: Int(clamping: values.redact))
            } else {
                permissions = RedactionPermissions(powerLevelsContent: nil, ownUserID: ownUserID)
            }
            let scope = RedactionScope.resolve(permissions: permissions, isOneToOne: info.isDM)
            let roomName = info.displayName ?? roomID
            let service = PsstHistoryGlue.service(userID: ownUserID)
            let actions = ClearHistoryActions(clearForMe: { try await service.clearForMe(roomID: roomID) },
                                              clearForEveryone: { progress in
                                                  try await service.clearForEveryone(roomID: roomID, scope: scope, progress: progress)
                                              })
            let model = ClearHistoryModel(roomID: roomID, roomName: roomName, otherName: info.isDM ? roomName : nil,
                                          scope: scope, actions: actions)
            models[roomID] = model
            present(model)
        }
    }

    private func present(_ model: ClearHistoryModel) {
        guard let navigationSplitCoordinator else { return }
        let roomID = model.roomID
        let sheet = ClearHistorySheet(model: model, onClose: { [weak self] in self?.dismiss(roomID: roomID) })
        navigationSplitCoordinator.setSheetCoordinator(PsstHistoryHostCoordinator(AnyView(sheet))) { [weak self] in
            self?.forgetIfIdle(roomID: roomID)
        }
    }

    private func dismiss(roomID: String) {
        navigationSplitCoordinator?.setSheetCoordinator(nil)
        forgetIfIdle(roomID: roomID)
    }

    private func forgetIfIdle(roomID: String) {
        if let model = models[roomID], !model.isWorking {
            models[roomID] = nil
        }
    }
}

nonisolated enum PsstHistoryGlue {
    static func session(userID: String) -> HistoryServerSession? {
        guard let session = PsstStateFetcher.shared.session(userID: userID),
              let url = URL(string: session.homeserverURL) else { return nil }
        return HistoryServerSession(homeserverURL: url, accessToken: session.accessToken, userID: userID)
    }

    static func service(userID: String) -> HistoryClearService {
        HistoryClearService(server: MatrixHistoryServer(session: { session(userID: userID) }), ownUserID: userID)
    }

    /// Room opened: reads its marker (room account data) from the server — cleared on another device.
    static func refresh(roomID: String, userID: String) {
        let service = service(userID: userID)
        Task { await service.refresh(roomID: roomID) }
    }
}

/// Timeline, room list and leave-dialog hooks.
nonisolated enum PsstHistoryTimeline {
    /// Posted on the main thread with the room ID as `object` when a room's cutoff advanced.
    static let didChangeNotification = HistoryCutoffStore.didChangeNotification

    static var leaveWarning: String {
        PsstHistoryTexts.leaveWarning
    }

    static var actionTitle: String {
        PsstHistoryTexts.action
    }

    /// The items still shown, and whether the loaded items already reach the cutoff (no need to paginate further back).
    static func visibleItems(_ items: [RoomTimelineItemProtocol], roomID: String) -> (items: [RoomTimelineItemProtocol], reachesCutoff: Bool) {
        guard let marker = HistoryCutoffStore.shared.marker(for: roomID) else { return (items, false) }

        var reachesCutoff = false
        // Collapsed groups (e.g. membership changes) keep only their visible members.
        let unfolded: [RoomTimelineItemProtocol] = items.compactMap { item in
            guard let group = item as? CollapsibleTimelineItem else { return item }
            let visible = group.items.filter { inner in
                guard let event = inner as? EventBasedTimelineItemProtocol else { return true }
                return !marker.hides(date: event.timestamp, eventID: event.id.eventID)
            }
            if visible.count != group.items.count { reachesCutoff = true }
            if visible.isEmpty { return nil }
            return visible.count == group.items.count ? group : CollapsibleTimelineItem(items: visible)
        }

        let entries = unfolded.map(entry)
        reachesCutoff = reachesCutoff || HistoryCutoffFilter.reachesCutoff(entries, marker: marker)
        let visible = HistoryCutoffFilter.visibleIndices(entries, marker: marker).map { unfolded[$0] }
        return (visible, reachesCutoff)
    }

    private static func entry(_ item: RoomTimelineItemProtocol) -> HistoryTimelineEntry {
        if let event = item as? EventBasedTimelineItemProtocol {
            return .event(timestamp: event.timestamp, eventID: event.id.eventID)
        }
        if let group = item as? CollapsibleTimelineItem {
            guard let newest = group.items.compactMap({ ($0 as? EventBasedTimelineItemProtocol)?.timestamp }).max() else { return .other }
            return .event(timestamp: newest, eventID: nil)
        }
        if item is SeparatorRoomTimelineItem { return .dayDivider }
        if item is ReadMarkerRoomTimelineItem { return .readMarker }
        return .other
    }

    /// Room list: the preview of a chat whose newest event lies before the cutoff.
    static func lastMessage(roomID: String, lastMessageDate: Date?, lastMessage: AttributedString?) -> AttributedString? {
        guard HistoryCutoffFilter.hidesPreview(lastMessageDate: lastMessageDate, marker: HistoryCutoffStore.shared.marker(for: roomID)) else {
            return lastMessage
        }
        return AttributedString(PsstHistoryTexts.clearedPreview)
    }

    /// Search index feed: cleared messages are never indexed again.
    static func isCleared(roomID: String, timestamp: Date) -> Bool {
        HistoryCutoffStore.shared.marker(for: roomID)?.hides(date: timestamp, eventID: nil) ?? false
    }
}
