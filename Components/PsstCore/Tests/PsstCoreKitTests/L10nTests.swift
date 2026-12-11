// PSST (LORA-CORE): texts — exactly the spec's (§8) in both languages, the same keys in en and sk, and no Meshtastic
// left in code or texts (except the one-time migration notice).
import Foundation
@testable import PsstCoreKit
import Testing

@Suite struct L10nTests {
    static let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let repo = package.deletingLastPathComponent().deletingLastPathComponent()

    func strings(_ language: String) throws -> [String: String] {
        let url = Self.package.appendingPathComponent("Sources/PsstCoreKit/Resources/\(language).lproj/Localizable.strings")
        return try #require(NSDictionary(contentsOf: url) as? [String: String])
    }

    /// Spec §8 (placeholders {n} {max} {name} are %1$@ / %2$@ here).
    static let spec: [String: (sk: String, en: String)] = [
        "title": ("LoRa", "LoRa"),
        "device": ("Zariadenie psstCore", "psstCore device"),
        "find": ("Vyhľadať zariadenie psstCore", "Find psstCore device"),
        "pin_hint": ("Pri prvom pripojení zadajte PIN zariadenia do 30 sekúnd (ak to nestihnete, vyhľadajte ho a ťuknite naň znova). Potom sa psst pripája sám.",
                     "Enter the device PIN within 30 seconds when connecting for the first time (if you miss it, search again and tap the device). After that psst connects by itself."),
        "connected": ("Pripojené", "Connected"),
        "connecting": ("Pripája sa…", "Connecting…"),
        "disconnected": ("Odpojené", "Disconnected"),
        "bt_off": ("Bluetooth je vypnutý", "Bluetooth is off"),
        "battery": ("Batéria", "Battery"),
        "signal": ("Signál", "Signal"),
        "firmware": ("Firmvér", "Firmware"),
        "preset_set": ("Nastavený slovenský preset (869,618 MHz, BW 62,5 kHz, SF 7, CR 5).",
                       "Slovak preset set (869.618 MHz, BW 62.5 kHz, SF 7, CR 5)."),
        "disconnect": ("Odpojiť", "Disconnect"),
        "forget": ("Zabudnúť zariadenie", "Forget device"),
        "contacts_in_range": ("Kontakty v dosahu", "Contacts in range"),
        "hops_flood": ("neznáma trasa", "unknown route"),
        "channels": ("Kanály", "Channels"),
        "private": ("Súkromný", "Private"),
        "public": ("Verejný", "Public"),
        "hashtag": ("#hashtag", "#hashtag"),
        "create_private": ("Vytvoriť súkromný LoRa kanál", "Create a private LoRa channel"),
        "join_public": ("Pripojiť sa k verejnému kanálu", "Join the public channel"),
        "join_hashtag": ("Pripojiť sa k #hashtag kanálu…", "Join a #hashtag channel…"),
        "remove_channel": ("Odstrániť kanál", "Remove channel"),
        "public_warning": ("Verejný kanál a #hashtag kanály nie sú súkromné: správy si prečíta každý, kto pozná verejný kľúč alebo názov kanála.",
                           "The public channel and #hashtag channels are not private: anyone who knows the public key or the channel name can read the messages."),
        "other_messages": ("Iné LoRa správy", "Other LoRa messages"),
        "label_lora": ("📡 LoRa", "📡 LoRa"),
        "label_internet": ("🌐 Internet", "🌐 Internet"),
        "offline_offer": ("Nie ste pripojení k internetu. Poslať cez 📡 LoRa?", "You're offline. Send via 📡 LoRa?"),
        "send_via_lora": ("Poslať cez LoRa", "Send via LoRa"),
        "lora_only": ("Len LoRa", "LoRa only"),
        "lora_only_sub": ("Správy z tohto rozhovoru idú len cez LoRa, nie cez internet.",
                          "Messages from this conversation go only via LoRa, not via the internet."),
        "status_sending": ("Odosiela sa…", "Sending…"),
        "status_sent": ("Odoslané", "Sent"),
        "status_delivered": ("Doručené", "Delivered"),
        "status_failed": ("Nedoručené", "Not delivered"),
        "too_long": ("Správa je pre LoRa príliš dlhá (%1$@/%2$@ B).", "The message is too long for LoRa (%1$@/%2$@ B)."),
        "contact_linked": ("📡 LoRa kontakt prepojený", "📡 LoRa contact linked"),
        "channel_linked": ("📡 LoRa kanál pripojený: %1$@", "📡 LoRa channel joined: %1$@"),
        "no_slot": ("Zariadenie nemá voľné miesto pre ďalší kanál.", "The device has no free slot for another channel."),
        "migration_title": ("LoRa odteraz cez psstCore", "LoRa now uses psstCore"),
        "migration_body": ("psst už nepodporuje rádiá Meshtastic. Správy cez LoRa teraz posiela cez zariadenia psstCore (protokol MeshCore). Predchádzajúce rádio sme odpojili.",
                           "psst no longer supports Meshtastic radios. LoRa messages now go through psstCore devices (MeshCore protocol). Your previous radio has been disconnected."),
        "got_it": ("Rozumiem", "Got it")
    ]

