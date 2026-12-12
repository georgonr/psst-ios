// PSST (LORA-UI): plain view state of the LoRa screens. The views in LoRaHomeViews.swift draw only these values, so
// they can be rendered with injected state (snapshot tests); PsstCoreTabView maps the live session onto them.
import Foundation
import PsstCoreKit

/// Connection of the psstCore device, as the status chip and the device screen show it.
public enum PsstCoreDevicePhase: Equatable, Sendable {
    /// No device remembered.
    case noDevice
    /// Connecting / pairing (the system asks for the PIN here the first time).
    case pairing
    case connected
    /// A remembered device that is not connected.
    case disconnected
    case bluetoothOff
}

/// The status chip at the top of the LoRa screen.
public struct PsstCoreDeviceChipState: Equatable, Sendable {
    public var deviceName: String?
    public var phase: PsstCoreDevicePhase

    public init(deviceName: String?, phase: PsstCoreDevicePhase) {
        self.deviceName = deviceName
        self.phase = phase
    }

    /// „📡 SK Geo Blue · pripojené“ / „Zariadenie nepripojené“.
    public var text: String {
        guard let deviceName, phase != .noDevice else { return PsstCoreL10n.tr("not_connected") }
        let status = switch phase {
        case .connected: PsstCoreL10n.tr("chip_connected")
        case .pairing: PsstCoreL10n.tr("chip_connecting")
        case .bluetoothOff: PsstCoreL10n.tr("bt_off")
        case .disconnected, .noDevice: PsstCoreL10n.tr("chip_disconnected")
        }
        return "📡 \(deviceName) · \(status)"
    }
}

/// One row of the contacts or channels list (looks like a row of the chat list).
public struct PsstCoreConversationRowState: Identifiable, Equatable, Sendable {
    public enum Icon: Equatable, Sendable {
        /// Initials of the name.
        case person
        case privateChannel
        case publicChannel
        case hashtagChannel
    }

    /// Where a tap goes.
    public enum Target: Hashable, Sendable {
        /// A psst room (linked contact or private channel linked to a room).
        case room(String)
        /// A conversation shown in the LoRa tab.
        case conversation(PsstCoreConversation)
    }

    public var id: String
    public var title: String
    public var icon: Icon
    /// The last message („Meno: text“), or a detail line when there is none.
    public var subtitle: String?
    /// Small line under the title (route, linked psst user / room).
    public var detail: String?
    /// Already formatted time of the last message.
    public var time: String?
    public var unread: Int
    /// Kind badge of a channel („Súkromný“, „Verejný ⚠️“, „#hashtag ⚠️“).
    public var badge: String?
    /// Public / #hashtag channel: shown with the warning colour.
    public var isPublic: Bool
    public var target: Target
    /// Slot of a channel on the radio (swipe to remove).
    public var channelSlot: Int?

    public init(id: String, title: String, icon: Icon, subtitle: String? = nil, detail: String? = nil, time: String? = nil,
                unread: Int = 0, badge: String? = nil, isPublic: Bool = false, target: Target, channelSlot: Int? = nil) {
        self.id = id
        self.title = title
        self.icon = icon
        self.subtitle = subtitle
        self.detail = detail
        self.time = time
        self.unread = unread
        self.badge = badge
        self.isPublic = isPublic
        self.target = target
        self.channelSlot = channelSlot
    }
}

public enum PsstCoreHomeTab: Hashable, Sendable {
    case contacts
    case channels
}

/// The LoRa main screen: status chip + „Kontakty | Kanály“, or the empty state without a device.
public struct PsstCoreLoRaHomeState: Equatable, Sendable {
    public var chip: PsstCoreDeviceChipState
    public var contacts: [PsstCoreConversationRowState]
    public var channels: [PsstCoreConversationRowState]
    /// Device can take commands (adding a contact / channel).
    public var isReady: Bool

    public init(chip: PsstCoreDeviceChipState, contacts: [PsstCoreConversationRowState] = [],
                channels: [PsstCoreConversationRowState] = [], isReady: Bool = false) {
        self.chip = chip
        self.contacts = contacts
        self.channels = channels
        self.isReady = isReady
    }

