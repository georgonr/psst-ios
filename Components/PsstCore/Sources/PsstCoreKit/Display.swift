// PSST (LORA-CORE): texts shown for the radio and in the timeline (shared by the views and the app glue).
import Foundation

public enum PsstCoreDisplay {
    /// "Pripojené" / "Pripája sa…" / "Odpojené" / "Bluetooth je vypnutý".
    public static func stateText(bluetooth: PsstCoreBluetoothState, link: PsstCoreLinkState, client: PsstCoreClientState) -> String {
        switch bluetooth {
        case .poweredOff: return PsstCoreL10n.tr("bt_off")
        case .unauthorized: return PsstCoreL10n.tr("bt_unauthorized")
        case .unsupported: return PsstCoreL10n.tr("bt_unsupported")
        case .poweredOn, .unknown: break
        }
        if client == .ready { return PsstCoreL10n.tr("connected") }
        if link == .connecting || client == .handshaking || link == .connected { return PsstCoreL10n.tr("connecting") }
        return PsstCoreL10n.tr("disconnected")
    }

    /// "82 % · 4050 mV".
    public static func battery(millivolts: Int) -> String {
        let percent = PsstCoreBattery.percent(millivolts: millivolts).map { "\($0) % · " } ?? ""
        return "\(percent)\(millivolts) mV"
    }

    /// "-87 dBm / 6,5 dB" (either part may be missing).
    public static func signal(rssi: Int?, snr: Double?, decimalSeparator: String = PsstCoreL10n.decimalSeparator) -> String? {
        var parts: [String] = []
        if let rssi { parts.append("\(rssi) dBm") }
        if let snr { parts.append("\(decimal(snr, separator: decimalSeparator)) dB") }
        return parts.isEmpty ? nil : parts.joined(separator: " / ")
    }

    public static func preset(_ info: PsstCoreSelfInfo, decimalSeparator: String = PsstCoreL10n.decimalSeparator) -> String {
        PsstCorePreset.describe(frequencyKHz: info.frequencyKHz, bandwidthHz: info.bandwidthHz, spreadingFactor: info.spreadingFactor,
                                codingRate: info.codingRate, decimalSeparator: decimalSeparator)
    }

    /// "neznáma trasa" / "priamo" / "Skoky: 2".
    public static func hops(_ hops: Int?) -> String {
        guard let hops else { return PsstCoreL10n.tr("hops_flood") }
        return hops == 0 ? PsstCoreL10n.tr("direct") : PsstCoreL10n.tr("hops", hops)
    }

    /// The timeline label of a LoRa message: "📡 LoRa" (+ " · <status>" for own messages).
    public static func timelineLabel(for message: PsstCoreMessage) -> String {
        let label = PsstCoreL10n.tr("label_lora")
        guard message.isOutgoing, let status = message.status.text else { return label }
        return "\(label) · \(status)"
    }

    /// "🌐 Internet" on Matrix messages of rooms with a LoRa link (nothing in rooms without one).
    public static var internetLabel: String { PsstCoreL10n.tr("label_internet") }

    /// Badge of a channel slot.
    public static func badge(_ kind: PsstCoreChannelKind) -> String {
        switch kind {
        case .private: "\(PsstCoreL10n.tr("private")) 🔒"
        case .public: "\(PsstCoreL10n.tr("public")) ⚠️"
        case .hashtag: "\(PsstCoreL10n.tr("hashtag")) ⚠️"
        }
    }

    static func decimal(_ value: Double, separator: String) -> String {
        let text = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
        let trimmed = text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        return trimmed.replacingOccurrences(of: ".", with: separator)
    }
}
