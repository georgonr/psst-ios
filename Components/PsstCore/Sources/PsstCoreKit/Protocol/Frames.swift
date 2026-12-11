// PSST (LORA-CORE): frame encoding (commands) and decoding (responses and pushes), byte for byte as in
// examples/companion_radio/MyMesh.cpp (handleCmdFrame, writeContactRespFrame, queueMessage, onChannelMessageRecv,
// processAck, logRxRaw). All integers are little-endian. Over BLE one write / notification is exactly one frame.
import Foundation

// MARK: - Models

/// RESP_CODE_SELF_INFO — reply to CMD_APP_START.
public struct PsstCoreSelfInfo: Equatable, Sendable {
    public var advertType: UInt8
    public var txPowerDbm: UInt8
    public var maxTxPowerDbm: UInt8
    public var publicKey: Data
    public var latitude: Int32
    public var longitude: Int32
    /// `_prefs.freq * 1000` — kHz (869.618 MHz → 869618).
    public var frequencyKHz: UInt32
    /// `_prefs.bw * 1000` — Hz (62.5 kHz → 62500).
    public var bandwidthHz: UInt32
    public var spreadingFactor: UInt8
    public var codingRate: UInt8
    public var name: String

    public var publicKeyHex: String { PsstCoreHex.encode(publicKey) }
}

/// RESP_CODE_DEVICE_INFO — reply to CMD_DEVICE_QUERY. The BLE PIN in bytes 4…7 is skipped on purpose (never kept).
public struct PsstCoreDeviceInfo: Equatable, Sendable {
    public var firmwareVersionCode: UInt8
    public var maxContacts: Int?
    public var maxChannels: Int?
    public var buildDate: String?
    public var manufacturer: String?
    public var firmwareVersion: String?
    /// v9+: client repeat enabled (kept when the radio preset is set).
    public var clientRepeat: Bool?
}

/// A contact on the radio (RESP_CODE_CONTACT, PUSH_CODE_NEW_ADVERT).
public struct PsstCoreContact: Equatable, Sendable, Codable, Identifiable {
    public var publicKey: Data
    public var type: UInt8
    public var flags: UInt8
    /// 0xFF = unknown route (flood); otherwise bits 0…5 are the hop count.
    public var outPathLength: UInt8
    public var name: String
    public var lastAdvert: UInt32
    public var lastModified: UInt32

    public var id: String { publicKeyHex }
    public var publicKeyHex: String { PsstCoreHex.encode(publicKey) }

    /// Hops of the known route; nil = unknown route (flood).
    public var hops: Int? {
        outPathLength == PsstCoreLimits.outPathUnknown ? nil : Int(outPathLength & 63)
    }

    public init(publicKey: Data, type: UInt8 = PsstCoreLimits.contactTypeChat, flags: UInt8 = 0,
                outPathLength: UInt8 = PsstCoreLimits.outPathUnknown, name: String, lastAdvert: UInt32, lastModified: UInt32 = 0) {
        self.publicKey = publicKey
        self.type = type
        self.flags = flags
        self.outPathLength = outPathLength
        self.name = name
        self.lastAdvert = lastAdvert
        self.lastModified = lastModified
    }
}

/// A channel slot (RESP_CODE_CHANNEL_INFO).
public struct PsstCoreChannelSlot: Equatable, Sendable, Identifiable {
    public var index: Int
    public var name: String
    public var secret: Data

    public var id: Int { index }
    public var secretHex: String { PsstCoreHex.encode(secret) }
    /// An empty slot: empty name and an all-zero secret.
    public var isEmpty: Bool { name.isEmpty && secret.allSatisfy { $0 == 0 } }

    public init(index: Int, name: String, secret: Data) {
        self.index = index
        self.name = name
        self.secret = secret
    }
}

/// RESP_CODE_SENT — reply to CMD_SEND_TXT_MSG.
public struct PsstCoreSentInfo: Equatable, Sendable {
    public var isFlood: Bool
    public var expectedAck: UInt32
    public var suggestedTimeoutMs: UInt32
}

