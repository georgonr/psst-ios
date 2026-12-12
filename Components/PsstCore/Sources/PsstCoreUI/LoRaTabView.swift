// PSST (LORA-CORE, LORA-UI): the „LoRa“ tab. The main screen is about communication („Kontakty | Kanály“, like the
// chat list); the device lives behind the status chip on the „LoRa zariadenie“ screen; „+“ adds a contact or a channel.
// Everything is pushed on one NavigationStack owned by the root (no sheets attached to list rows: SwiftUI tears such
// presentations down when the list re-renders, e.g. while scanning or during the PIN prompt).
import PsstCoreKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public enum PsstCoreRoute: Hashable {
    case scan
    case conversation(PsstCoreConversation)
    case device
    case add
    case addContact
}

public struct PsstCoreTabView: View {
    @ObservedObject var session: PsstCoreSession
    /// Opens a psst room (a linked contact or a channel linked to a room).
    let openRoom: (String) -> Void
    @State private var path: [PsstCoreRoute] = []
    @State private var tab: PsstCoreHomeTab = .contacts
    @State private var isAskingHashtag = false
    @State private var hashtag = ""
    @State private var newContactName = ""
    @State private var newContactKey = ""
    @State private var newContactError: String?
    @State private var readMarkers = PsstCoreReadMarkers()

    public init(session: PsstCoreSession, openRoom: @escaping (String) -> Void = { _ in }) {
        self.session = session
        self.openRoom = openRoom
    }

    public var body: some View {
        NavigationStack(path: $path) {
            PsstCoreLoRaHomeContent(state: session.homeState(readMarkers: readMarkers),
                                    tab: $tab,
                                    onChip: { path.append(.device) },
                                    onConnectDevice: { path.append(.scan) },
                                    onOpen: open,
                                    onRemoveChannel: { session.removeChannel(slotIndex: $0) })
                .navigationTitle(PsstCoreL10n.tr("title"))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button { path.append(.add) } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel(PsstCoreL10n.tr("add"))
                    }
                }
                .navigationDestination(for: PsstCoreRoute.self, destination: destination)
                .onAppear { session.connectIfRemembered() }
        }
    }

    @ViewBuilder private func destination(_ route: PsstCoreRoute) -> some View {
        switch route {
        case .scan:
            PsstCoreScanContent(devices: session.foundDevices) { found in
                if let device = session.devices.first(where: { $0.id == found.id }) {
                    session.connect(device)
                }
                // Show the pairing state (PIN note) on the device screen.
                path = [.device]
            }
            .navigationTitle(PsstCoreL10n.tr("find"))
            .onAppear { session.startScan() }
            .onDisappear { session.stopScan() }
        case .conversation(let conversation):
            PsstCoreConversationView(session: session, conversation: conversation)
                .onDisappear { readMarkers.markRead(conversation, userID: session.userID) }
        case .device:
            PsstCoreDeviceScreenContent(state: session.deviceScreenState(),
                                        onSearch: { path.append(.scan) },
                                        onConnect: { session.reconnect() },
                                        onDisconnect: { session.disconnect() },
                                        onForget: { session.forgetDevice() })
                .navigationTitle(PsstCoreL10n.tr("lora_device"))
        case .add:
            PsstCoreAddContent(state: session.addState,
                               onAddContact: { path.append(.addContact) },
                               onJoinPublic: {
                                   session.joinPublicChannel()
                                   finishAdding(tab: .channels)
                               },
                               onJoinHashtag: { isAskingHashtag = true })
                .navigationTitle(PsstCoreL10n.tr("add"))
                .alert(PsstCoreL10n.tr("join_hashtag"), isPresented: $isAskingHashtag) {
                    TextField(PsstCoreL10n.tr("hashtag_placeholder"), text: $hashtag)
                    Button(PsstCoreL10n.tr("join")) {
                        if session.joinHashtagChannel(hashtag) { finishAdding(tab: .channels) }
                        hashtag = ""
                    }
                    Button(PsstCoreL10n.tr("cancel"), role: .cancel) { hashtag = "" }
                } message: {
                    Text(PsstCoreL10n.tr("public_warning"))
                }
        case .addContact:
            PsstCoreAddContactContent(name: $newContactName, publicKeyHex: $newContactKey,
                                      ownPublicKeyHex: session.addState.ownPublicKeyHex, error: newContactError,
                                      onAdd: addContact, onCopyOwnKey: copyOwnKey)
                .navigationTitle(PsstCoreL10n.tr("add_contact"))
        }
    }

    private func open(_ row: PsstCoreConversationRowState) {
        switch row.target {
        case .room(let roomID):
            readMarkers.markRead(.room(roomID), userID: session.userID)
            openRoom(roomID)
        case .conversation(let conversation):
            readMarkers.markRead(conversation, userID: session.userID)
            path.append(.conversation(conversation))
        }
    }

    private func finishAdding(tab newTab: PsstCoreHomeTab) {
        tab = newTab
        path = []
    }

    private func addContact() {
        let hex = newContactKey.filter { !$0.isWhitespace }
        guard hex.count == PsstCoreAddState.publicKeyHexLength, let key = PsstCoreHex.decode(hex) else {
            newContactError = PsstCoreL10n.tr("invalid_public_key")
            return
        }
        let name = newContactName.trimmingCharacters(in: .whitespacesAndNewlines)
        newContactError = nil
        let session = session
        session.client.addContact(publicKey: key, name: name.isEmpty ? String(hex.prefix(12)) : name) { ok in
            if !ok { session.notice = PsstCoreL10n.tr("contact_failed") }
        }
        newContactName = ""
        newContactKey = ""
        finishAdding(tab: .contacts)
    }

    private func copyOwnKey() {
        #if canImport(UIKit)
        UIPasteboard.general.string = session.addState.ownPublicKeyHex
        #endif
    }
}

public extension PsstCoreAddState {
    /// Ed25519 public key: 32 bytes.
    static let publicKeyHexLength = 64
}
