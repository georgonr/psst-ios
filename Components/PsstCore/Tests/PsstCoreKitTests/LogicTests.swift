// PSST (LORA-CORE): preset, battery, channels, Matrix events and their acceptance, routing, composer rules, scan list.
import Foundation
@testable import PsstCoreKit
import Testing

@Suite struct PresetAndBatteryTests {
    func info(freq: UInt32 = 869_618, bw: UInt32 = 62500, sf: UInt8 = 7, cr: UInt8 = 5) -> PsstCoreSelfInfo {
        PsstCoreSelfInfo(advertType: 1, txPowerDbm: 22, maxTxPowerDbm: 22, publicKey: RadioFrames.key(1), latitude: 0, longitude: 0,
                         frequencyKHz: freq, bandwidthHz: bw, spreadingFactor: sf, codingRate: cr, name: "x")
    }

    @Test func presetMatchesWithFloatTolerance() {
        #expect(PsstCorePreset.matches(info()))
        #expect(PsstCorePreset.matches(info(freq: 869_617)))
        #expect(PsstCorePreset.matches(info(freq: 869_619, bw: 62499)))
        #expect(!PsstCorePreset.matches(info(freq: 869_525)))
        #expect(!PsstCorePreset.matches(info(bw: 250_000)))
        #expect(!PsstCorePreset.matches(info(sf: 8)))
        #expect(!PsstCorePreset.matches(info(cr: 8)))
    }

    @Test func presetDescription() {
        #expect(PsstCorePreset.describe(frequencyKHz: 869_618, bandwidthHz: 62500, spreadingFactor: 7, codingRate: 5)
            == "869.618 MHz · BW 62.5 kHz · SF 7 · CR 5")
        #expect(PsstCorePreset.describe(frequencyKHz: 869_525, bandwidthHz: 250_000, spreadingFactor: 11, codingRate: 5, decimalSeparator: ",")
            == "869,525 MHz · BW 250 kHz · SF 11 · CR 5")
    }

    @Test func batteryIsLinearBetween3_3And4_2Volts() {
        #expect(PsstCoreBattery.percent(millivolts: 3300) == 0)
        #expect(PsstCoreBattery.percent(millivolts: 4200) == 100)
        #expect(PsstCoreBattery.percent(millivolts: 3750) == 50)
        #expect(PsstCoreBattery.percent(millivolts: 3000) == 0)
        #expect(PsstCoreBattery.percent(millivolts: 4400) == 100)
        #expect(PsstCoreBattery.percent(millivolts: 0) == nil)
        #expect(PsstCoreDisplay.battery(millivolts: 4011) == "79 % · 4011 mV")
    }
}

@Suite struct ChannelTests {
    @Test func hashtagKeyIsTheFirst16BytesOfSHA256() {
        #expect(PsstCoreHex.encode(PsstCoreChannels.hashtagSecret("#test")) == "9cd8fcf22a47333b591d96a2b848b73f")
    }

    @Test func hashtagNameIsLowercaseWithHash() {
        #expect(PsstCoreChannels.hashtagName("Test") == "#test")
        #expect(PsstCoreChannels.hashtagName("  #Bratislava ") == "#bratislava")
        #expect(PsstCoreChannels.hashtagName("#") == nil)
        #expect(PsstCoreChannels.hashtagName("two words") == nil)
    }

    @Test func publicKey() {
        #expect(PsstCoreChannels.publicSecretHex == "8b3387e9c5cdea6ac9e5edbaa115cd72")
        #expect(PsstCoreChannels.publicSecret.count == 16)
    }

    @Test func kinds() {
        #expect(PsstCoreChannels.kind(name: "Public", secret: PsstCoreChannels.publicSecret) == .public)
        #expect(PsstCoreChannels.kind(name: "#test", secret: PsstCoreChannels.hashtagSecret("#test")) == .hashtag)
        #expect(PsstCoreChannels.kind(name: "#test", secret: Data(repeating: 7, count: 16)) == .private)
        #expect(PsstCoreChannels.kind(name: "Rodina", secret: Data(repeating: 7, count: 16)) == .private)
    }

