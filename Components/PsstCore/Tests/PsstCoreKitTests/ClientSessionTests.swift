// PSST (LORA-CORE): the client's request queue and handshake, and the session (cards, channels, messages, delivery,
// reconnect, migration, logout) against a fake radio.
import Foundation
@testable import PsstCoreKit
import Testing

@MainActor
struct RadioHarness {
    let transport = FakeTransport()
    let scheduler = ManualScheduler()
    let defaults: UserDefaults
    let root: URL
    let session: PsstCoreSession
    let radioKey = RadioFrames.key(0x40)

    init() {
        let name = "psstcore.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        session = PsstCoreSession(transport: transport, scheduler: scheduler, defaults: defaults, storeRoot: root,
                                  now: { Date(timeIntervalSince1970: 1_765_400_100) })
    }

    var client: PsstCoreClient { session.client }

    /// Plays the radio through the whole handshake (preset already set, given channel slots, given contacts).
    func handshake(selfInfo: Data? = nil, channels: [Data]? = nil, contacts: [Data] = [], maxChannels: UInt8 = 4) {
        transport.onLinkState?(.connected)
        expectLast(1); transport.reply(selfInfo ?? RadioFrames.selfInfo(key: radioKey))
        expectLast(22); transport.reply(RadioFrames.deviceInfo(maxChannels: maxChannels))
        if transport.lastCommand == 11 { transport.reply(RadioFrames.ok) }
        expectLast(6); transport.reply(RadioFrames.ok)
        expectLast(20); transport.reply(RadioFrames.battery(3900))
        expectLast(4)
        transport.reply(RadioFrames.contactsStart(UInt32(contacts.count)))
        for contact in contacts { transport.reply(contact) }
        transport.reply(RadioFrames.endOfContacts)
        let slots = channels ?? [RadioFrames.channelInfo(index: 0, name: "Public", secret: PsstCoreChannels.publicSecret)]
            + (1..<Int(maxChannels)).map { RadioFrames.channelInfo(index: UInt8($0), name: "", secret: Data(count: 16)) }
        for slot in slots {
            expectLast(31)
            transport.reply(slot)
        }
        if slots.count < Int(maxChannels) { expectLast(31); transport.reply(RadioFrames.err(2)) }
    }

    func expectLast(_ code: UInt8, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(transport.lastCommand == code, sourceLocation: sourceLocation)
    }

    /// Answers SYNC_NEXT_MESSAGE with the given frames, then NO_MORE_MESSAGES.
    func drain(_ frames: [Data]) {
        for frame in frames {
            expectLast(10)
            transport.reply(frame)
        }
        expectLast(10)
        transport.reply(RadioFrames.noMoreMessages)
    }
}

@MainActor
@Suite struct ClientTests {
    @Test func handshakeOrderAndReadyState() {
        let radio = RadioHarness()
        radio.handshake()
        #expect(radio.transport.sent.map { $0.first! } == [1, 22, 6, 20, 4, 31, 31, 31, 31, 10])
        #expect(radio.client.state == .ready)
        #expect(radio.client.selfInfo?.name == "Jano")
        #expect(radio.client.deviceInfo?.firmwareVersion == "v1.19.0-psstcore.1")
        #expect(radio.client.batteryMillivolts == 3900)
        #expect(radio.client.channels.count == 4)
        radio.drain([])
        #expect(radio.transport.sent.count == 10)
    }

    @Test func presetIsSetOnceWhenTheRadioDiffers() {
        let radio = RadioHarness()
        radio.handshake(selfInfo: RadioFrames.selfInfo(key: radio.radioKey, freq: 869_525, bw: 250_000, sf: 11, cr: 5))
        let setParams = radio.transport.sent.first { $0.first == 11 }
        let expectedParams: [UInt8] = RadioFrames.cat([11], RadioFrames.le32(869_618), RadioFrames.le32(62500), [7, 5])
        #expect(setParams.map([UInt8].init) == expectedParams)
        #expect(radio.client.selfInfo?.frequencyKHz == 869_618)
        #expect(radio.session.notice == PsstCoreL10n.tr("preset_set"))
        #expect(radio.transport.sent.filter { $0.first == 11 }.count == 1)
    }

    @Test func noPresetCommandWhenTheRadioMatches() {
        let radio = RadioHarness()
        radio.handshake()
        #expect(!radio.transport.sent.contains { $0.first == 11 })
        #expect(radio.session.notice == nil)
    }