/// A received direct message (RESP_CODE_CONTACT_MSG_RECV / _V3).
public struct PsstCoreContactMessage: Equatable, Sendable {
    public var senderPrefix: Data
    public var pathLength: UInt8
    public var textType: UInt8
    public var senderTimestamp: UInt32
    public var text: String
    /// V3 only: SNR in dB.
    public var snr: Double?
}

/// A received channel message (RESP_CODE_CHANNEL_MSG_RECV / _V3). The text is "<node name>: <text>".
public struct PsstCoreChannelMessage: Equatable, Sendable {
    /// 0xFF (as sent by the radio) when the channel is not in a slot any more.
    public var channelIndex: UInt8
    public var pathLength: UInt8
    public var textType: UInt8
    public var senderTimestamp: UInt32
    public var text: String
    public var snr: Double?
}

/// Everything the radio can send.
public enum PsstCoreFrame: Equatable, Sendable {
    case ok
    case error(code: UInt8?)
    case disabled
    case contactsStart(count: UInt32)
    case contact(PsstCoreContact)
    case endOfContacts(lastModified: UInt32)
    case selfInfo(PsstCoreSelfInfo)
    case sent(PsstCoreSentInfo)
    case contactMessage(PsstCoreContactMessage)
    case channelMessage(PsstCoreChannelMessage)
    case noMoreMessages
    case batteryAndStorage(millivolts: UInt16, usedKB: UInt32?, totalKB: UInt32?)
    case deviceInfo(PsstCoreDeviceInfo)
    case channelInfo(PsstCoreChannelSlot)
    case currentTime(UInt32)
    /// A response this app does not use (code kept for request matching).
    case otherResponse(code: UInt8)

    // Pushes (≥ 0x80)
    case pushAdvert(publicKey: Data)
    case pushPathUpdated(publicKey: Data)
    case pushSendConfirmed(ack: UInt32, roundTripMs: UInt32)
    case pushMessageWaiting
    case pushLogRxData(snr: Double, rssi: Int)
    case pushNewAdvert(PsstCoreContact)
    case pushContactDeleted(publicKey: Data)
    case pushContactsFull
    case otherPush(code: UInt8)

    public var isPush: Bool {
        switch self {
        case .pushAdvert, .pushPathUpdated, .pushSendConfirmed, .pushMessageWaiting, .pushLogRxData, .pushNewAdvert,
             .pushContactDeleted, .pushContactsFull, .otherPush:
            true
        default:
            false
        }
    }
}

// MARK: - Commands

public enum PsstCoreCommands {
    /// CMD_APP_START: code, 7 reserved bytes, app name.
    public static func appStart(appName: String = "psst") -> Data {
        var writer = ByteWriter()
        writer.u8(PsstCoreCommand.appStart.rawValue)
        writer.bytes(Data(repeating: 0, count: 7))
        writer.bytes(Data(appName.utf8))
        return writer.data
    }

    /// CMD_DEVICE_QUERY: code, the protocol version the app understands.
    public static func deviceQuery(appVersion: UInt8 = PsstCoreLimits.appProtocolVersion) -> Data {
        Data([PsstCoreCommand.deviceQuery.rawValue, appVersion])
    }

    /// CMD_SET_DEVICE_TIME: code, UTC epoch seconds.
    public static func setDeviceTime(_ epochSeconds: UInt32) -> Data {
        var writer = ByteWriter()
        writer.u8(PsstCoreCommand.setDeviceTime.rawValue)
        writer.u32(epochSeconds)
        return writer.data
    }

    public static func getBatteryAndStorage() -> Data { Data([PsstCoreCommand.getBatteryAndStorage.rawValue]) }

    /// CMD_GET_CONTACTS without the optional `since` (all contacts).
    public static func getContacts() -> Data { Data([PsstCoreCommand.getContacts.rawValue]) }

