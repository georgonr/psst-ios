// PSST (LORA-CORE): the Slovak preset (spec §2), battery estimate and channel helpers (spec §5).
import CryptoKit
import Foundation
import Security

// MARK: - Slovak preset

public enum PsstCorePreset {
    /// 869.618 MHz (SELF_INFO / CMD_SET_RADIO_PARAMS carry MHz × 1000).
    public static let frequencyKHz: UInt32 = 869_618
    /// 62.5 kHz (SELF_INFO / CMD_SET_RADIO_PARAMS carry kHz × 1000).
    public static let bandwidthHz: UInt32 = 62500
    public static let spreadingFactor: UInt8 = 7
    public static let codingRate: UInt8 = 5

    /// Whether the radio already runs the preset. The firmware keeps freq / bw as floats and multiplies by 1000
    /// before truncating, so ±1 is tolerated.
    public static func matches(_ info: PsstCoreSelfInfo) -> Bool {
        abs(Int64(info.frequencyKHz) - Int64(frequencyKHz)) <= 1
            && abs(Int64(info.bandwidthHz) - Int64(bandwidthHz)) <= 1
            && info.spreadingFactor == spreadingFactor
            && info.codingRate == codingRate
    }

    /// CMD_SET_RADIO_PARAMS with the preset, without the client repeat byte (tx power is not touched). The firmware
    /// allows repeat only on 433 / 869.495 / 918 MHz and rejects the whole command with it on 869.618 MHz, so a radio
    /// with repeat on gets it turned off (same as Android).
    public static func command(keepingRepeat clientRepeat: Bool?) -> Data {
        PsstCoreCommands.setRadioParams(frequencyKHz: frequencyKHz, bandwidthHz: bandwidthHz,
                                        spreadingFactor: spreadingFactor, codingRate: codingRate, clientRepeat: nil)
    }

    /// "869.618 MHz · BW 62.5 kHz · SF 7 · CR 5" for any radio parameters (decimal separator of the language).
    public static func describe(frequencyKHz: UInt32, bandwidthHz: UInt32, spreadingFactor: UInt8, codingRate: UInt8,
                                decimalSeparator: String = ".") -> String {
        let mhz = decimal(Double(frequencyKHz) / 1000, digits: 3, separator: decimalSeparator)
        let khz = decimal(Double(bandwidthHz) / 1000, digits: 1, separator: decimalSeparator)
        return "\(mhz) MHz · BW \(khz) kHz · SF \(spreadingFactor) · CR \(codingRate)"
    }

    private static func decimal(_ value: Double, digits: Int, separator: String) -> String {
        var text = String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text.replacingOccurrences(of: ".", with: separator)
    }
}

// MARK: - Battery

public enum PsstCoreBattery {
    public static let emptyMillivolts = 3300
    public static let fullMillivolts = 4200

    /// Linear estimate between 3.3 V (0 %) and 4.2 V (100 %), clamped. nil when the radio reports no battery (0 mV).
    public static func percent(millivolts: Int) -> Int? {
        guard millivolts > 0 else { return nil }
        let ratio = Double(millivolts - emptyMillivolts) / Double(fullMillivolts - emptyMillivolts)
        return Int((min(1, max(0, ratio)) * 100).rounded())
    }
}

// MARK: - Channels

public enum PsstCoreChannelKind: String, Codable, Sendable {
    case `private`
    case `public`
    case hashtag
}

public enum PsstCoreChannels {
    /// Key of the "Public" channel (the firmware pre-configures it in slot 0).
    public static let publicSecretHex = "8b3387e9c5cdea6ac9e5edbaa115cd72"
    public static let publicName = "Public"

    public static var publicSecret: Data { PsstCoreHex.decode(publicSecretHex) ?? Data() }

    /// "#name" in lowercase with the '#' (what the key is derived from and what the slot is called).
    public static func hashtagName(_ input: String) -> String? {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while name.hasPrefix("#") { name.removeFirst() }
        guard !name.isEmpty, !name.contains(where: \.isWhitespace) else { return nil }
        return PsstCoreText.truncateUTF8("#" + name, maxBytes: PsstCoreLimits.maxNameBytes)
    }

    /// Key of a #hashtag channel: the first 16 bytes of SHA-256("#name").
    public static func hashtagSecret(_ hashtagName: String) -> Data {
        Data(SHA256.hash(data: Data(hashtagName.utf8))).prefix(PsstCoreLimits.channelSecretBytes)
    }

    /// 16 bytes from the system CSPRNG (SecRandomCopyBytes).
    public static func randomSecret() -> Data? {
        var bytes = [UInt8](repeating: 0, count: PsstCoreLimits.channelSecretBytes)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes)
    }

    /// Name of a private channel made from a room: the room name cut to 31 UTF-8 bytes.
    public static func privateName(roomName: String) -> String {
        let trimmed = roomName.trimmingCharacters(in: .whitespacesAndNewlines)
        return PsstCoreText.truncateUTF8(trimmed.isEmpty ? "psst" : trimmed, maxBytes: PsstCoreLimits.maxNameBytes)
    }

    /// Public (the public key), #hashtag (the name starts with '#' and the key is derived from it) or private.
    public static func kind(name: String, secret: Data) -> PsstCoreChannelKind {
        if PsstCoreHex.encode(secret) == publicSecretHex { return .public }
        if name.hasPrefix("#"), hashtagSecret(name.lowercased()) == secret { return .hashtag }
        return .private
    }

    /// The slot for a channel: the slot that already has this secret, else the first empty slot, else nil.
    public static func slot(for secret: Data, in slots: [PsstCoreChannelSlot]) -> (index: Int, isExisting: Bool)? {
        if let existing = slots.first(where: { !$0.isEmpty && $0.secret == secret }) { return (existing.index, true) }
        if let free = slots.sorted(by: { $0.index < $1.index }).first(where: \.isEmpty) { return (free.index, false) }
        return nil
    }
}
