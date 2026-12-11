//
// Copyright 2026 psst
//
// SPDX-License-Identifier: AGPL-3.0-only
//

// PSST (LORA-CORE): the „LoRa“ tab (its own navigation stack) — psstCore device, contacts in range, channels and
// LoRa conversations without a room (Components/PsstCore, PsstCoreTabView). A conversation linked to a room opens
// that room in „Rozhovory“, where the LoRa messages are interleaved with the room's messages.
//

import PsstCoreUI
import PsstOrganize
import SwiftUI

final class PsstCoreLoRaTabCoordinator: CoordinatorProtocol {
    func toPresentable() -> AnyView {
        AnyView(PsstCoreTabView(session: PsstCore.session) { roomID in
            PsstHomeTabsRouter.shared.openChannel(roomID)
        })
    }
}

@MainActor
enum PsstCoreLoRaRouter {
    /// „Otvoriť LoRa“ of the room details.
    static func openTab() {
        PsstHomeTabsRouter.shared.select(.lora)
    }
}