    /// No device paired and nothing to show: the empty state with one button.
    public var isEmpty: Bool { chip.phase == .noDevice && contacts.isEmpty && channels.isEmpty }
    public var showsPublicWarning: Bool { channels.contains(where: \.isPublic) }
}

/// A device found while searching.
public struct PsstCoreFoundDeviceState: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var advertisedName: String
    public var rssi: Int

    public init(id: UUID, name: String, advertisedName: String, rssi: Int) {
        self.id = id
        self.name = name
        self.advertisedName = advertisedName
        self.rssi = rssi
    }
}

/// The „LoRa zariadenie“ screen.
public struct PsstCoreDeviceScreenState: Equatable, Sendable {
    public var deviceName: String?
    public var phase: PsstCoreDevicePhase
    /// „Pripojené“, „Pripája sa…“, „Bluetooth je vypnutý“…
    public var statusText: String
    public var battery: String?
    public var signal: String?
    /// The radio preset line (869,618 MHz · BW 62,5 kHz · SF 7 · CR 5).
    public var radio: String?
    public var firmware: String?
    public var notice: String?

    public init(deviceName: String?, phase: PsstCoreDevicePhase, statusText: String, battery: String? = nil, signal: String? = nil,
                radio: String? = nil, firmware: String? = nil, notice: String? = nil) {
        self.deviceName = deviceName
        self.phase = phase
        self.statusText = statusText
        self.battery = battery
        self.signal = signal
        self.radio = radio
        self.firmware = firmware
        self.notice = notice
    }

    public var hasDevice: Bool { phase != .noDevice && deviceName != nil }
    /// „Pripojiť“ instead of „Odpojiť“.
    public var offersConnect: Bool { phase == .disconnected || phase == .bluetoothOff }
}

/// The „+“ screen: add a contact, create / join a channel.
public struct PsstCoreAddState: Equatable, Sendable {
    public var isReady: Bool
    public var hasPublicChannel: Bool
    public var hasFreeSlot: Bool
    /// Own public key (hex) to give to the other side; nil without a connected device.
    public var ownPublicKeyHex: String?

    public init(isReady: Bool, hasPublicChannel: Bool, hasFreeSlot: Bool, ownPublicKeyHex: String?) {
        self.isReady = isReady
        self.hasPublicChannel = hasPublicChannel
        self.hasFreeSlot = hasFreeSlot
        self.ownPublicKeyHex = ownPublicKeyHex
    }
}

// MARK: - Unread (local only)

/// When the user last opened each LoRa conversation, per account, in UserDefaults. Unread = received messages after
/// that. Messages from before the first use count as read (no flood of badges after an update).
@MainActor
public final class PsstCoreReadMarkers {
    private let defaults: UserDefaults
    private static let key = "psstcore.ui.lastRead"
    private static let sinceKey = "psstcore.ui.readSince"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.sinceKey) == nil {
            defaults.set(Date().timeIntervalSince1970, forKey: Self.sinceKey)
        }
    }

    public static func key(_ conversation: PsstCoreConversation, userID: String?) -> String {
        let account = userID ?? "-"
        return switch conversation {
        case .room(let roomID): "\(account)|r|\(roomID)"
        case .channel(let secretHex): "\(account)|c|\(secretHex)"
        case .contact(let prefixHex): "\(account)|p|\(prefixHex)"
        }
    }

    public func lastRead(_ conversation: PsstCoreConversation, userID: String?) -> Date {
        let all = defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
        let since = defaults.double(forKey: Self.sinceKey)
        return Date(timeIntervalSince1970: all[Self.key(conversation, userID: userID)] ?? since)
    }

    public func markRead(_ conversation: PsstCoreConversation, userID: String?, at date: Date = Date()) {
        var all = defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
        all[Self.key(conversation, userID: userID)] = date.timeIntervalSince1970
        defaults.set(all, forKey: Self.key)
    }

    public func unreadCount(_ messages: [PsstCoreMessage], conversation: PsstCoreConversation, userID: String?) -> Int {
        let since = lastRead(conversation, userID: userID)
        return messages.filter { !$0.isOutgoing && $0.date > since }.count
    }
}

// MARK: - Formatting

