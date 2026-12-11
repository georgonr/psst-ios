//
// Copyright 2026 psst
//
// SPDX-License-Identifier: AGPL-3.0-only
//

// PSST (LORA-CORE): LoRa over psstCore (MeshCore companion protocol over Bluetooth LE). All logic, storage and
// screens live in Components/PsstCore (PsstCoreKit + PsstCoreUI, tested with `swift test`); this file only connects
// the session to the Matrix account (DMs for LoRa cards, sending the card / channel events, names) and to the
// timeline (cards and channel events seen in a room, LoRa messages interleaved with the room's messages).
//
// Storage: per account in Application Support/psstcore/<hash of the user ID>/state.json (file protection
// "complete until first unlock"), including the secrets of private channels; deleted on logout.
// No `bluetooth-central` background mode: LoRa works while the app is open (or still alive in the background).
//

import Foundation
import PsstContacts
import PsstCoreKit
import PsstCoreUI

@MainActor
final class PsstCoreBridge: PsstCoreMatrixBridge {
    static var current: PsstCoreBridge?
    private static var started = false

    let userID: String
    private let clientProxy: ClientProxyProtocol

    private init(clientProxy: ClientProxyProtocol) {
        self.clientProxy = clientProxy
        userID = clientProxy.userID
    }

    /// Called by ChatsTabFlowCoordinator when an account's session UI is built; cheap when unchanged. Starts the LoRa
    /// session once (migration, network monitor, reconnect to the remembered radio).
    static func configure(clientProxy: ClientProxyProtocol) {
        if !started {
            started = true
            PsstCore.session.start()
        }
        if let current, current.clientProxy === clientProxy { return }
        let bridge = PsstCoreBridge(clientProxy: clientProxy)
        current = bridge // the session holds the bridge weakly
        PsstCore.receiverID = clientProxy.userID
        PsstCore.session.configure(bridge: bridge)
    }

    /// Logout: the LoRa state of the account is deleted.
    static func accountRemoved(userID: String) {
        if current?.userID == userID { current = nil }
        PsstCore.session.accountRemoved(userID: userID)
    }

    // MARK: - PsstCoreMatrixBridge

    func cardRooms(limit: Int) async -> [PsstCoreRoomInfo] {
        let candidates = clientProxy.staticRoomSummaryProvider.roomListPublisher.value
            .filter { $0.isJoined && $0.isDirect && !$0.isSpace && $0.activeMembersCount <= 2 }
            .sorted { ($0.lastMessageDate ?? .distantPast) > ($1.lastMessageDate ?? .distantPast) }
            .prefix(limit)
        var rooms: [PsstCoreRoomInfo] = []
        for summary in candidates {
            if let info = await roomInfo(roomID: summary.id) { rooms.append(info) }
        }
        return rooms
    }

    func roomInfo(roomID: String) async -> PsstCoreRoomInfo? {
        guard case .joined(let room) = await clientProxy.roomForIdentifier(roomID) else { return nil }
        let info = room.infoPublisher.value
        let isOneToOneDM = info.isDirect && !info.isSpace && info.activeMembersCount <= 2
        return PsstCoreRoomInfo(roomID: roomID, name: info.displayName ?? roomID,
                                isEncrypted: info.isEncrypted, isOneToOneDM: isOneToOneDM)
    }

    func sendMessage(contentJSON: String, roomID: String) async -> Bool {
        guard case .joined(let room) = await clientProxy.roomForIdentifier(roomID),
              let raw = room as? PsstRoomStateAccess else { return false }
        switch await raw.psstSendMessageEvent(eventType: "m.room.message", contentJSON: contentJSON) {
        case .success: return true
        case .failure: return false
        }
    }

    /// My custom name of the person (PsstContacts), else their name as a DM hero.
    func displayName(userID: String) -> String? {
        if let nickname = PsstNicknameStore.shared.nickname(for: userID), !nickname.isEmpty { return nickname }
        for summary in clientProxy.staticRoomSummaryProvider.roomListPublisher.value where summary.isDirect {
            if let hero = summary.heroes.first(where: { $0.id == userID }), let name = hero.displayName, !name.isEmpty {
                return name
            }
        }
        return nil
    }

    func roomName(roomID: String) -> String? {
        clientProxy.staticRoomSummaryProvider.roomListPublisher.value.first { $0.id == roomID }?.name
    }
}