    @Test func specTextsAreExact() throws {
        let sk = try strings("sk")
        let en = try strings("en")
        for (key, value) in Self.spec {
            #expect(sk[key] == value.sk, "sk \(key)")
            #expect(en[key] == value.en, "en \(key)")
        }
    }

    @Test func bothLanguagesHaveTheSameKeys() throws {
        #expect(Set(try strings("sk").keys) == Set(try strings("en").keys))
    }

    @Test func meshtasticOnlyInTheMigrationNotice() throws {
        for language in ["sk", "en"] {
            for (key, value) in try strings(language) where key != "migration_body" {
                #expect(!value.localizedCaseInsensitiveContains("meshtastic"), "\(language) \(key)")
            }
        }
        let infoPlists = ["en", "en-US", "sk"].map { Self.repo.appendingPathComponent("ElementX/Resources/Localizations/\($0).lproj/InfoPlist.strings") }
        for url in infoPlists {
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(!text.localizedCaseInsensitiveContains("meshtastic"), "\(url.lastPathComponent)")
        }
    }

    @Test func bluetoothUsageTextIsTheSpecText() throws {
        let sk = try String(contentsOf: Self.repo.appendingPathComponent("ElementX/Resources/Localizations/sk.lproj/InfoPlist.strings"), encoding: .utf8)
        let en = try String(contentsOf: Self.repo.appendingPathComponent("ElementX/Resources/Localizations/en.lproj/InfoPlist.strings"), encoding: .utf8)
        #expect(sk.contains(#""NSBluetoothAlwaysUsageDescription" = "psst sa pripája k vášmu zariadeniu psstCore (LoRa), aby mohol posielať správy bez internetu.";"#))
        #expect(en.contains(#""NSBluetoothAlwaysUsageDescription" = "psst connects to your psstCore (LoRa) device to send messages without the internet.";"#))
    }

    @Test func formattedTexts() {
        #expect(PsstCoreL10n.tr("too_long", 170, 160).contains("170/160 B"))
        #expect(PsstCoreTimelineEvent.channel(PsstCoreChannelShare(name: "Rodina", secretHex: String(repeating: "0", count: 32))).timelineText
            .hasSuffix(": Rodina"))
        let own = PsstCoreMessage(conversation: .room("!r"), isOutgoing: true, senderName: "J", senderUserID: nil, text: "x",
                                  date: .now, status: .delivered)
        #expect(PsstCoreDisplay.timelineLabel(for: own) == "📡 LoRa · " + PsstCoreL10n.tr("status_delivered"))
        var received = own
        received.isOutgoing = false
        received.status = .received
        #expect(PsstCoreDisplay.timelineLabel(for: received) == "📡 LoRa")
        #expect(PsstCoreDisplay.signal(rssi: -87, snr: 6.5, decimalSeparator: ",") == "-87 dBm / 6,5 dB")
        #expect(PsstCoreDisplay.hops(nil) == PsstCoreL10n.tr("hops_flood"))
    }
}