    public static func getChannel(_ index: UInt8) -> Data { Data([PsstCoreCommand.getChannel.rawValue, index]) }

    /// CMD_SET_CHANNEL: code, index, name (32 bytes, NUL padded), 16-byte secret. Empty name + zero secret clears it.
    public static func setChannel(index: UInt8, name: String, secret: Data) -> Data {
        var writer = ByteWriter()
        writer.u8(PsstCoreCommand.setChannel.rawValue)
        writer.u8(index)
        writer.fixed(Data(PsstCoreText.truncateUTF8(name, maxBytes: PsstCoreLimits.maxNameBytes).utf8), size: 32)
        writer.fixed(secret, size: PsstCoreLimits.channelSecretBytes)
        return writer.data
    }

    public static func syncNextMessage() -> Data { Data([PsstCoreCommand.syncNextMessage.rawValue]) }

    /// CMD_SET_RADIO_PARAMS: code, freq (kHz) u32, bw (Hz) u32, sf, cr [, client repeat]. The firmware sets repeat to
    /// off when the byte is missing, so a radio with repeat on gets it back (`clientRepeat: true`).
    public static func setRadioParams(frequencyKHz: UInt32, bandwidthHz: UInt32, spreadingFactor: UInt8, codingRate: UInt8,
                                      clientRepeat: Bool? = nil) -> Data {
        var writer = ByteWriter()
        writer.u8(PsstCoreCommand.setRadioParams.rawValue)
        writer.u32(frequencyKHz)
        writer.u32(bandwidthHz)
        writer.u8(spreadingFactor)
        writer.u8(codingRate)
        if let clientRepeat { writer.u8(clientRepeat ? 1 : 0) }
        return writer.data
    }

    /// CMD_ADD_UPDATE_CONTACT: code, pubkey (32), type, flags, out_path_len, out_path (64), name (32), last_advert,
    /// lat, lon (updateContactFromFrame reads the full fixed part, so it is always sent whole).
    public static func addUpdateContact(publicKey: Data, name: String, lastAdvert: UInt32,
                                        type: UInt8 = PsstCoreLimits.contactTypeChat, flags: UInt8 = 0,
                                        outPathLength: UInt8 = PsstCoreLimits.outPathUnknown) -> Data {
        var writer = ByteWriter()
        writer.u8(PsstCoreCommand.addUpdateContact.rawValue)
        writer.fixed(publicKey, size: PsstCoreLimits.publicKeyBytes)
        writer.u8(type)
        writer.u8(flags)
        writer.u8(outPathLength)
        writer.fixed(Data(), size: PsstCoreLimits.maxPathBytes)
        writer.fixed(Data(PsstCoreText.truncateUTF8(name, maxBytes: PsstCoreLimits.maxNameBytes).utf8), size: 32)
        writer.u32(lastAdvert)
        writer.i32(0) // gps_lat
        writer.i32(0) // gps_lon
        return writer.data
    }

    /// CMD_SEND_TXT_MSG: code, txt_type (0 plain), attempt, timestamp, 6-byte pubkey prefix, UTF-8 text.
    public static func sendTextMessage(text: String, recipientPrefix: Data, timestamp: UInt32, attempt: UInt8 = 0) -> Data {
        var writer = ByteWriter()
        writer.u8(PsstCoreCommand.sendTextMessage.rawValue)
        writer.u8(0)
        writer.u8(attempt)
        writer.u32(timestamp)
        writer.fixed(recipientPrefix, size: PsstCoreLimits.pubKeyPrefixBytes)
        writer.bytes(Data(text.utf8))
        return writer.data
    }

    /// CMD_SEND_CHANNEL_TXT_MSG: code, txt_type (0 plain), channel index, timestamp, UTF-8 text.
    public static func sendChannelTextMessage(text: String, channelIndex: UInt8, timestamp: UInt32) -> Data {
        var writer = ByteWriter()
        writer.u8(PsstCoreCommand.sendChannelTextMessage.rawValue)
        writer.u8(0)
        writer.u8(channelIndex)
        writer.u32(timestamp)
        writer.bytes(Data(text.utf8))
        return writer.data
    }
}

