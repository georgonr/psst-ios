// PSST (LORA-CORE): where received LoRa messages go and how a room sends (spec §4–§6).
import Foundation

/// Who sent a received message and where it is shown.
public struct PsstCoreDestination: Equatable, Sendable {
    public var conversation: PsstCoreConversation
    public var senderName: String
    public var senderUserID: String?
}

/// How a room reaches LoRa.
public enum PsstCoreRoomLink: Equatable, Sendable {
    /// A DM with a linked psst contact.
    case direct(PsstCoreLinkedContact)
    /// A room linked to a private channel; `slotIndex` is nil while the channel is not on the radio.
    case channel(PsstCoreChannelLink, slotIndex: Int?)

    /// Bytes a text may have: 160 for direct messages; for channels the radio sends "<own name>: <text>" in 160 bytes.
    public func maxTextBytes(ownName: String) -> Int {
        switch self {
        case .direct: PsstCoreLimits.maxTextBytes
        case .channel: PsstCoreRouting.maxChannelTextBytes(ownName: ownName)
        }
    }
}

public enum PsstCoreRouting {
    /// Channel texts arrive as "<node name>: <text>": the name before the first ": " (nil when there is none).
    public static func splitChannelText(_ text: String) -> (name: String?, text: String) {
        guard let range = text.range(of: ": ") else { return (nil, text) }
        let name = String(text[..<range.lowerBound])
        guard !name.isEmpty else { return (nil, text) }
        return (name, String(text[range.upperBound...]))
    }

    /// sendGroupMessage puts "<name>: " in front and cuts the whole to MAX_TEXT_LEN.
    public static func maxChannelTextBytes(ownName: String) -> Int {
        max(0, PsstCoreLimits.maxTextBytes - ownName.utf8.count - 2)
    }

    /// A direct message: the DM of the psst user whose card has the sender's pubkey prefix; else "other LoRa messages"
    /// with the radio's name if the radio knows it.
    public static func destination(directFrom prefix: Data, state: PsstCoreAccountState,
                                   radioContacts: [PsstCoreContact]) -> PsstCoreDestination {
        if let contact = state.contact(publicKeyPrefix: prefix) {
            return PsstCoreDestination(conversation: .room(contact.roomID), senderName: contact.name, senderUserID: contact.userID)
        }
        let radioName = radioContacts.first { $0.publicKey.prefix(PsstCoreLimits.pubKeyPrefixBytes) == prefix }?.name
        return PsstCoreDestination(conversation: .contact(prefixHex: PsstCoreHex.encode(prefix)),
                                   senderName: radioName ?? PsstCoreHex.encode(prefix), senderUserID: nil)
    }

    /// A channel message: the psst room linked to the slot's secret, else the LoRa tab's channel view. The node name is
    /// mapped to a psst user when a card with that radio name exists.
    public static func destination(channelIndex: UInt8, text: String, slots: [PsstCoreChannelSlot],
                                   state: PsstCoreAccountState) -> (destination: PsstCoreDestination, text: String) {
        let split = splitChannelText(text)
        let senderName = split.name ?? "?"
        let userID = split.name.flatMap { name in
            state.contacts.values.sorted { $0.cardTimestamp > $1.cardTimestamp }.first { $0.name == name }?.userID
        }
        let slot = slots.first { $0.index == Int(channelIndex) && !$0.isEmpty }
        let secretHex = slot?.secretHex ?? "slot-\(channelIndex)"
        if let link = state.channelLink(secretHex: secretHex) {
            return (PsstCoreDestination(conversation: .room(link.roomID), senderName: senderName, senderUserID: userID), split.text)
        }
        return (PsstCoreDestination(conversation: .channel(secretHex: secretHex), senderName: senderName, senderUserID: userID), split.text)
    }

    /// The room's LoRa link: a linked contact in this DM first, then a linked channel.
    public static func link(roomID: String, state: PsstCoreAccountState, slots: [PsstCoreChannelSlot]) -> PsstCoreRoomLink? {
        if let contact = state.contact(roomID: roomID) { return .direct(contact) }
        if let link = state.channelLinks[roomID] {
            let slot = slots.first { !$0.isEmpty && $0.secret == link.secret }
            return .channel(link, slotIndex: slot?.index)
        }
        return nil
    }

    /// Too long for LoRa: the "{n}/{max} B" message, else nil.
    public static func tooLongMessage(text: String, maxBytes: Int) -> String? {
        let count = text.utf8.count
        guard count > maxBytes else { return nil }
        return PsstCoreL10n.tr("too_long", count, maxBytes)
    }
}

/// What the composer does with a typed message (spec §6).
public enum PsstCoreSendDecision: Equatable, Sendable {
    /// Normal Matrix send.
    case matrix
    /// Send over LoRa.
    case lora
    /// LoRa is required (offline or "Len LoRa") but the text is too long: show the message, keep the text.
    case tooLong(String)
    /// "Len LoRa" is on but the radio is not connected / the channel is not on the radio: keep the text.
    case unavailable(String)
}

public enum PsstCoreComposerRules {
    /// - offline + radio connected + room linked → LoRa;
    /// - "Len LoRa" → LoRa only, never Matrix (unavailable without the radio);
    /// - otherwise Matrix.
    public static func decision(text: String, link: PsstCoreRoomLink?, isLoRaOnly: Bool, isOnline: Bool,
                                isRadioReady: Bool, ownName: String) -> PsstCoreSendDecision {
        let wantsLoRa = isLoRaOnly || (!isOnline && isRadioReady && link != nil)
        guard wantsLoRa else { return .matrix }
        guard let link, isRadioReady else { return .unavailable(PsstCoreL10n.tr("lora_unavailable")) }
        if case .channel(_, nil) = link { return .unavailable(PsstCoreL10n.tr("lora_unavailable")) }
        if let message = PsstCoreRouting.tooLongMessage(text: text, maxBytes: link.maxTextBytes(ownName: ownName)) {
            return .tooLong(message)
        }
        return .lora
    }
}