    @Test func slotChoiceReusesTheSecretElseTakesTheFirstFreeSlot() {
        let secret = Data(repeating: 9, count: 16)
        let slots = [
            PsstCoreChannelSlot(index: 0, name: "Public", secret: PsstCoreChannels.publicSecret),
            PsstCoreChannelSlot(index: 1, name: "", secret: Data(count: 16)),
            PsstCoreChannelSlot(index: 2, name: "Rodina", secret: secret),
            PsstCoreChannelSlot(index: 3, name: "", secret: Data(count: 16))
        ]
        #expect(PsstCoreChannels.slot(for: secret, in: slots)! == (2, true))
        #expect(PsstCoreChannels.slot(for: Data(repeating: 1, count: 16), in: slots)! == (1, false))
        let full = slots.map { PsstCoreChannelSlot(index: $0.index, name: "x\($0.index)", secret: Data(repeating: UInt8($0.index + 20), count: 16)) }
        #expect(PsstCoreChannels.slot(for: Data(repeating: 1, count: 16), in: full) == nil)
        // A slot with a name but a zero secret is not free.
        #expect(PsstCoreChannels.slot(for: secret, in: [PsstCoreChannelSlot(index: 0, name: "x", secret: Data(count: 16))]) == nil)
    }

    @Test func randomSecretAndPrivateName() throws {
        let one = try #require(PsstCoreChannels.randomSecret())
        let two = try #require(PsstCoreChannels.randomSecret())
        #expect(one.count == 16)
        #expect(one != two)
        #expect(PsstCoreChannels.privateName(roomName: "Turistický oddiel Malá Fatra 2026") == "Turistický oddiel Malá Fatra ") // spec: plain truncation to 31 bytes
        #expect(PsstCoreChannels.privateName(roomName: "Chata pod Chopkom 2026 – zimáá") == "Chata pod Chopkom 2026 – zim")
        #expect(PsstCoreChannels.privateName(roomName: "Turistický oddiel Malá Fatra 2026").utf8.count <= 31)
    }
}

@Suite struct MatrixEventTests {
    let key = String(repeating: "ab", count: 32)
    let me = "@me:psst.pro"
    let jana = "@jana:psst.pro"

    func context(sender: String, encrypted: Bool = true, ts: UInt64 = 1000, room: String = "!dm:psst.pro") -> PsstCoreEventContext {
        PsstCoreEventContext(roomID: room, isRoomEncrypted: encrypted, senderID: sender, ownUserID: me, timestamp: ts)
    }

    @Test func cardContentIsTheSpecFormat() throws {
        let card = PsstCoreCard(publicKeyHex: key, name: "Jana T-LoRa", userID: jana)
        let json = PsstCoreJSON.string(card.content)
        #expect(json == #"{"body":"📡 psst LoRa (psstCore)","eu.macet.psst.meshcore_card":{"name":"Jana T-LoRa","pubkey":"\#(key)","user_id":"@jana:psst.pro","v":1},"msgtype":"m.notice"}"#)
        #expect(PsstCoreCard.parse(content: try #require(PsstCoreJSON.object(json))) == card)
    }

    @Test func channelContentIsTheSpecFormat() throws {
        let share = PsstCoreChannelShare(name: "Rodina", secretHex: "00112233445566778899aabbccddeeff")
        let json = PsstCoreJSON.string(share.content)
        #expect(json == #"{"body":"📡 psst LoRa kanál / channel: Rodina","eu.macet.psst.meshcore_channel":{"name":"Rodina","secret":"00112233445566778899aabbccddeeff","v":1},"msgtype":"m.notice"}"#)
        #expect(PsstCoreChannelShare.parse(content: try #require(PsstCoreJSON.object(json))) == share)
    }

    @Test func malformedCardsAreRejected() {
        func content(_ card: [String: Any]) -> [String: Any] { ["msgtype": "m.notice", "body": "x", PsstCoreCard.key: card] }
        #expect(PsstCoreCard.parse(content: content(["v": 1, "pubkey": String(key.prefix(62)), "name": "x", "user_id": jana])) == nil)
        #expect(PsstCoreCard.parse(content: content(["v": 1, "pubkey": key.uppercased(), "name": "x", "user_id": jana])) == nil)
        #expect(PsstCoreCard.parse(content: content(["v": 1, "pubkey": String(repeating: "zz", count: 32), "user_id": jana])) == nil)
        #expect(PsstCoreCard.parse(content: content(["v": 1, "pubkey": key, "name": "x"])) == nil)
        #expect(PsstCoreChannelShare.parse(content: [PsstCoreChannelShare.key: ["name": "x", "secret": "00"]]) == nil)
        // The old Meshtastic card is not a psstCore event.
        #expect(PsstCoreTimelineEvent.parse(content: ["msgtype": "m.text", "body": "psstlab1:abc", "eu.macet.psst.lab.lora_card": "psstlab1:abc"]) == nil)
    }

