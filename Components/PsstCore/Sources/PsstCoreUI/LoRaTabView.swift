// PSST (LORA-CORE): the „LoRa“ tab (spec §7): device card, contacts in range, channels, other LoRa messages.
// Everything is pushed on one NavigationStack owned by the root (no sheets attached to list rows: SwiftUI tears such
// presentations down when the list re-renders, e.g. while scanning or during the PIN prompt).
import PsstCoreKit
import SwiftUI

public enum PsstCoreRoute: Hashable {
    case scan
    case conversation(PsstCoreConversation)
}

public struct PsstCoreTabView: View {
    @ObservedObject var session: PsstCoreSession
    /// Opens a psst room (a channel linked to a room).
    let openRoom: (String) -> Void
    @State private var path: [PsstCoreRoute] = []
    @State private var isAskingHashtag = false
    @State private var hashtag = ""

    public init(session: PsstCoreSession, openRoom: @escaping (String) -> Void = { _ in }) {
        self.session = session
        self.openRoom = openRoom
    }

    public var body: some View {
        NavigationStack(path: $path) {
            List {
                PsstCoreDeviceSection(session: session) { path.append(.scan) }
                if session.isReady {
                    contactsSection
                    channelsSection
                }
                otherMessagesSection
            }
            .navigationTitle(PsstCoreL10n.tr("title"))
            .navigationDestination(for: PsstCoreRoute.self) { route in
                switch route {
                case .scan:
                    PsstCoreScanView(session: session) { if path.last == .scan { path.removeLast() } }
                case .conversation(let conversation):
                    PsstCoreConversationView(session: session, conversation: conversation)
                }
            }
            .alert(PsstCoreL10n.tr("join_hashtag"), isPresented: $isAskingHashtag) {
                TextField(PsstCoreL10n.tr("hashtag_placeholder"), text: $hashtag)
                Button(PsstCoreL10n.tr("join")) {
                    session.joinHashtagChannel(hashtag)
                    hashtag = ""
                }
                Button(PsstCoreL10n.tr("cancel"), role: .cancel) { hashtag = "" }
            } message: {
                Text(PsstCoreL10n.tr("public_warning"))
            }
            .onAppear { session.connectIfRemembered() }
        }
    }

    // MARK: Contacts

