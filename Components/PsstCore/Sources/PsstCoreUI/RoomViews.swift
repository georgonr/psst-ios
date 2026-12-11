// PSST (LORA-CORE): LoRa in a psst room — the room details section (status, „Len LoRa“, „Vytvoriť súkromný LoRa
// kanál“) and the bar above the composer (offline offer, „📡 Len LoRa“, bytes left, resend). Spec §4–§6.
import PsstCoreKit
import SwiftUI

/// The room details section. Shown in every room that is not a space.
public struct PsstCoreRoomSection: View {
    @ObservedObject var session: PsstCoreSession
    let roomID: String
    let roomName: String
    let isEncrypted: Bool
    let isDirect: Bool
    let openLoRa: () -> Void
    @State private var isCreating = false
    @State private var message: String?

    public init(session: PsstCoreSession, roomID: String, roomName: String, isEncrypted: Bool, isDirect: Bool,
                openLoRa: @escaping () -> Void) {
        self.session = session
        self.roomID = roomID
        self.roomName = roomName
        self.isEncrypted = isEncrypted
        self.isDirect = isDirect
        self.openLoRa = openLoRa
    }

    public var body: some View {
        Section {
            if link != nil || session.isLoRaOnly(roomID: roomID) {
                Toggle(isOn: Binding(get: { session.isLoRaOnly(roomID: roomID) },
                                     set: { session.setLoRaOnly($0, roomID: roomID) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PsstCoreL10n.tr("lora_only"))
                        Text(PsstCoreL10n.tr("lora_only_sub")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if canCreateChannel {
                Button {
                    create()
                } label: {
                    HStack {
                        Text(PsstCoreL10n.tr("create_private"))
                        if isCreating {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isCreating || !session.isReady || !isEncrypted)
            }
            Button(PsstCoreL10n.tr("open_lora"), action: openLoRa)
        } header: {
            Text(PsstCoreL10n.tr("title"))
        } footer: {
            Text(footer)
        }
        .alert(PsstCoreL10n.tr("title"), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button(PsstCoreL10n.tr("got_it")) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private var link: PsstCoreRoomLink? { session.link(roomID: roomID) }

    private var canCreateChannel: Bool {
        switch link {
        case .none: true
        case .direct: false
        case .channel: false
        }
    }

    private var footer: String {
        var lines: [String] = []
        switch link {
        case .direct(let contact):
            lines.append(PsstCoreL10n.tr("room_linked_contact", contact.name.isEmpty ? String(contact.publicKeyHex.prefix(12)) : contact.name))
        case .channel(let channel, let slotIndex):
            lines.append(PsstCoreL10n.tr("room_linked_channel", channel.name))
            if slotIndex == nil { lines.append(PsstCoreL10n.tr("room_channel_not_on_radio")) }
        case .none:
            if isDirect { lines.append(PsstCoreL10n.tr("room_not_linked_dm")) }
            if !isEncrypted { lines.append(PsstCoreL10n.tr("only_encrypted")) }
        }
        if !session.isReady { lines.append(PsstCoreL10n.tr("connect_first")) }
        if let notice = session.notice, notice == PsstCoreL10n.tr("no_slot") { lines.append(notice) }
        return lines.joined(separator: " ")
    }

    private func create() {
        isCreating = true
        Task {
            let ok = await session.createPrivateChannel(roomID: roomID, roomName: roomName)
            isCreating = false
            message = ok ? PsstCoreL10n.tr("channel_created") : (session.notice == PsstCoreL10n.tr("no_slot") ? PsstCoreL10n.tr("no_slot")
                : PsstCoreL10n.tr("channel_failed"))
        }
    }
}

/// The bar above the composer; empty in rooms without a LoRa link.
public struct PsstCoreComposerBar: View {
    @ObservedObject var session: PsstCoreSession
    let roomID: String
    let text: String
    /// Sends the composer's text the normal way (the composer then routes it over LoRa).
    let onSend: () -> Void

    public init(session: PsstCoreSession, roomID: String, text: String, onSend: @escaping () -> Void) {
        self.session = session
        self.roomID = roomID
        self.text = text
        self.onSend = onSend
    }

    public var body: some View {
        if session.hasLink(roomID: roomID) || session.isLoRaOnly(roomID: roomID) {
            VStack(alignment: .leading, spacing: 4) {
                if session.isLoRaOnly(roomID: roomID) {
                    HStack {
                        Text("📡 " + PsstCoreL10n.tr("lora_only")).font(.footnote.bold())
                        Spacer()
                        bytes
                    }
                } else if session.showsOfflineOffer(roomID: roomID) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(PsstCoreL10n.tr("offline_offer")).font(.footnote)
                        HStack {
                            Button(PsstCoreL10n.tr("send_via_lora"), action: onSend)
                                .font(.footnote.bold())
                                .disabled(text.isEmpty || isTooLong)
                            Spacer()
                            bytes
                        }
                    }
                }
                let failed = session.failedMessages(roomID: roomID).count
                if failed > 0, session.isReady {
                    Button(PsstCoreL10n.tr("resend_failed", failed)) { session.resendFailed(roomID: roomID) }
                        .font(.footnote)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
        }
    }

    private var maxBytes: Int? { session.maxTextBytes(roomID: roomID) }

    private var isTooLong: Bool {
        guard let maxBytes else { return false }
        return text.utf8.count > maxBytes
    }

    @ViewBuilder
    private var bytes: some View {
        if let maxBytes, !text.isEmpty {
            Text(PsstCoreRouting.tooLongMessage(text: text, maxBytes: maxBytes) ?? PsstCoreL10n.tr("bytes", text.utf8.count, maxBytes))
                .font(.caption)
                .foregroundStyle(isTooLong ? Color.red : Color.secondary)
        }
    }
}

public extension View {
    /// The one-time notice after the switch from Meshtastic (spec §9).
    func psstCoreMigrationAlert(session: PsstCoreSession) -> some View {
        modifier(PsstCoreMigrationAlert(session: session))
    }
}

struct PsstCoreMigrationAlert: ViewModifier {
    @ObservedObject var session: PsstCoreSession

    func body(content: Content) -> some View {
        content.alert(PsstCoreL10n.tr("migration_title"),
                      isPresented: Binding(get: { session.isMigrationNoticePending },
                                           set: { if !$0 { session.dismissMigrationNotice() } })) {
            Button(PsstCoreL10n.tr("got_it")) { session.dismissMigrationNotice() }
        } message: {
            Text(PsstCoreL10n.tr("migration_body"))
        }
    }
}