    @Test func aMissingResponseTimesOutAfter5SecondsAndTheQueueGoesOn() {
        let radio = RadioHarness()
        radio.transport.onLinkState?(.connected)
        #expect(radio.transport.lastCommand == 1)
        radio.scheduler.advance(by: 4.9)
        #expect(radio.transport.sent.count == 1)
        radio.scheduler.advance(by: 0.2)
        #expect(radio.transport.lastCommand == 22) // APP_START timed out, DEVICE_QUERY is next
        #expect(radio.client.selfInfo == nil)
    }

    @Test func oneRequestInFlight() {
        let radio = RadioHarness()
        radio.handshake()
        radio.drain([])
        let before = radio.transport.sent.count
        radio.client.refreshBattery()
        radio.client.refreshBattery()
        #expect(radio.transport.sent.count == before + 1)
        radio.transport.reply(RadioFrames.battery(4100))
        #expect(radio.transport.sent.count == before + 2)
    }

    @Test func messageWaitingDrainsTheQueue() {
        let radio = RadioHarness()
        radio.handshake()
        radio.drain([])
        radio.transport.reply(RadioFrames.messageWaiting)
        #expect(radio.transport.lastCommand == 10)
    }

    @Test func linkDownFailsPendingRequests() {
        let radio = RadioHarness()
        radio.handshake()
        radio.drain([])
        var result: Result<PsstCoreSentInfo, PsstCoreClientError>?
        radio.client.sendText("x", to: RadioFrames.key(1), timestamp: 1) { result = $0 }
        radio.transport.onLinkState?(.disconnected)
        #expect(result == .failure(.disconnected))
        #expect(radio.client.state == .disconnected)
    }
}

@MainActor
@Suite struct SessionTests {
    let jana = "@jana:psst.pro"
    let me = "@me:psst.pro"
    let janaKey = RadioFrames.key(0x10)

    func ready(_ radio: RadioHarness, bridge: FakeBridge, contacts: [Data] = []) {
        radio.session.configure(bridge: bridge)
        radio.handshake(contacts: contacts)
        radio.drain([])
    }

    func acceptJanasCard(_ radio: RadioHarness, ts: UInt64 = 1000) {
        let card = PsstCoreCard(publicKeyHex: PsstCoreHex.encode(janaKey), name: "Jana T-LoRa", userID: jana)
        radio.session.handle(.card(card), context: PsstCoreEventContext(roomID: "!dm-jana", isRoomEncrypted: true, senderID: jana,
                                                                         ownUserID: me, timestamp: ts))
    }

    @Test func acceptedCardAddsTheContactToTheRadio() {
        let radio = RadioHarness()
        ready(radio, bridge: FakeBridge(userID: me))
        acceptJanasCard(radio)
        #expect(radio.session.state.contacts[jana]?.roomID == "!dm-jana")
        let add = radio.transport.sent.last!
        #expect(add.first == 9)
        #expect(Data(add[1..<33]) == janaKey)
        #expect(Array(add[33..<36]) == [1, 0, 0xFF])
        radio.transport.reply(RadioFrames.ok)
        #expect(radio.client.contacts.contains { $0.publicKey == janaKey })
    }

    @Test func knownPsstContactsMissingOnTheRadioAreAddedOnConnect() {
        let radio = RadioHarness()
        radio.session.configure(bridge: FakeBridge(userID: me))
        acceptJanasCard(radio) // radio not connected: stored only
        #expect(radio.transport.sent.isEmpty)
        radio.handshake()
        #expect(radio.transport.sent.contains { $0.first == 9 })
    }

    @Test func noReAddWhenTheRadioAlreadyHasTheContact() {
        let radio = RadioHarness()
        radio.session.configure(bridge: FakeBridge(userID: me))
        acceptJanasCard(radio)
        radio.handshake(contacts: [RadioFrames.contact(key: janaKey, name: "Jana T-LoRa", pathLength: 1)])
        #expect(!radio.transport.sent.contains { $0.first == 9 })
    }