    private var contactsSection: some View {
        Section {
            if sortedContacts.isEmpty {
                Text(PsstCoreL10n.tr("none_yet")).foregroundStyle(.secondary)
            }
            ForEach(sortedContacts) { contact in
                VStack(alignment: .leading, spacing: 2) {
                    Text(contact.name.isEmpty ? String(contact.publicKeyHex.prefix(12)) : contact.name)
                    Text(contactDetails(contact)).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(PsstCoreL10n.tr("contacts_in_range"))
        }
    }

    private var sortedContacts: [PsstCoreContact] {
        session.client.contacts.sorted { lastHeard($0) > lastHeard($1) }
    }

    private func lastHeard(_ contact: PsstCoreContact) -> Date {
        session.client.lastHeard[contact.publicKeyHex] ?? Date(timeIntervalSince1970: TimeInterval(contact.lastAdvert))
    }

    private func contactDetails(_ contact: PsstCoreContact) -> String {
        var parts = [PsstCoreDisplay.hops(contact.hops)]
        let prefix = String(contact.publicKeyHex.prefix(PsstCoreLimits.pubKeyPrefixBytes * 2))
        if let snr = session.client.lastSNRByPrefix[prefix], let text = PsstCoreDisplay.signal(rssi: nil, snr: snr) {
            parts.append("SNR \(text)")
        }
        if let linked = session.state.contacts.values.first(where: { $0.publicKeyHex == contact.publicKeyHex }) {
            parts.append(PsstCoreL10n.tr("linked_user", session.displayName(userID: linked.userID) ?? linked.userID))
        }
        let heard = lastHeard(contact)
        if heard.timeIntervalSince1970 > 0 {
            parts.append(heard.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Channels

    private var channelsSection: some View {
        Section {
            ForEach(session.client.channels.filter { !$0.isEmpty }) { slot in
                channelRow(slot)
                    .swipeActions {
                        Button(PsstCoreL10n.tr("remove_channel"), role: .destructive) { session.removeChannel(slotIndex: slot.index) }
                    }
                    .contextMenu {
                        Button(PsstCoreL10n.tr("remove_channel"), role: .destructive) { session.removeChannel(slotIndex: slot.index) }
                    }
            }
            if !session.client.channels.contains(where: { $0.secretHex == PsstCoreChannels.publicSecretHex }) {
                Button(PsstCoreL10n.tr("join_public")) { session.joinPublicChannel() }
            }
            Button(PsstCoreL10n.tr("join_hashtag")) { isAskingHashtag = true }
        } header: {
            Text(PsstCoreL10n.tr("channels"))
        } footer: {
            Text(PsstCoreL10n.tr("public_warning"))
        }
    }

    private func channelRow(_ slot: PsstCoreChannelSlot) -> some View {
        let kind = session.kind(of: slot)
        let roomID = session.linkedRoomID(of: slot)
        return Button {
            if let roomID {
                openRoom(roomID)
            } else {
                path.append(.conversation(.channel(secretHex: slot.secretHex)))
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(slot.name.isEmpty ? PsstCoreL10n.tr("channel_slot", slot.index) : slot.name)
                    Spacer()
                    Text(PsstCoreDisplay.badge(kind)).font(.caption).foregroundStyle(kind == .private ? Color.secondary : Color.orange)
                }
                if let roomID {
                    Text(PsstCoreL10n.tr("linked_room", session.roomName(roomID: roomID) ?? roomID))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .foregroundStyle(.primary)
    }

    // MARK: Other LoRa messages

    private var otherMessagesSection: some View {
        Section {
            if otherConversations.isEmpty {
                Text(PsstCoreL10n.tr("none_yet")).foregroundStyle(.secondary)
            }
            ForEach(otherConversations, id: \.self) { conversation in
                NavigationLink(value: PsstCoreRoute.conversation(conversation)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(of: conversation))
                        if let last = session.messages(in: conversation).last {
                            Text("\(last.senderName): \(last.text)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
        } header: {
            Text(PsstCoreL10n.tr("other_messages"))
        }
    }

    /// Public / #hashtag channels on the radio (always, for the compose) and anything else that has messages.
    private var otherConversations: [PsstCoreConversation] {
        var result: [PsstCoreConversation] = []
        for slot in session.client.channels where !slot.isEmpty && session.kind(of: slot) != .private {
            result.append(.channel(secretHex: slot.secretHex))
        }
        let withMessages = session.state.messages.reversed().map(\.conversation).filter { $0.roomID == nil }
        for conversation in withMessages where !result.contains(conversation) {
            result.append(conversation)
        }
        return result
    }

    private func title(of conversation: PsstCoreConversation) -> String {
        PsstCoreConversationView.title(of: conversation, session: session)
    }
}

// MARK: - Device

struct PsstCoreDeviceSection: View {
    @ObservedObject var session: PsstCoreSession
    let onScan: () -> Void

    var body: some View {
        Section {
            if let name = session.rememberedDeviceName ?? (session.rememberedDeviceID != nil ? PsstCoreL10n.tr("device") : nil) {
                HStack {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(session.isReady ? Color.green : Color.secondary)
                        .font(.title2)
                    VStack(alignment: .leading) {
                        Text(name).font(.headline)
                        Text(stateText).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if let firmware = firmwareText {
                    LabeledContent(PsstCoreL10n.tr("firmware"), value: firmware)
                }
                if let millivolts = session.client.batteryMillivolts {
                    LabeledContent(PsstCoreL10n.tr("battery"), value: PsstCoreDisplay.battery(millivolts: millivolts))
                }
                if let signal = PsstCoreDisplay.signal(rssi: session.client.lastRSSI, snr: session.client.lastSNR) {
                    LabeledContent(PsstCoreL10n.tr("signal"), value: signal)
                }
                if let info = session.client.selfInfo, session.isReady {
                    LabeledContent(PsstCoreL10n.tr("radio"), value: PsstCoreDisplay.preset(info))
                }
                if let notice = session.notice {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                }
                if session.linkState == .disconnected, !session.isReady {
                    Button(PsstCoreL10n.tr("connect")) { session.reconnect() }
                } else {
                    Button(PsstCoreL10n.tr("disconnect")) { session.disconnect() }
                }
                Button(PsstCoreL10n.tr("forget"), role: .destructive) { session.forgetDevice() }
                Button(PsstCoreL10n.tr("choose_other"), action: onScan)
            } else {
                Text(stateText).foregroundStyle(.secondary)
                Button(PsstCoreL10n.tr("find"), action: onScan)
            }
        } header: {
            Text(PsstCoreL10n.tr("device"))
        } footer: {
            Text(PsstCoreL10n.tr("pin_hint") + " " + PsstCoreL10n.tr("lora_tab_footer"))
        }
    }

    private var stateText: String {
        if session.rememberedDeviceID == nil, session.bluetoothState != .poweredOff { return PsstCoreL10n.tr("no_device") }
        return PsstCoreDisplay.stateText(bluetooth: session.bluetoothState, link: session.linkState, client: session.client.state)
    }

    private var firmwareText: String? {
        guard let info = session.client.deviceInfo else { return nil }
        if let version = info.firmwareVersion, !version.isEmpty {
            if let date = info.buildDate, !date.isEmpty { return "\(version) (\(date))" }
            return version
        }
        return "v\(info.firmwareVersionCode)"
    }
}

// MARK: - Scan

struct PsstCoreScanView: View {
    @ObservedObject var session: PsstCoreSession
    let onDone: () -> Void

    var body: some View {
        List {
            Section {
                if session.devices.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(PsstCoreL10n.tr("searching")).foregroundStyle(.secondary)
                    }
                    Text(PsstCoreL10n.tr("no_devices_hint")).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(session.devices) { device in
                    Button {
                        session.connect(device)
                        onDone()
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(device.displayName)
                                Text(device.advertisedName).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(device.rssi) dBm").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            } footer: {
                Text(PsstCoreL10n.tr("pin_hint"))
            }
        }
        .navigationTitle(PsstCoreL10n.tr("find"))
        .onAppear { session.startScan() }
        .onDisappear { session.stopScan() }
    }
}
