// PSST (LORA-UI): presentational LoRa screens, drawn only from the state in LoRaHomeState.swift (no session), so they
// render the same in the app and in the snapshot tests. Actions come in as closures.
import PsstCoreKit
import SwiftUI

// MARK: - Main screen

/// The LoRa main screen without its NavigationStack: chip, „Kontakty | Kanály“, the lists or the empty state.
public struct PsstCoreLoRaHomeContent: View {
    let state: PsstCoreLoRaHomeState
    @Binding var tab: PsstCoreHomeTab
    let onChip: () -> Void
    let onConnectDevice: () -> Void
    let onOpen: (PsstCoreConversationRowState) -> Void
    let onRemoveChannel: (Int) -> Void

    public init(state: PsstCoreLoRaHomeState, tab: Binding<PsstCoreHomeTab>, onChip: @escaping () -> Void = {},
                onConnectDevice: @escaping () -> Void = {}, onOpen: @escaping (PsstCoreConversationRowState) -> Void = { _ in },
                onRemoveChannel: @escaping (Int) -> Void = { _ in }) {
        self.state = state
        _tab = tab
        self.onChip = onChip
        self.onConnectDevice = onConnectDevice
        self.onOpen = onOpen
        self.onRemoveChannel = onRemoveChannel
    }

