// PSST (LORA-UI): the state behind the new LoRa screens (chip, contacts / channels rows, local unread) and its texts.
import Foundation
@testable import PsstCoreKit
@testable import PsstCoreUI
import Testing

@MainActor
@Suite struct LoRaUITests {
    let me = "@me:psst.pro"

    func ready(_ radio: RadioHarness, contacts: [Data] = []) {
        radio.session.configure(bridge: FakeBridge(userID: me))
        radio.handshake(contacts: contacts)
        radio.drain([])
    }

    func markers() -> PsstCoreReadMarkers {
        let name = "psstcore.ui.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        // Everything after 2025-01-01 counts.
        defaults.set(1_735_689_600.0, forKey: "psstcore.ui.readSince")
        return PsstCoreReadMarkers(defaults: defaults)
    }

    @Test func chipTexts() {
        #expect(PsstCoreDeviceChipState(deviceName: nil, phase: .noDevice).text == PsstCoreL10n.tr("not_connected"))
        #expect(PsstCoreDeviceChipState(deviceName: "SK Geo Blue", phase: .connected).text
            == "📡 SK Geo Blue · " + PsstCoreL10n.tr("chip_connected"))
        #expect(PsstCoreDeviceChipState(deviceName: "SK Geo Blue", phase: .pairing).text
            == "📡 SK Geo Blue · " + PsstCoreL10n.tr("chip_connecting"))
    }

    @Test func noDeviceIsTheEmptyState() {
        let radio = RadioHarness()
        let state = radio.session.homeState(readMarkers: markers())
        #expect(state.chip.phase == .noDevice)
        #expect(state.isEmpty)
        #expect(radio.session.deviceScreenState().statusText == PsstCoreL10n.tr("no_device"))
    }

    @Test func connectedDeviceScreenShowsBatterySignalRadio() {
        let radio = RadioHarness()
        ready(radio)
        let device = radio.session.deviceScreenState()
        #expect(device.phase == .connected)
        #expect(device.battery == PsstCoreDisplay.battery(millivolts: 3900))
        #expect(device.radio != nil)
        #expect(device.firmware?.hasPrefix("v1.19.0-psstcore.1") == true)
        #expect(!device.offersConnect)
        let home = radio.session.homeState(readMarkers: markers())
        #expect(home.chip.phase == .connected)
        #expect(!home.isEmpty)
    }

    @Test func publicChannelRowHasTheWarning() {
        let radio = RadioHarness()
        ready(radio)
        let home = radio.session.homeState(readMarkers: markers())
        #expect(home.channels.count == 1)
        #expect(home.channels[0].isPublic)
        #expect(home.channels[0].badge == PsstCoreDisplay.badge(.public))
        #expect(home.channels[0].channelSlot == 0)
        #expect(home.showsPublicWarning)
        #expect(home.channels[0].target == .conversation(.channel(secretHex: PsstCoreChannels.publicSecretHex)))
    }

    @Test func contactRowHasLastMessageAndLocalUnread() {
        let radio = RadioHarness()
        let key = RadioFrames.key(0x99)
        ready(radio, contacts: [RadioFrames.contact(key: key, name: "Peter T-LoRa")])
        radio.transport.reply(RadioFrames.messageWaiting)
        radio.drain([RadioFrames.contactMessageV3(prefix: key.prefix(6), text: "ahoj"),
                     RadioFrames.contactMessageV3(prefix: key.prefix(6), text: "si tam?", timestamp: 1_765_400_050)])
        let readMarkers = markers()
        var home = radio.session.homeState(readMarkers: readMarkers)
        let row = try? #require(home.contacts.first)
        #expect(row?.title == "Peter T-LoRa")
        #expect(row?.subtitle?.hasSuffix("si tam?") == true)
        #expect(row?.unread == 2)
        #expect(row?.time != nil)
        let conversation = PsstCoreConversation.contact(prefixHex: PsstCoreHex.encode(key.prefix(6)))
        #expect(row?.target == .conversation(conversation))
        readMarkers.markRead(conversation, userID: me, at: Date(timeIntervalSince1970: 1_765_400_100))
        home = radio.session.homeState(readMarkers: readMarkers)
        #expect(home.contacts.first?.unread == 0)
    }

    @Test func readMarkersArePerAccount() {
        let readMarkers = markers()
        let conversation = PsstCoreConversation.channel(secretHex: "aa")
        readMarkers.markRead(conversation, userID: "@a:psst.pro", at: Date(timeIntervalSince1970: 2_000_000_000))
        #expect(readMarkers.lastRead(conversation, userID: "@a:psst.pro") == Date(timeIntervalSince1970: 2_000_000_000))
        #expect(readMarkers.lastRead(conversation, userID: "@b:psst.pro") == Date(timeIntervalSince1970: 1_735_689_600))
    }

    @Test func ownMessagePrefix() {
        let own = PsstCoreMessage(conversation: .channel(secretHex: "aa"), isOutgoing: true, senderName: "Jano", senderUserID: nil,
                                  text: "ok", date: .now, status: .sent)
        #expect(PsstCoreRowFormat.lastMessage(own, senderName: "Jano") == PsstCoreL10n.tr("you") + ": ok")
    }

    /// The new texts, exactly, in both languages.
    static let texts: [String: (sk: String, en: String)] = [
        "lora_device": ("LoRa zariadenie", "LoRa device"),
        "contacts": ("Kontakty", "Contacts"),
        "not_connected": ("Zariadenie nepripojené", "Device not connected"),
        "chip_connected": ("pripojené", "connected"),
        "connect_device": ("Pripojiť LoRa zariadenie", "Connect a LoRa device"),
        "add": ("Pridať", "Add"),
        "add_contact": ("Pridať kontakt", "Add contact")
    ]

    @Test func newTextsAreExact() throws {
        for language in ["sk", "en"] {
            let url = L10nTests.package.appendingPathComponent("Sources/PsstCoreKit/Resources/\(language).lproj/Localizable.strings")
            let strings = try #require(NSDictionary(contentsOf: url) as? [String: String])
            for (key, value) in Self.texts {
                #expect(strings[key] == (language == "sk" ? value.sk : value.en), "\(language) \(key)")
            }
        }
    }
}
