//
// Copyright 2026 psst
//
// SPDX-License-Identifier: AGPL-3.0-only
//

// PSST (L2-F): psst lab — the bridge between the PsstContacts package (custom contact names: map, merge, codec,
// sync engine, views; tested with `swift test` in Components/PsstContacts) and the Matrix Rust SDK / Element X types.
//
//   account data  eu.macet.psst.private_store  {"version":1,"room_id":"!…","created_ts":…}   (only where the names are)
//   private room  E2EE from creation, only the user; the names travel as Megolm-encrypted m.room.message m.notice
//                 with the `eu.macet.psst.nicknames` field (PsstNicknameCodec).
//
// The SDK has no secret-storage get/set or encrypted account data API (matrix_sdk_ffi 26.11.05: only
// accountData / setAccountData in the clear, and recovery/backup for keys), hence the private room.
//
// Where the names apply (hooks, each marked "PSST (L2-F)"): RoomSummaryProvider (DM names in the list, list search),
// RoomInfoProxy.displayName (room header, details, call screen, CallKit caller name), TimelineItemSender (timeline,
// replies, threads, last message in the list, search index), RoomMemberProxy (member lists, member details, mention
// suggestions), LabMeshModel (LoRa titles and the local LoRa notification).
//

import Combine
import Foundation
import MatrixRustSDK
import PsstContacts
import PsstLabUI
import PsstTools
import SwiftUI
import UIKit

// MARK: - Session

@MainActor
final class PsstContactsSession {
    static let shared = PsstContactsSession()

    let sync = PsstNicknameSync(store: .shared)
    private var backend: PsstContactsBackend?
    private var userID: String?
    private var cancellables = Set<AnyCancellable>()

    /// Called by the home screen; safe to call repeatedly.
    func configure(clientProxy: ClientProxyProtocol) {
        guard clientProxy.userID != userID || backend == nil else { return }
        userID = clientProxy.userID
        cancellables.removeAll()

        let backend = PsstContactsBackend(clientProxy: clientProxy)
        self.backend = backend
        sync.attach(backend)

        LabMeshModel.shared.matrixNameOverride = { PsstNicknameStore.shared.nickname(for: $0) }

        // Retry (keys arriving on a fresh device, offline edits) every minute and on returning to the foreground.
        Timer.publish(every: 60, on: .main, in: .common)
            .autoconnect()
            .map { _ in () }
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification).map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in _ = self?.sync.refresh() }
            .store(in: &cancellables)
    }

    func makeProfileModel(userID: String, originalName: String?) -> PsstNicknameProfileModel {
        PsstNicknameProfileModel(userID: userID,
                                 originalName: originalName,
                                 store: .shared,
                                 statusPublisher: sync.$status.eraseToAnyPublisher(),
                                 initialStatus: sync.status) { [weak self] name in
            _ = self?.sync.setNickname(name, for: userID)
        }
    }
}

// MARK: - Profile section (room member details, user profile)

struct PsstContactsProfileSection: View {
    @StateObject private var model: PsstNicknameProfileModel
    private let shownName: String?

    private let shownNameIsOriginal: Bool

    /// - Parameters:
    ///   - shownName: the name the screen got for this person.
    ///   - shownNameIsOriginal: false for a room member (its name already carries my custom name; the original one is
    ///     then taken from what the hooks saw), true for a profile fetched from the server.
    init(userID: String, shownName: String?, shownNameIsOriginal: Bool = false) {
        let store = PsstNicknameStore.shared
        let original = shownNameIsOriginal || store.nickname(for: userID) == nil ? shownName : store.originalName(for: userID)
        _model = StateObject(wrappedValue: PsstContactsSession.shared.makeProfileModel(userID: userID, originalName: original))
        self.shownName = shownName
        self.shownNameIsOriginal = shownNameIsOriginal
    }

    var body: some View {
        PsstNicknameSection(model: model)
            .onChange(of: shownName) { _, newValue in
                if shownNameIsOriginal || model.nickname == nil { model.updateOriginalName(newValue) }
            }
    }
}

// MARK: - Backend

@MainActor
final class PsstContactsBackend: PsstPrivateStoreBackend {
    let ownUserID: String
    private weak var clientProxy: ClientProxyProtocol?
    /// The private room, kept alive while observed (its live timeline brings the other devices' snapshots).
    private var room: JoinedRoomProxyProtocol?

    init(clientProxy: ClientProxyProtocol) {
        self.clientProxy = clientProxy
        ownUserID = clientProxy.userID
    }

    private var account: PsstAccountDataAccess? {
        clientProxy as? PsstAccountDataAccess
    }

    func fetchPointer() async -> PsstPointerFetch {
        guard let account else { return .failed }
        switch await account.psstFetchAccountData(eventType: PsstContactsEventType.privateStore) {
        case .content(let json): return .content(json)
        case .notSet: return .notSet
        case .failed: return .failed
        }
    }