    public var body: some View {
        if state.isEmpty {
            PsstCoreNoDeviceView(onConnect: onConnectDevice)
        } else {
            List {
                Section {
                    switch tab {
                    case .contacts: contactRows
                    case .channels: channelRows
                    }
                } header: {
                    VStack(spacing: 12) {
                        PsstCoreDeviceChip(state: state.chip, action: onChip)
                        Picker(selection: $tab) {
                            Text(PsstCoreL10n.tr("contacts")).tag(PsstCoreHomeTab.contacts)
                            Text(PsstCoreL10n.tr("channels")).tag(PsstCoreHomeTab.channels)
                        } label: {
                            EmptyView()
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    .textCase(nil)
                    .padding(.vertical, 8)
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder private var contactRows: some View {
        if state.contacts.isEmpty {
            PsstCoreListHint(text: PsstCoreL10n.tr("contacts_empty"))
        }
        ForEach(state.contacts) { row in
            Button { onOpen(row) } label: { PsstCoreConversationRow(row: row) }
                .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var channelRows: some View {
        if state.showsPublicWarning {
            PsstCorePublicWarning()
        }
        if state.channels.isEmpty {
            PsstCoreListHint(text: PsstCoreL10n.tr("channels_empty"))
        }
        ForEach(state.channels) { row in
            Button { onOpen(row) } label: { PsstCoreConversationRow(row: row) }
                .buttonStyle(.plain)
                .swipeActions {
                    if let slot = row.channelSlot {
                        Button(PsstCoreL10n.tr("remove_channel"), role: .destructive) { onRemoveChannel(slot) }
                    }
                }
                .contextMenu {
                    if let slot = row.channelSlot {
                        Button(PsstCoreL10n.tr("remove_channel"), role: .destructive) { onRemoveChannel(slot) }
                    }
                }
        }
    }
}

/// „📡 SK Geo Blue · pripojené“ / „Zariadenie nepripojené“; opens the device screen.
public struct PsstCoreDeviceChip: View {
    let state: PsstCoreDeviceChipState
    let action: () -> Void

    public init(state: PsstCoreDeviceChipState, action: @escaping () -> Void) {
        self.state = state
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text(state.text)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(.quaternary))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityHint(PsstCoreL10n.tr("lora_device"))
    }

    private var dotColor: Color {
        switch state.phase {
        case .connected: .green
        case .pairing: .orange
        case .disconnected, .bluetoothOff, .noDevice: .gray
        }
    }
}

/// A row like in the chat list: avatar, name, last message, time and unread count.
public struct PsstCoreConversationRow: View {
    let row: PsstCoreConversationRowState

    public init(row: PsstCoreConversationRowState) { self.row = row }

    public var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PsstCoreAvatar(title: row.title, icon: row.icon, seed: row.id)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.title).font(.body.weight(.semibold)).lineLimit(1)
                    if let badge = row.badge {
                        Text(badge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(row.isPublic ? Color.orange : Color.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let time = row.time {
                        Text(time).font(.caption).foregroundStyle(row.unread > 0 ? Color.accentColor : Color.secondary)
                    }
                }
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let subtitle = row.subtitle {
                            Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        if let detail = row.detail, !detail.isEmpty {
                            Text(detail).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if row.unread > 0 {
                        Text("\(row.unread)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .frame(minWidth: 22, minHeight: 22)
                            .background(Capsule().fill(Color.accentColor))
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

struct PsstCoreAvatar: View {
    let title: String
    let icon: PsstCoreConversationRowState.Icon
    let seed: String

    var body: some View {
        ZStack {
            Circle().fill(color.gradient)
            switch icon {
            case .person:
                Text(initials).font(.headline).foregroundStyle(.white)
            case .privateChannel:
                Image(systemName: "lock.fill").foregroundStyle(.white)
            case .publicChannel:
                Image(systemName: "globe").foregroundStyle(.white)
            case .hashtagChannel:
                Image(systemName: "number").font(.headline).foregroundStyle(.white)
            }
        }
        .frame(width: 48, height: 48)
        .accessibilityHidden(true)
    }

    private var initials: String {
        let words = title.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" }).prefix(2)
        let letters = words.compactMap(\.first).map { String($0).uppercased() }.joined()
        return letters.isEmpty ? "📡" : letters
    }

    /// Stable colour from the row id (not hashValue: that changes per launch).
    private var color: Color {
        switch icon {
        case .publicChannel, .hashtagChannel: return .orange
        case .privateChannel: return .teal
        case .person:
            let palette: [Color] = [.blue, .green, .purple, .pink, .indigo, .mint, .cyan, .brown]
            let sum = seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            return palette[sum % palette.count]
        }
    }
}

/// The warning shown wherever public / #hashtag channels are listed or joined.
public struct PsstCorePublicWarning: View {
    public init() {}

    public var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(PsstCoreL10n.tr("public_warning")).font(.footnote)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.15)))
        .listRowSeparator(.hidden)
    }
}

struct PsstCoreListHint: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .multilineTextAlignment(.center)
            .padding(.vertical, 24)
            .listRowSeparator(.hidden)
    }
}

/// Empty state without a device: a short explanation and one button.
public struct PsstCoreNoDeviceView: View {
    let onConnect: () -> Void

    public init(onConnect: @escaping () -> Void) { self.onConnect = onConnect }

    public var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 56))
                .foregroundStyle(Color.accentColor)
            Text(PsstCoreL10n.tr("empty_title"))
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            Text(PsstCoreL10n.tr("empty_body"))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(action: onConnect) {
                Text(PsstCoreL10n.tr("connect_device"))
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 8)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Device screen

/// „LoRa zariadenie“: state, PIN note while pairing, battery / signal / radio, search and pairing, disconnect / forget.
public struct PsstCoreDeviceScreenContent: View {
    let state: PsstCoreDeviceScreenState
    let onSearch: () -> Void
    let onConnect: () -> Void
    let onDisconnect: () -> Void
    let onForget: () -> Void

    public init(state: PsstCoreDeviceScreenState, onSearch: @escaping () -> Void = {}, onConnect: @escaping () -> Void = {},
                onDisconnect: @escaping () -> Void = {}, onForget: @escaping () -> Void = {}) {
        self.state = state
        self.onSearch = onSearch
        self.onConnect = onConnect
        self.onDisconnect = onDisconnect
        self.onForget = onForget
    }

    public var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.title2)
                        .foregroundStyle(state.phase == .connected ? Color.green : Color.secondary)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.deviceName ?? PsstCoreL10n.tr("no_device")).font(.headline)
                        Text(state.statusText).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if state.phase == .pairing {
                        Spacer()
                        ProgressView()
                    }
                }
                .padding(.vertical, 4)
                if state.phase == .pairing || !state.hasDevice {
                    PsstCorePinNote()
                }
                if let notice = state.notice {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                }
            }

            if state.battery != nil || state.signal != nil || state.radio != nil || state.firmware != nil {
                Section {
                    if let battery = state.battery {
                        LabeledContent(PsstCoreL10n.tr("battery"), value: battery)
                    }
                    if let signal = state.signal {
                        LabeledContent(PsstCoreL10n.tr("signal"), value: signal)
                    }
                    if let radio = state.radio {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PsstCoreL10n.tr("radio"))
                            Text(radio).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if let firmware = state.firmware {
                        LabeledContent(PsstCoreL10n.tr("firmware"), value: firmware)
                    }
                }
            }

            Section {
                Button(action: onSearch) {
                    Label(PsstCoreL10n.tr(state.hasDevice ? "choose_other" : "find"), systemImage: "magnifyingglass")
                }
            } header: {
                Text(PsstCoreL10n.tr("search_pair"))
            }

            if state.hasDevice {
                Section {
                    if state.offersConnect {
                        Button(PsstCoreL10n.tr("connect"), action: onConnect)
                    } else {
                        Button(PsstCoreL10n.tr("disconnect"), action: onDisconnect)
                    }
                    Button(PsstCoreL10n.tr("forget"), role: .destructive, action: onForget)
                } footer: {
                    Text(PsstCoreL10n.tr("lora_tab_footer"))
                }
            }
        }
    }
}