public enum PsstCoreRowFormat {
    /// Time today, „včera“-style short date otherwise (like the chat list).
    public static func time(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// „Vy: text“ for own messages, „Meno: text“ otherwise.
    public static func lastMessage(_ message: PsstCoreMessage, senderName: String) -> String {
        let name = message.isOutgoing ? PsstCoreL10n.tr("you") : senderName
        return name.isEmpty ? message.text : "\(name): \(message.text)"
    }
}

// MARK: - Session → state

@MainActor
public extension PsstCoreSession {
    var devicePhase: PsstCoreDevicePhase {
        if isReady { return .connected }
        if linkState != .disconnected { return .pairing }
        if rememberedDeviceID == nil { return .noDevice }
        if bluetoothState == .poweredOff { return .bluetoothOff }
        return .disconnected
    }

    var deviceDisplayName: String? {
        rememberedDeviceName ?? (rememberedDeviceID != nil ? PsstCoreL10n.tr("device") : nil)
    }

    func homeState(readMarkers: PsstCoreReadMarkers, now: Date = Date()) -> PsstCoreLoRaHomeState {
        PsstCoreLoRaHomeState(chip: PsstCoreDeviceChipState(deviceName: deviceDisplayName, phase: devicePhase),
                              contacts: contactRows(readMarkers: readMarkers, now: now),
                              channels: channelRows(readMarkers: readMarkers, now: now),
                              isReady: isReady)
    }

    func deviceScreenState() -> PsstCoreDeviceScreenState {
        let phase = devicePhase
        let statusText: String = if phase == .noDevice, bluetoothState != .poweredOff {
            PsstCoreL10n.tr("no_device")
        } else {
            PsstCoreDisplay.stateText(bluetooth: bluetoothState, link: linkState, client: client.state)
        }
        var firmware: String?
        if let info = client.deviceInfo {
            if let version = info.firmwareVersion, !version.isEmpty {
                firmware = info.buildDate.map { $0.isEmpty ? version : "\(version) (\($0))" } ?? version
            } else {
                firmware = "v\(info.firmwareVersionCode)"
            }
        }
        return PsstCoreDeviceScreenState(deviceName: deviceDisplayName,
                                         phase: phase,
                                         statusText: statusText,
                                         battery: client.batteryMillivolts.map { PsstCoreDisplay.battery(millivolts: $0) },
                                         signal: PsstCoreDisplay.signal(rssi: client.lastRSSI, snr: client.lastSNR),
                                         radio: isReady ? client.selfInfo.map { PsstCoreDisplay.preset($0) } : nil,
                                         firmware: firmware,
                                         notice: notice)
    }

    var foundDevices: [PsstCoreFoundDeviceState] {
        devices.map { PsstCoreFoundDeviceState(id: $0.id, name: $0.displayName, advertisedName: $0.advertisedName, rssi: $0.rssi) }
    }

    var addState: PsstCoreAddState {
        PsstCoreAddState(isReady: isReady,
                         hasPublicChannel: client.channels.contains { $0.secretHex == PsstCoreChannels.publicSecretHex },
                         hasFreeSlot: hasFreeSlot,
                         ownPublicKeyHex: isReady ? client.selfInfo.map { PsstCoreHex.encode($0.publicKey) } : nil)
    }

    /// Radio contacts (a linked psst contact opens its room) and other radios that sent a message.
    private func contactRows(readMarkers: PsstCoreReadMarkers, now: Date) -> [PsstCoreConversationRowState] {
        let prefixLength = PsstCoreLimits.pubKeyPrefixBytes * 2
        var rows: [(row: PsstCoreConversationRowState, sortDate: Date)] = []
        var seen = Set<PsstCoreConversation>()
        for contact in client.contacts {
            let prefix = String(contact.publicKeyHex.prefix(prefixLength))
            let linked = state.contacts.values.first { $0.publicKeyHex == contact.publicKeyHex }
            let conversation: PsstCoreConversation = linked.map { .room($0.roomID) } ?? .contact(prefixHex: prefix)
            seen.insert(conversation)
            var details = [PsstCoreDisplay.hops(contact.hops)]
            if let snr = client.lastSNRByPrefix[prefix], let text = PsstCoreDisplay.signal(rssi: nil, snr: snr) {
                details.append("SNR \(text)")
            }
            if let linked {
                details.append(PsstCoreL10n.tr("linked_user", displayName(userID: linked.userID) ?? linked.userID))
            }
            let heard = client.lastHeard[contact.publicKeyHex] ?? Date(timeIntervalSince1970: TimeInterval(contact.lastAdvert))
            let name = contact.name.isEmpty ? String(contact.publicKeyHex.prefix(12)) : contact.name
            rows.append(row(id: "contact-\(contact.publicKeyHex)", title: name, icon: .person, conversation: conversation,
                            detail: details.joined(separator: " · "), fallbackDate: heard, readMarkers: readMarkers, now: now))
        }
        for conversation in otherConversations(where: { if case .contact = $0 { true } else { false } }) where !seen.contains(conversation) {
            rows.append(row(id: "conversation-\(conversation)", title: PsstCoreConversationView.title(of: conversation, session: self),
                            icon: .person, conversation: conversation, detail: nil, fallbackDate: nil, readMarkers: readMarkers, now: now))
        }
        return rows.sorted { $0.sortDate > $1.sortDate }.map(\.row)
    }