    func localPointer() async -> String? {
        await account?.psstAccountData(eventType: PsstContactsEventType.privateStore)
    }

    func writePointer(_ contentJSON: String) async -> Bool {
        await account?.psstSetAccountData(eventType: PsstContactsEventType.privateStore, content: contentJSON) ?? false
    }

    func createPrivateRoom(name: String, topic: String) async -> String? {
        guard let clientProxy else { return nil }
        let parameters = CreateRoomParameters(name: name,
                                              topic: topic,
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
        // Wait (up to ~10 s) for the sync to bring the new room, so the first names go out at once.
        for _ in 0..<20 {
            if case .joined = await clientProxy.roomForIdentifier(roomID) { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return roomID
    }

    func state(ofRoom roomID: String) async -> PsstPrivateRoomState {
        guard let clientProxy, let roomType = await clientProxy.roomForIdentifier(roomID) else { return .unknown }
        switch roomType {
        case .joined(let joined):
            // Only me (joined + invited): a room somebody else is in or invited to is not private any more.
            guard joined.infoPublisher.value.activeMembersCount <= 1 else { return .unusable }
            switch await (joined as? PsstToolsRoomEncryption)?.psstToolsEncryption() ?? .unknown {
            case .encrypted:
                room = joined
                return .usable
            case .notEncrypted:
                return .unusable
            case .unknown:
                return .unknown
            }
        case .left, .banned:
            return .unusable
        case .invited, .knocked:
            return .unknown
        }
    }

    func loadSnapshots(roomID: String) async -> PsstSnapshotLoad {
        guard let clientProxy, case .joined(let joined) = await clientProxy.roomForIdentifier(roomID) else { return .failed }
        room = joined
        await joined.subscribeForUpdates()
        try? await Task.sleep(for: .milliseconds(300)) // let the item provider apply the cached items
        var found = Self.snapshots(in: joined.timeline.timelineItemProvider.itemProxies, ownUserID: ownUserID)
        // Each snapshot holds the whole map, so the newest readable one is enough; page back a little if none.
        var pages = 0
        while found.contents.isEmpty, pages < 3 {
            pages += 1
            if case .failure = await joined.timeline.paginateBackwards(requestSize: 50) { break }
            try? await Task.sleep(for: .milliseconds(500))
            found = Self.snapshots(in: joined.timeline.timelineItemProvider.itemProxies, ownUserID: ownUserID)
        }
        if found.contents.isEmpty, found.undecryptable > 0 { return .undecryptable }
        return .loaded(found.contents)
    }

    func send(roomID: String, contentJSON: String) async -> Bool {
        guard let clientProxy, case .joined(let joined) = await clientProxy.roomForIdentifier(roomID),
              let raw = joined as? PsstRoomStateAccess else {
            return false
        }
        // Last line of defence: the names only ever go into an encrypted room with nobody else in it.
        guard joined.infoPublisher.value.activeMembersCount <= 1,
              await (joined as? PsstToolsRoomEncryption)?.psstToolsEncryption() == .encrypted else {
            MXLog.error("PSST (L2-F): refusing to send custom names to a room that is not private and encrypted")
            return false
        }
        if case .success = await raw.psstSendMessageEvent(eventType: PsstContactsEventType.roomMessage, contentJSON: contentJSON) {
            return true
        }
        return false
    }

    func observe(roomID: String, onSnapshot: @escaping @MainActor (String) -> Void) -> AnyObject? {
        guard let room, room.id == roomID else { return nil }
        let ownUserID = ownUserID
        var delivered = Set<String>()
        return room.timeline.timelineItemProvider.updatePublisher
            .receive(on: DispatchQueue.main)
            .sink { update in
                for (eventID, json) in Self.snapshots(in: update.0, ownUserID: ownUserID).byEventID where !delivered.contains(eventID) {
                    delivered.insert(eventID)
                    onSnapshot(json)
                }
            }
    }

    /// The decrypted snapshots the user sent (original event JSON) and how many of the user's messages are still
    /// undecryptable.
    private static func snapshots(in items: [TimelineItemProxy], ownUserID: String)
        -> (contents: [String], byEventID: [(String, String)], undecryptable: Int) {
        var byEventID: [(String, String)] = []
        var undecryptable = 0
        for case .event(let event) in items where event.sender.id == ownUserID {
            guard case .msgLike(let content) = event.content else { continue }
            switch content.kind {
            case .unableToDecrypt:
                undecryptable += 1
            case .message:
                guard case .eventId(let eventID) = event.item.eventOrTransactionId,
                      let json = event.debugInfo.originalJSON,
                      json.contains(PsstContactsEventType.nicknamesField) else { continue }
                byEventID.append((eventID, json))
            default:
                continue
            }
        }
        return (byEventID.map(\.1), byEventID, undecryptable)
    }
}