// MARK: - Decoding

public enum PsstCoreFrameDecoder {
    /// Decodes one frame; nil for an empty or truncated frame.
    public static func decode(_ data: Data) -> PsstCoreFrame? {
        var reader = ByteReader(data)
        guard let code = reader.u8() else { return nil }
        if code >= 0x80 { return decodePush(code: code, reader: &reader) }
        guard let response = PsstCoreResponseCode(rawValue: code) else { return .otherResponse(code: code) }
        switch response {
        case .ok:
            return .ok
        case .err:
            return .error(code: reader.u8())
        case .disabled:
            return .disabled
        case .contactsStart:
            return reader.u32().map { .contactsStart(count: $0) }
        case .contact:
            return contact(&reader).map { .contact($0) }
        case .endOfContacts:
            return .endOfContacts(lastModified: reader.u32() ?? 0)
        case .selfInfo:
            return selfInfo(&reader).map { .selfInfo($0) }
        case .sent:
            guard let flood = reader.u8(), let ack = reader.u32(), let timeout = reader.u32() else { return nil }
            return .sent(PsstCoreSentInfo(isFlood: flood == 1, expectedAck: ack, suggestedTimeoutMs: timeout))
        case .contactMessage:
            return contactMessage(&reader, snr: nil).map { .contactMessage($0) }
        case .contactMessageV3:
            guard let snr = reader.i8(), reader.data(2) != nil else { return nil }
            return contactMessage(&reader, snr: Double(snr) / 4).map { .contactMessage($0) }
        case .channelMessage:
            return channelMessage(&reader, snr: nil).map { .channelMessage($0) }
        case .channelMessageV3:
            guard let snr = reader.i8(), reader.data(2) != nil else { return nil }
            return channelMessage(&reader, snr: Double(snr) / 4).map { .channelMessage($0) }
        case .noMoreMessages:
            return .noMoreMessages
        case .currentTime:
            return reader.u32().map { .currentTime($0) }
        case .batteryAndStorage:
            guard let millivolts = reader.u16() else { return nil }
            return .batteryAndStorage(millivolts: millivolts, usedKB: reader.u32(), totalKB: reader.u32())
        case .deviceInfo:
            return deviceInfo(&reader).map { .deviceInfo($0) }
        case .channelInfo:
            guard let index = reader.u8(), let nameField = reader.data(32), let secret = reader.data(16) else { return nil }
            return .channelInfo(PsstCoreChannelSlot(index: Int(index), name: PsstCoreText.decodeCString(nameField), secret: secret))
        case .channelDataReceived:
            return .otherResponse(code: code)
        }
    }

    private static func decodePush(code: UInt8, reader: inout ByteReader) -> PsstCoreFrame? {
        guard let push = PsstCorePushCode(rawValue: code) else { return .otherPush(code: code) }
        switch push {
        case .advert:
            return reader.data(PsstCoreLimits.publicKeyBytes).map { .pushAdvert(publicKey: $0) }
        case .pathUpdated:
            return reader.data(PsstCoreLimits.publicKeyBytes).map { .pushPathUpdated(publicKey: $0) }
        case .sendConfirmed:
            guard let ack = reader.u32() else { return nil }
            return .pushSendConfirmed(ack: ack, roundTripMs: reader.u32() ?? 0)
        case .messageWaiting:
            return .pushMessageWaiting
        case .logRxData:
            guard let snr = reader.i8(), let rssi = reader.i8() else { return nil }
            return .pushLogRxData(snr: Double(snr) / 4, rssi: Int(rssi))
        case .newAdvert:
            return contact(&reader).map { .pushNewAdvert($0) }
        case .contactDeleted:
            return reader.data(PsstCoreLimits.publicKeyBytes).map { .pushContactDeleted(publicKey: $0) }
        case .contactsFull:
            return .pushContactsFull
        }
    }