    @Test func cardsAreSentOncePerPubkeyIntoEncryptedDMs() async {
        let radio = RadioHarness()
        let bridge = FakeBridge(userID: me)
        bridge.rooms = [PsstCoreRoomInfo(roomID: "!dm-jana", name: "Jana", isEncrypted: true, isOneToOneDM: true),
                        PsstCoreRoomInfo(roomID: "!dm-plain", name: "Plain", isEncrypted: false, isOneToOneDM: true),
                        PsstCoreRoomInfo(roomID: "!group", name: "Group", isEncrypted: true, isOneToOneDM: false)]
        ready(radio, bridge: bridge)
        await radio.session.sendCardsIfNeeded()
        #expect(bridge.sentMessages.map(\.roomID) == ["!dm-jana"])
        let card = PsstCoreCard.parse(content: bridge.sentMessages[0].content)
        #expect(card == PsstCoreCard(publicKeyHex: PsstCoreHex.encode(radio.radioKey), name: "Jano", userID: me))
        #expect(bridge.sentMessages[0].content["msgtype"] as? String == "m.notice")
        await radio.session.sendCardsIfNeeded()
        await radio.session.roomOpened(roomID: "!dm-jana")
        #expect(bridge.sentMessages.count == 1)
    }

    @Test func receivedDirectMessageGoesToTheDMOfTheCard() throws {
        let radio = RadioHarness()
        ready(radio, bridge: FakeBridge(userID: me))
        acceptJanasCard(radio)
        radio.transport.reply(RadioFrames.ok)
        var notified: String?
        radio.session.onIncomingMessage = { _, title in notified = title }
        radio.transport.reply(RadioFrames.messageWaiting)
        radio.drain([RadioFrames.contactMessageV3(prefix: janaKey.prefix(6), text: "Som na chate", timestamp: 1_765_400_000)])
        let message = try #require(radio.session.messages(roomID: "!dm-jana").last)
        #expect(message.text == "Som na chate")
        #expect(message.senderUserID == jana)
        #expect(message.snr == 6.5)
        #expect(message.date == Date(timeIntervalSince1970: 1_765_400_000))
        #expect(notified == "📡 LoRa: Jana T-LoRa")
    }

    @Test func unknownSenderGoesToOtherMessages() {
        let radio = RadioHarness()
        ready(radio, bridge: FakeBridge(userID: me))
        radio.transport.reply(RadioFrames.messageWaiting)
        radio.drain([RadioFrames.contactMessageV3(prefix: RadioFrames.key(0x99).prefix(6), text: "hello")])
        #expect(radio.session.state.messages.last?.conversation == .contact(prefixHex: PsstCoreHex.encode(RadioFrames.key(0x99).prefix(6))))
    }

    @Test func directSendDeliveredByAck() throws {
        let radio = RadioHarness()
        ready(radio, bridge: FakeBridge(userID: me))
        acceptJanasCard(radio)
        radio.transport.reply(RadioFrames.ok)
        #expect(radio.session.send(text: "Ahoj", roomID: "!dm-jana"))
        let frame = radio.transport.sent.last!
        #expect(frame.first == 2)
        #expect(Data(frame[7..<13]) == janaKey.prefix(6))
        #expect(radio.session.messages(roomID: "!dm-jana").last?.status == .sending)
        radio.transport.reply(RadioFrames.sent(ack: 77))
        #expect(radio.session.messages(roomID: "!dm-jana").last?.status == .sent)
        radio.transport.reply(RadioFrames.confirmed(ack: 77))
        #expect(radio.session.messages(roomID: "!dm-jana").last?.status == .delivered)
        radio.scheduler.advance(by: 60)
        #expect(radio.session.messages(roomID: "!dm-jana").last?.status == .delivered)
    }

    @Test func directSendWithoutAckIsNotDeliveredAndCanBeResent() throws {
        let radio = RadioHarness()
        ready(radio, bridge: FakeBridge(userID: me))
        acceptJanasCard(radio)
        radio.transport.reply(RadioFrames.ok)
        radio.session.send(text: "Ahoj", roomID: "!dm-jana")
        radio.transport.reply(RadioFrames.sent(ack: 5, timeout: 12000))
        radio.scheduler.advance(by: 11.9)
        #expect(radio.session.messages(roomID: "!dm-jana").last?.status == .sent)
        radio.scheduler.advance(by: 0.2)
        let failed = try #require(radio.session.messages(roomID: "!dm-jana").last)
        #expect(failed.status == .failed)
        radio.session.resendFailed(roomID: "!dm-jana")
        let resend = radio.transport.sent.last!
        #expect(resend.first == 2)
        #expect(resend[2] == 1) // attempt 1
        #expect(Data(resend[3..<7]) == Data(RadioFrames.le32(failed.radioTimestamp)))
    }