    /// Channels on the radio (a private channel linked to a room opens the room) and channels that are gone from the
    /// radio but have messages.
    private func channelRows(readMarkers: PsstCoreReadMarkers, now: Date) -> [PsstCoreConversationRowState] {
        var rows: [PsstCoreConversationRowState] = []
        var seen = Set<PsstCoreConversation>()
        for slot in client.channels where !slot.isEmpty {
            let kind = kind(of: slot)
            let roomID = linkedRoomID(of: slot)
            let channel = PsstCoreConversation.channel(secretHex: slot.secretHex)
            seen.insert(channel)
            let conversation = roomID.map { PsstCoreConversation.room($0) } ?? channel
            let detail = roomID.map { PsstCoreL10n.tr("linked_room", roomName(roomID: $0) ?? $0) }
            var item = row(id: "slot-\(slot.index)-\(slot.secretHex)",
                           title: slot.name.isEmpty ? PsstCoreL10n.tr("channel_slot", slot.index) : slot.name,
                           icon: kind == .private ? .privateChannel : (kind == .public ? .publicChannel : .hashtagChannel),
                           conversation: conversation, detail: detail, fallbackDate: nil, readMarkers: readMarkers, now: now).row
            item.badge = PsstCoreDisplay.badge(kind)
            item.isPublic = kind != .private
            item.channelSlot = slot.index
            rows.append(item)
        }
        for conversation in otherConversations(where: { if case .channel = $0 { true } else { false } }) where !seen.contains(conversation) {
            rows.append(row(id: "conversation-\(conversation)", title: PsstCoreConversationView.title(of: conversation, session: self),
                            icon: .hashtagChannel, conversation: conversation, detail: nil, fallbackDate: nil,
                            readMarkers: readMarkers, now: now).row)
        }
        return rows
    }

    private func otherConversations(where include: (PsstCoreConversation) -> Bool) -> [PsstCoreConversation] {
        var result: [PsstCoreConversation] = []
        for message in state.messages.reversed() where include(message.conversation) && !result.contains(message.conversation) {
            result.append(message.conversation)
        }
        return result
    }

    private func row(id: String, title: String, icon: PsstCoreConversationRowState.Icon, conversation: PsstCoreConversation,
                     detail: String?, fallbackDate: Date?, readMarkers: PsstCoreReadMarkers,
                     now: Date) -> (row: PsstCoreConversationRowState, sortDate: Date) {
        let messages = messages(in: conversation)
        let last = messages.last
        let target: PsstCoreConversationRowState.Target = conversation.roomID.map { .room($0) } ?? .conversation(conversation)
        let date = last?.date ?? fallbackDate
        let row = PsstCoreConversationRowState(id: id, title: title, icon: icon,
                                               subtitle: last.map { PsstCoreRowFormat.lastMessage($0, senderName: senderDisplayName(of: $0)) },
                                               detail: detail,
                                               time: date.flatMap { $0.timeIntervalSince1970 > 0 ? PsstCoreRowFormat.time($0, now: now) : nil },
                                               unread: readMarkers.unreadCount(messages, conversation: conversation, userID: userID),
                                               target: target)
        return (row, date ?? .distantPast)
    }
}
