//
// PSST (R-2701-IOS C): iPhone navigation — the bottom bar Rozhovory · Kanály · Vysielačka · LoRa (PsstOrganize
// PsstHomeTab), the „+“ menu of the chat list (PsstHomeAddAction) and the „Kanály“ tab (Element's spaces tab, now
// my communities and the channels outside them). The tabs themselves are built in UserSessionFlowCoordinator; this
// router lets screens of one tab reach the others without new coordinator actions.
//

import Foundation
import PsstOrganize

@MainActor
final class PsstHomeTabsRouter {
    static let shared = PsstHomeTabsRouter()

    private var selectTab: ((PsstHomeTab) -> Void)?
    private var openRoute: ((AppRoute) -> Void)?
    private var createGroup: (() -> Void)?
    private weak var channelsSplitCoordinator: NavigationSplitCoordinator?

    /// Called by UserSessionFlowCoordinator, which owns the tab bar.
    func register(selectTab: @escaping (PsstHomeTab) -> Void, openRoute: @escaping (AppRoute) -> Void) {
        self.selectTab = selectTab
        self.openRoute = openRoute
    }

    /// Called by ChatsTabFlowCoordinator: „Nová skupina“ opens Element's create-room screen directly.
    func register(createGroup: @escaping () -> Void) {
        self.createGroup = createGroup
    }

    /// Called by SpacesTabFlowCoordinator, which owns the split coordinator of the „Kanály“ tab.
    func register(channelsSplitCoordinator: NavigationSplitCoordinator) {
        self.channelsSplitCoordinator = channelsSplitCoordinator
    }

    /// Selects `tab`; false when there is no tab bar yet.
    @discardableResult
    func select(_ tab: PsstHomeTab) -> Bool {
        guard let selectTab else { return false }
        selectTab(tab)
        return true
    }

    /// The „+“ of the chat list. `startChat` is the home screen's own „Nový rozhovor“ (Element's start chat screen).
    func perform(_ action: PsstHomeAddAction, startChat: () -> Void) {
        switch action {
        case .chat:
            startChat()
        case .group:
            if let createGroup {
                createGroup()
            } else {
                startChat() // the start chat screen offers „create room“ too
            }
        case .channel:
            PsstRoomsRouter.shared.openCreateChannel()
        case .community:
            PsstCommunitiesRouter.shared.createFromChats()
        case .walkie:
            openWalkieCreate()
        }
    }

    /// „Nová vysielačka“: the existing choice sheet (S jedným kontaktom / Izba s viacerými ľuďmi / Pre komunitu) in the
    /// „Vysielačka“ tab, which is selected first so that the sheet and then the new walkie room are visible.
    func openWalkieCreate() {
        select(.walkie)
        Task { @MainActor in
            PsstWalkieRouter.shared.openCreate()
        }
    }

    // MARK: „Kanály“ tab

    /// „Nový kanál“ from the „Kanály“ tab: the sheet there, then the new channel opens in „Rozhovory“.
    func createChannelFromChannelsTab() {
        PsstRoomsRouter.shared.openCreateChannel(on: channelsSplitCoordinator) { [weak self] roomID in
            self?.openChannel(roomID)
        }
    }

    /// A channel row of the „Kanály“ tab: the channel opens in „Rozhovory“ (where its posts and comments are).
    func openChannel(_ roomID: String) {
        openRoute?(.room(roomID: roomID, via: []))
    }
}
