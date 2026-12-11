//
// Copyright 2026 psst
//
// SPDX-License-Identifier: AGPL-3.0-only
//

// PSST (LORA-CORE): the „psst LoRa“ section of the room details (Components/PsstCore, PsstCoreRoomSection):
// link status, „Len LoRa“, „Vytvoriť súkromný LoRa kanál“, „Otvoriť LoRa“.

import PsstCoreUI
import SwiftUI

/// What the section needs to know about the room (read once when the details open).
struct PsstCoreRoomDetailsInfo {
    let roomID: String
    let roomName: String
    let isEncrypted: Bool
    /// A 1:1 DM (LoRa then goes directly to the other person's psstCore).
    let isDirect: Bool

    init(roomProxy: JoinedRoomProxyProtocol) {
        let info = roomProxy.infoPublisher.value
        roomID = roomProxy.id
        roomName = info.displayName ?? roomProxy.id
        isEncrypted = info.isEncrypted
        isDirect = info.isDirect && info.activeMembersCount <= 2
    }
}

struct PsstCoreRoomDetailsSection: View {
    let info: PsstCoreRoomDetailsInfo

    var body: some View {
        PsstCoreRoomSection(session: PsstCore.session,
                            roomID: info.roomID,
                            roomName: info.roomName,
                            isEncrypted: info.isEncrypted,
                            isDirect: info.isDirect) {
            PsstCoreLoRaRouter.openTab()
        }
    }
}