    @Test func timelineDetection() throws {
        #expect(PsstCoreTimelineEvent.mayBePsstCore(body: PsstCoreCard.body))
        #expect(PsstCoreTimelineEvent.mayBePsstCore(body: PsstCoreChannelShare.bodyPrefix + "x"))
        #expect(!PsstCoreTimelineEvent.mayBePsstCore(body: "Ahoj"))
        let card = PsstCoreCard(publicKeyHex: key, name: "J", userID: jana)
        let event = PsstCoreJSON.string(["type": "m.room.message", "sender": jana, "origin_server_ts": 5, "content": card.content])
        #expect(PsstCoreTimelineEvent.parse(eventJSON: event) == .card(card))
    }

    @Test func cardAcceptanceRules() {
        let card = PsstCoreCard(publicKeyHex: key, name: "J", userID: jana)
        #expect(PsstCoreAcceptance.acceptsCard(card, context: context(sender: jana), existing: nil))
        #expect(!PsstCoreAcceptance.acceptsCard(card, context: context(sender: jana, encrypted: false), existing: nil))
        #expect(!PsstCoreAcceptance.acceptsCard(card, context: context(sender: "@eve:psst.pro"), existing: nil))
        let mine = PsstCoreCard(publicKeyHex: key, name: "J", userID: me)
        #expect(!PsstCoreAcceptance.acceptsCard(mine, context: context(sender: me), existing: nil))
        let existing = PsstCoreLinkedContact(userID: jana, publicKeyHex: key, name: "J", roomID: "!dm", cardTimestamp: 2000)
        #expect(!PsstCoreAcceptance.acceptsCard(card, context: context(sender: jana, ts: 1500), existing: existing))
        #expect(!PsstCoreAcceptance.acceptsCard(card, context: context(sender: jana, ts: 2000), existing: existing))
        #expect(PsstCoreAcceptance.acceptsCard(card, context: context(sender: jana, ts: 2500), existing: existing))
    }

    @Test func channelAcceptanceRules() {
        let share = PsstCoreChannelShare(name: "Rodina", secretHex: "00112233445566778899aabbccddeeff")
        #expect(PsstCoreAcceptance.acceptsChannel(share, context: context(sender: jana), existing: nil))
        #expect(!PsstCoreAcceptance.acceptsChannel(share, context: context(sender: jana, encrypted: false), existing: nil))
        #expect(!PsstCoreAcceptance.acceptsChannel(share, context: context(sender: me), existing: nil))
        let older = PsstCoreChannelLink(roomID: "!r", name: "Old", secretHex: "ffeeddccbbaa99887766554433221100", timestamp: 500, isCreatedByMe: false)
        #expect(PsstCoreAcceptance.acceptsChannel(share, context: context(sender: jana, ts: 1000), existing: older))
        let newer = PsstCoreChannelLink(roomID: "!r", name: "New", secretHex: "ffeeddccbbaa99887766554433221100", timestamp: 5000, isCreatedByMe: false)
        #expect(!PsstCoreAcceptance.acceptsChannel(share, context: context(sender: jana, ts: 1000), existing: newer))
    }
}

@Suite struct RoutingTests {
    let keyA = RadioFrames.key(0x10)
    let keyB = RadioFrames.key(0x80)

    var state: PsstCoreAccountState {
        var state = PsstCoreAccountState()
        state.contacts["@jana:psst.pro"] = PsstCoreLinkedContact(userID: "@jana:psst.pro", publicKeyHex: PsstCoreHex.encode(keyA),
                                                                 name: "Jana T-LoRa", roomID: "!dm-jana", cardTimestamp: 1)
        state.channelLinks["!rodina"] = PsstCoreChannelLink(roomID: "!rodina", name: "Rodina", secretHex: String(repeating: "11", count: 16),
                                                            timestamp: 1, isCreatedByMe: true)
        return state
    }

    @Test func channelTextSplit() {
        #expect(PsstCoreRouting.splitChannelText("Jano: ahoj: ako?") == ("Jano", "ahoj: ako?"))
        #expect(PsstCoreRouting.splitChannelText("bez mena") == (nil, "bez mena"))
        #expect(PsstCoreRouting.splitChannelText(": x") == (nil, ": x"))
    }