    @Test func createPrivateChannelUsesAFreeSlotLinksAndShares() async throws {
        let radio = RadioHarness()
        let bridge = FakeBridge(userID: me)
        bridge.rooms = [PsstCoreRoomInfo(roomID: "!rodina", name: "Rodina", isEncrypted: true, isOneToOneDM: false)]
        ready(radio, bridge: bridge)
        let task = Task { await radio.session.createPrivateChannel(roomID: "!rodina", roomName: "Rodina") }
        while !radio.transport.sent.contains(where: { $0.first == 32 }) { await Task.yield() }
        let set = radio.transport.sent.last!
        #expect(set[1] == 1) // slot 0 is Public, 1 is the first free one
        radio.transport.reply(RadioFrames.ok)
        #expect(await task.value)
        let link = try #require(radio.session.state.channelLinks["!rodina"])
        #expect(Data(set[34..<50]) == link.secret)
        #expect(bridge.sentMessages.last?.roomID == "!rodina")
        #expect(PsstCoreChannelShare.parse(content: bridge.sentMessages.last!.content)?.secretHex == link.secretHex)
        #expect(radio.session.link(roomID: "!rodina") == .channel(link, slotIndex: 1))
    }

    @Test func receivedChannelShareIsPlacedOnTheRadio() {
        let radio = RadioHarness()
        ready(radio, bridge: FakeBridge(userID: me))
        let share = PsstCoreChannelShare(name: "Rodina", secretHex: String(repeating: "22", count: 16))
        radio.session.handle(.channel(share), context: PsstCoreEventContext(roomID: "!rodina", isRoomEncrypted: true, senderID: jana,
                                                                             ownUserID: me, timestamp: 10))
        #expect(radio.transport.sent.last?.first == 32)
        radio.transport.reply(RadioFrames.ok)
        radio.transport.reply(RadioFrames.messageWaiting)
        radio.drain([RadioFrames.channelMessageV3(index: 1, text: "Jana: večera o 7")])
        let message = radio.session.messages(roomID: "!rodina").last
        #expect(message?.text == "večera o 7")
        #expect(message?.senderName == "Jana")
    }

    @Test func noFreeSlotShowsTheInfo() {
        let radio = RadioHarness()
        radio.session.configure(bridge: FakeBridge(userID: me))
        let full = (0..<4).map { RadioFrames.channelInfo(index: UInt8($0), name: "c\($0)", secret: Data(repeating: UInt8($0 + 1), count: 16)) }
        radio.handshake(channels: full)
        let share = PsstCoreChannelShare(name: "Rodina", secretHex: String(repeating: "22", count: 16))
        radio.session.handle(.channel(share), context: PsstCoreEventContext(roomID: "!rodina", isRoomEncrypted: true, senderID: jana,
                                                                             ownUserID: me, timestamp: 10))
        #expect(radio.session.notice == PsstCoreL10n.tr("no_slot"))
    }

    @Test func eventsOfAnotherAccountAreIgnored() {
        let radio = RadioHarness()
        radio.session.configure(bridge: FakeBridge(userID: me))
        let card = PsstCoreCard(publicKeyHex: PsstCoreHex.encode(janaKey), name: "J", userID: jana)
        radio.session.handle(.card(card), context: PsstCoreEventContext(roomID: "!dm", isRoomEncrypted: true, senderID: jana,
                                                                         ownUserID: "@other:psst.pro", timestamp: 1))
        #expect(radio.session.state.contacts.isEmpty)
    }

    @Test func loraOnlyAndOfflineOffer() {
        let radio = RadioHarness()
        ready(radio, bridge: FakeBridge(userID: me))
        acceptJanasCard(radio)
        radio.transport.reply(RadioFrames.ok)
        #expect(radio.session.sendDecision(text: "x", roomID: "!dm-jana") == .matrix)
        #expect(!radio.session.showsOfflineOffer(roomID: "!dm-jana"))
        radio.session.setOnline(false)
        #expect(radio.session.showsOfflineOffer(roomID: "!dm-jana"))
        #expect(radio.session.sendDecision(text: "x", roomID: "!dm-jana") == .lora)
        #expect(radio.session.sendDecision(text: "x", roomID: "!no-link") == .matrix)
        radio.session.setOnline(true)
        radio.session.setLoRaOnly(true, roomID: "!dm-jana")
        #expect(radio.session.sendDecision(text: "x", roomID: "!dm-jana") == .lora)
        #expect(!radio.session.showsOfflineOffer(roomID: "!dm-jana"))
    }