    /// writeContactRespFrame after the code: pubkey, type, flags, out_path_len, out_path (64), name (32),
    /// last_advert, lat, lon, lastmod.
    private static func contact(_ reader: inout ByteReader) -> PsstCoreContact? {
        guard let key = reader.data(PsstCoreLimits.publicKeyBytes), let type = reader.u8(), let flags = reader.u8(),
              let pathLength = reader.u8(), reader.data(PsstCoreLimits.maxPathBytes) != nil,
              let nameField = reader.data(32), let lastAdvert = reader.u32() else { return nil }
        _ = reader.i32() // lat
        _ = reader.i32() // lon
        let lastModified = reader.u32() ?? 0
        return PsstCoreContact(publicKey: key, type: type, flags: flags, outPathLength: pathLength,
                               name: PsstCoreText.decodeCString(nameField), lastAdvert: lastAdvert, lastModified: lastModified)
    }

    private static func selfInfo(_ reader: inout ByteReader) -> PsstCoreSelfInfo? {
        guard let type = reader.u8(), let txPower = reader.u8(), let maxTxPower = reader.u8(),
              let key = reader.data(PsstCoreLimits.publicKeyBytes), let lat = reader.i32(), let lon = reader.i32(),
              reader.data(4) != nil, // multi_acks, advert_loc_policy, telemetry modes, manual_add_contacts
              let frequency = reader.u32(), let bandwidth = reader.u32(), let sf = reader.u8(), let cr = reader.u8() else {
            return nil
        }
        let name = PsstCoreText.decodeCString(reader.rest())
        return PsstCoreSelfInfo(advertType: type, txPowerDbm: txPower, maxTxPowerDbm: maxTxPower, publicKey: key,
                                latitude: lat, longitude: lon, frequencyKHz: frequency, bandwidthHz: bandwidth,
                                spreadingFactor: sf, codingRate: cr, name: name)
    }

    private static func deviceInfo(_ reader: inout ByteReader) -> PsstCoreDeviceInfo? {
        guard let versionCode = reader.u8() else { return nil }
        var info = PsstCoreDeviceInfo(firmwareVersionCode: versionCode)
        guard let maxContactsHalf = reader.u8(), let maxChannels = reader.u8() else { return info }
        info.maxContacts = Int(maxContactsHalf) * 2
        info.maxChannels = Int(maxChannels)
        guard reader.data(4) != nil else { return info } // BLE PIN: skipped, never kept or logged
        info.buildDate = reader.cString(size: 12)
        info.manufacturer = reader.cString(size: 40)
        info.firmwareVersion = reader.cString(size: 20)
        info.clientRepeat = reader.u8().map { $0 != 0 }
        return info
    }

    private static func contactMessage(_ reader: inout ByteReader, snr: Double?) -> PsstCoreContactMessage? {
        guard let prefix = reader.data(PsstCoreLimits.pubKeyPrefixBytes), let pathLength = reader.u8(),
              let textType = reader.u8(), let timestamp = reader.u32() else { return nil }
        if textType == 2 { _ = reader.data(4) } // TXT_TYPE_SIGNED_PLAIN: 4-byte sender prefix before the text
        return PsstCoreContactMessage(senderPrefix: prefix, pathLength: pathLength, textType: textType,
                                      senderTimestamp: timestamp, text: PsstCoreText.decodeCString(reader.rest()), snr: snr)
    }

    private static func channelMessage(_ reader: inout ByteReader, snr: Double?) -> PsstCoreChannelMessage? {
        guard let index = reader.u8(), let pathLength = reader.u8(), let textType = reader.u8(), let timestamp = reader.u32() else {
            return nil
        }
        return PsstCoreChannelMessage(channelIndex: index, pathLength: pathLength, textType: textType,
                                      senderTimestamp: timestamp, text: PsstCoreText.decodeCString(reader.rest()), snr: snr)
    }
}