    @Test func directMessagesRouteByPubkeyPrefix() {
        let toJana = PsstCoreRouting.destination(directFrom: keyA.prefix(6), state: state, radioContacts: [])
        #expect(toJana == PsstCoreDestination(conversation: .room("!dm-jana"), senderName: "Jana T-LoRa", senderUserID: "@jana:psst.pro"))
        let stranger = PsstCoreRouting.destination(directFrom: keyB.prefix(6), state: state,
                                                   radioContacts: [PsstCoreContact(publicKey: keyB, name: "Hiker", lastAdvert: 0)])
        #expect(stranger == PsstCoreDestination(conversation: .contact(prefixHex: PsstCoreHex.encode(keyB.prefix(6))), senderName: "Hiker",
                                                senderUserID: nil))
    }

    @Test func channelMessagesRouteBySlotSecret() {
        let slots = [PsstCoreChannelSlot(index: 0, name: "Public", secret: PsstCoreChannels.publicSecret),
                     PsstCoreChannelSlot(index: 1, name: "Rodina", secret: Data(repeating: 0x11, count: 16))]
        let linked = PsstCoreRouting.destination(channelIndex: 1, text: "Jana T-LoRa: večera", slots: slots, state: state)
        #expect(linked.destination == PsstCoreDestination(conversation: .room("!rodina"), senderName: "Jana T-LoRa", senderUserID: "@jana:psst.pro"))
        #expect(linked.text == "večera")
        let publicMessage = PsstCoreRouting.destination(channelIndex: 0, text: "Hiker: hello", slots: slots, state: state)
        #expect(publicMessage.destination.conversation == .channel(secretHex: PsstCoreChannels.publicSecretHex))
        #expect(publicMessage.destination.senderUserID == nil)
    }

    @Test func roomLinkAndLimits() {
        let slots = [PsstCoreChannelSlot(index: 4, name: "Rodina", secret: Data(repeating: 0x11, count: 16))]
        #expect(PsstCoreRouting.link(roomID: "!dm-jana", state: state, slots: slots) == .direct(state.contacts["@jana:psst.pro"]!))
        #expect(PsstCoreRouting.link(roomID: "!rodina", state: state, slots: slots) == .channel(state.channelLinks["!rodina"]!, slotIndex: 4))
        #expect(PsstCoreRouting.link(roomID: "!rodina", state: state, slots: []) == .channel(state.channelLinks["!rodina"]!, slotIndex: nil))
        #expect(PsstCoreRouting.link(roomID: "!other", state: state, slots: slots) == nil)
        #expect(PsstCoreRouting.maxChannelTextBytes(ownName: "Jano") == 154)
        #expect(PsstCoreRouting.tooLongMessage(text: String(repeating: "a", count: 160), maxBytes: 160) == nil)
        #expect(PsstCoreRouting.tooLongMessage(text: String(repeating: "č", count: 81), maxBytes: 160)
            == PsstCoreL10n.tr("too_long", 162, 160))
    }

    @Test func composerRules() {
        let link = PsstCoreRoomLink.direct(state.contacts["@jana:psst.pro"]!)
        func decide(_ text: String = "Ahoj", link: PsstCoreRoomLink? = link, only: Bool = false, online: Bool = true, ready: Bool = true) -> PsstCoreSendDecision {
            PsstCoreComposerRules.decision(text: text, link: link, isLoRaOnly: only, isOnline: online, isRadioReady: ready, ownName: "Jano")
        }
        #expect(decide() == .matrix)
        #expect(decide(online: false) == .lora)
        #expect(decide(online: false, ready: false) == .matrix)
        #expect(decide(link: nil, online: false) == .matrix)
        #expect(decide(only: true) == .lora)
        #expect(decide(only: true, ready: false) == .unavailable(PsstCoreL10n.tr("lora_unavailable")))
        #expect(decide(String(repeating: "x", count: 161), only: true) == .tooLong(PsstCoreL10n.tr("too_long", 161, 160)))
        let unplaced = PsstCoreRoomLink.channel(state.channelLinks["!rodina"]!, slotIndex: nil)
        #expect(decide(link: unplaced, only: true) == .unavailable(PsstCoreL10n.tr("lora_unavailable")))
        let placed = PsstCoreRoomLink.channel(state.channelLinks["!rodina"]!, slotIndex: 1)
        #expect(decide(String(repeating: "x", count: 155), link: placed, online: false) == .tooLong(PsstCoreL10n.tr("too_long", 155, 154)))
    }

    @Test func scanListShowsPsstCoreFirstWithoutPrefix() {
        let devices = [PsstCoreDiscoveredDevice(id: UUID(), advertisedName: "MeshCore-Fero", rssi: -50),
                       PsstCoreDiscoveredDevice(id: UUID(), advertisedName: "Fitbit", rssi: -40),
                       PsstCoreDiscoveredDevice(id: UUID(), advertisedName: "psstCore-SK Geo Blue", rssi: -70)]
        let visible = PsstCoreScanList.visible(devices)
        #expect(visible.map(\.displayName) == ["SK Geo Blue", "Fero"])
    }
}