    @Test func stateIsPersistedPerAccountAndDeletedOnLogout() {
        let radio = RadioHarness()
        radio.session.configure(bridge: FakeBridge(userID: me))
        acceptJanasCard(radio)
        radio.session.setLoRaOnly(true, roomID: "!dm-jana")
        let directory = PsstCoreStore.accountDirectory(userID: me, base: radio.root)
        #expect(PsstCoreStore(directory: directory).load().loraOnlyRooms == ["!dm-jana"])
        radio.session.configure(bridge: FakeBridge(userID: "@other:psst.pro"))
        #expect(radio.session.state.contacts.isEmpty)
        radio.session.configure(bridge: FakeBridge(userID: me))
        #expect(radio.session.state.contacts[jana] != nil)
        radio.session.accountRemoved(userID: me)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(radio.session.state == PsstCoreAccountState())
    }

    @Test func unfinishedMessagesFailAfterRestart() {
        var state = PsstCoreAccountState()
        state.append(PsstCoreMessage(conversation: .room("!r"), isOutgoing: true, senderName: "J", senderUserID: me, text: "a",
                                     date: .now, status: .sending))
        state.append(PsstCoreMessage(conversation: .room("!r"), isOutgoing: true, senderName: "J", senderUserID: me, text: "b",
                                     date: .now, status: .sent, expectedAck: 3))
        state.append(PsstCoreMessage(conversation: .room("!r"), isOutgoing: true, senderName: "J", senderUserID: me, text: "c",
                                     date: .now, status: .sent))
        let radio = RadioHarness()
        PsstCoreStore(directory: PsstCoreStore.accountDirectory(userID: me, base: radio.root)).save(state)
        radio.session.configure(bridge: FakeBridge(userID: me))
        #expect(radio.session.messages(roomID: "!r").map(\.status) == [.failed, .failed, .sent])
    }

    @Test func reconnectBackoffAfterALostLink() {
        let radio = RadioHarness()
        radio.session.connect(PsstCoreDiscoveredDevice(id: UUID(), advertisedName: "psstCore-X", rssi: -50))
        #expect(radio.transport.connectCount == 1)
        #expect(radio.session.rememberedDeviceName == "X")
        radio.transport.onLinkState?(.disconnected)
        radio.scheduler.advance(by: 1.9)
        #expect(radio.transport.connectCount == 1)
        radio.scheduler.advance(by: 0.2)
        #expect(radio.transport.connectCount == 2)
        radio.transport.onLinkState?(.disconnected)
        radio.scheduler.advance(by: 4.1)
        #expect(radio.transport.connectCount == 3)
        for _ in 0..<6 {
            radio.transport.onLinkState?(.disconnected)
            radio.scheduler.advance(by: 30)
        }
        #expect(radio.transport.connectCount == 9) // capped at 30 s
        radio.session.disconnect()
        radio.scheduler.advance(by: 100)
        #expect(radio.transport.connectCount == 9)
    }

    @Test func forgetClearsTheRememberedDevice() {
        let radio = RadioHarness()
        radio.session.connect(PsstCoreDiscoveredDevice(id: UUID(), advertisedName: "psstCore-X", rssi: -50))
        radio.session.forgetDevice()
        #expect(radio.session.rememberedDeviceID == nil)
        #expect(radio.transport.targetID == nil)
    }
}

@Suite struct MigrationTests {
    func setup(lastDeviceID: String?) throws -> (URL, UserDefaults) {
        let name = "psstcore.migration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let legacy = support.appendingPathComponent("psst-lab-lora", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        var state: [String: Any] = ["messages": [], "peers": [:]]
        if let lastDeviceID { state["lastDeviceID"] = lastDeviceID }
        try JSONSerialization.data(withJSONObject: state).write(to: legacy.appendingPathComponent("lora-state.json"))
        return (support, defaults)
    }

    @Test func aPairedMeshtasticRadioShowsTheNoticeOnceAndAllOldDataGoes() throws {
        let (support, defaults) = try setup(lastDeviceID: UUID().uuidString)
        var keyDeleted = false
        #expect(PsstCoreMigration.run(applicationSupport: support, defaults: defaults) { keyDeleted = true })
        #expect(keyDeleted)
        #expect(!FileManager.default.fileExists(atPath: support.appendingPathComponent("psst-lab-lora").path))
        defaults.set(false, forKey: PsstCoreMigration.pendingKey) // dismissed
        #expect(!PsstCoreMigration.run(applicationSupport: support, defaults: defaults) {})
    }

    @Test func noRadioNoNoticeButTheDataIsStillDeleted() throws {
        let (support, defaults) = try setup(lastDeviceID: nil)
        #expect(!PsstCoreMigration.run(applicationSupport: support, defaults: defaults) {})
        #expect(!FileManager.default.fileExists(atPath: support.appendingPathComponent("psst-lab-lora").path))
    }
}