/// The PIN note with the 30 s limit (pairing).
public struct PsstCorePinNote: View {
    public init() {}

    public var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "key.fill").foregroundStyle(Color.accentColor)
            Text(PsstCoreL10n.tr("pin_hint")).font(.footnote)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.12)))
    }
}

/// Search results while pairing.
public struct PsstCoreScanContent: View {
    let devices: [PsstCoreFoundDeviceState]
    let onSelect: (PsstCoreFoundDeviceState) -> Void

    public init(devices: [PsstCoreFoundDeviceState], onSelect: @escaping (PsstCoreFoundDeviceState) -> Void) {
        self.devices = devices
        self.onSelect = onSelect
    }

    public var body: some View {
        List {
            Section {
                if devices.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(PsstCoreL10n.tr("searching")).foregroundStyle(.secondary)
                    }
                    Text(PsstCoreL10n.tr("no_devices_hint")).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(devices) { device in
                    Button {
                        onSelect(device)
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(device.name)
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
    }
}

// MARK: - „+“

/// What the „+“ button offers: add a contact, create a private channel, join the public / a #hashtag channel.
public struct PsstCoreAddContent: View {
    let state: PsstCoreAddState
    let onAddContact: () -> Void
    let onJoinPublic: () -> Void
    let onJoinHashtag: () -> Void

    public init(state: PsstCoreAddState, onAddContact: @escaping () -> Void = {}, onJoinPublic: @escaping () -> Void = {},
                onJoinHashtag: @escaping () -> Void = {}) {
        self.state = state
        self.onAddContact = onAddContact
        self.onJoinPublic = onJoinPublic
        self.onJoinHashtag = onJoinHashtag
    }

    public var body: some View {
        List {
            if !state.isReady {
                Section {
                    Text(PsstCoreL10n.tr("connect_first")).foregroundStyle(.secondary)
                }
            }
            Section {
                Button(action: onAddContact) {
                    Label(PsstCoreL10n.tr("add_contact"), systemImage: "person.badge.plus")
                }
            } header: {
                Text(PsstCoreL10n.tr("contacts"))
            } footer: {
                Text(PsstCoreL10n.tr("add_contact_hint"))
            }
            .disabled(!state.isReady)

            Section {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PsstCoreL10n.tr("create_private"))
                        Text(PsstCoreL10n.tr("create_private_hint")).font(.footnote).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "lock.fill")
                }
                if !state.hasPublicChannel {
                    Button(action: onJoinPublic) {
                        Label(PsstCoreL10n.tr("join_public"), systemImage: "globe")
                    }
                    .disabled(!state.isReady || !state.hasFreeSlot)
                }
                Button(action: onJoinHashtag) {
                    Label(PsstCoreL10n.tr("join_hashtag"), systemImage: "number")
                }
                .disabled(!state.isReady || !state.hasFreeSlot)
                PsstCorePublicWarning()
            } header: {
                Text(PsstCoreL10n.tr("channels"))
            } footer: {
                if state.isReady, !state.hasFreeSlot {
                    Text(PsstCoreL10n.tr("no_slot"))
                }
            }
        }
    }
}

/// Adding a radio contact by its public key; shows the own key to give to the other side.
public struct PsstCoreAddContactContent: View {
    @Binding var name: String
    @Binding var publicKeyHex: String
    let ownPublicKeyHex: String?
    let error: String?
    let onAdd: () -> Void
    let onCopyOwnKey: () -> Void

    public init(name: Binding<String>, publicKeyHex: Binding<String>, ownPublicKeyHex: String?, error: String?,
                onAdd: @escaping () -> Void, onCopyOwnKey: @escaping () -> Void) {
        _name = name
        _publicKeyHex = publicKeyHex
        self.ownPublicKeyHex = ownPublicKeyHex
        self.error = error
        self.onAdd = onAdd
        self.onCopyOwnKey = onCopyOwnKey
    }

    public var body: some View {
        Form {
            Section {
                TextField(PsstCoreL10n.tr("contact_name"), text: $name)
                TextField(PsstCoreL10n.tr("public_key_placeholder"), text: $publicKeyHex, axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
            } header: {
                Text(PsstCoreL10n.tr("public_key"))
            } footer: {
                if let error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(PsstCoreL10n.tr("add_contact_hint"))
                }
            }
            Section {
                Button(PsstCoreL10n.tr("add_contact"), action: onAdd)
                    .disabled(publicKeyHex.isEmpty)
            }
            if let ownPublicKeyHex {
                Section {
                    Text(ownPublicKeyHex).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    Button(PsstCoreL10n.tr("copy"), action: onCopyOwnKey)
                } header: {
                    Text(PsstCoreL10n.tr("own_public_key"))
                }
            }
        }
    }
}
