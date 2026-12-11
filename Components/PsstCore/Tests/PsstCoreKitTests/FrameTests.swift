// PSST (LORA-CORE): frame encode / decode, byte for byte against the layouts in MyMesh.cpp.
import Foundation
@testable import PsstCoreKit
import Testing

@Suite struct CommandEncodingTests {
    @Test func appStartIsCodeSevenReservedBytesAndTheAppName() {
        #expect([UInt8](PsstCoreCommands.appStart()) == [0x01, 0, 0, 0, 0, 0, 0, 0, 0x70, 0x73, 0x73, 0x74])
    }

    @Test func deviceQueryAsksForProtocolVersion3() {
        #expect([UInt8](PsstCoreCommands.deviceQuery()) == [0x16, 0x03])
    }

    @Test func setDeviceTimeIsLittleEndianEpoch() {
        #expect([UInt8](PsstCoreCommands.setDeviceTime(0x6939_5A80)) == [0x06, 0x80, 0x5A, 0x39, 0x69])
    }

    @Test func simpleRequests() {
        #expect([UInt8](PsstCoreCommands.getBatteryAndStorage()) == [20])
        #expect([UInt8](PsstCoreCommands.getContacts()) == [4])
        #expect([UInt8](PsstCoreCommands.getChannel(3)) == [31, 3])
        #expect([UInt8](PsstCoreCommands.syncNextMessage()) == [10])
    }

    @Test func setChannelIsFiftyBytesWithPaddedName() {
        let secret = Data((1...16).map { UInt8($0) })
        let frame = [UInt8](PsstCoreCommands.setChannel(index: 2, name: "Rodina", secret: secret))
        #expect(frame.count == 50)
        #expect(Array(frame[0..<2]) == [32, 2])
        #expect(Array(frame[2..<8]) == Array("Rodina".utf8))
        #expect(frame[8..<34].allSatisfy { $0 == 0 })
        #expect(Array(frame[34..<50]) == Array(secret))
    }

    @Test func clearingAChannelIsEmptyNameAndZeroSecret() {
        let frame = [UInt8](PsstCoreCommands.setChannel(index: 5, name: "", secret: Data(count: 16)))
        let expected = RadioFrames.cat([32, 5], [UInt8](repeating: 0, count: 48))
        #expect(frame == expected)
    }

    @Test func channelNameIsCutTo31BytesWithoutBreakingACharacter() {
        let name = String(repeating: "á", count: 20) // 40 bytes
        let frame = [UInt8](PsstCoreCommands.setChannel(index: 0, name: name, secret: Data(count: 16)))
        let nameField = Array(frame[2..<34])
        let used = nameField.prefix { $0 != 0 }
        #expect(used.count == 30)
        #expect(String(decoding: used, as: UTF8.self) == String(repeating: "á", count: 15))
        #expect(nameField[31] == 0)
    }

    @Test func setRadioParamsCarriesKHzAndHz() {
        let withoutRepeat = RadioFrames.cat([11], RadioFrames.le32(869_618), RadioFrames.le32(62500), [7, 5])
        #expect([UInt8](PsstCorePreset.command(keepingRepeat: nil)) == withoutRepeat)
        // A radio with client repeat on keeps it (the firmware turns it off when the byte is missing).
        let withRepeat = RadioFrames.cat([11], RadioFrames.le32(869_618), RadioFrames.le32(62500), [7, 5, 1])
        #expect([UInt8](PsstCorePreset.command(keepingRepeat: true)) == withRepeat)
        #expect([UInt8](PsstCorePreset.command(keepingRepeat: false)).count == 11)
    }

    @Test func addUpdateContactIsTheFullFixedLayout() {
        let key = RadioFrames.key(0x10)
        let frame = [UInt8](PsstCoreCommands.addUpdateContact(publicKey: key, name: "Jana", lastAdvert: 0x01020304))
        #expect(frame.count == 1 + 32 + 3 + 64 + 32 + 4 + 8)
        #expect(frame[0] == 9)
        #expect(Array(frame[1..<33]) == Array(key))
        #expect(Array(frame[33..<36]) == [1, 0, 0xFF]) // chat, flags 0, unknown path (flood)
        #expect(frame[36..<100].allSatisfy { $0 == 0 })
        #expect(Array(frame[100..<104]) == Array("Jana".utf8))
        #expect(frame[104..<132].allSatisfy { $0 == 0 })
        #expect(Array(frame[132..<136]) == [4, 3, 2, 1])
        #expect(frame[136..<144].allSatisfy { $0 == 0 })
    }

    @Test func sendTextMessage() {
        let key = RadioFrames.key(0xA0)
        let frame = [UInt8](PsstCoreCommands.sendTextMessage(text: "Ahoj", recipientPrefix: key, timestamp: 0x11223344, attempt: 1))
        let expected = RadioFrames.cat([2, 0, 1, 0x44, 0x33, 0x22, 0x11], Array(key.prefix(6)), Array("Ahoj".utf8))
        #expect(frame == expected)
    }

    @Test func sendChannelTextMessage() {
        let frame = [UInt8](PsstCoreCommands.sendChannelTextMessage(text: "Čau", channelIndex: 1, timestamp: 1))
        let expected = RadioFrames.cat([3, 0, 1, 1, 0, 0, 0], Array("Čau".utf8))
        #expect(frame == expected)
    }
}

@Suite struct FrameDecodingTests {
    @Test func selfInfo() throws {
        let key = RadioFrames.key(1)
        let frame = try #require(PsstCoreFrameDecoder.decode(RadioFrames.selfInfo(key: key, name: "SK Geo Blue", freq: 869_525, bw: 250_000, sf: 11, cr: 5)))
        guard case .selfInfo(let info) = frame else { Issue.record("not self info"); return }
        #expect(info.publicKey == key)
        #expect(info.publicKeyHex.count == 64)
        #expect(info.frequencyKHz == 869_525)
        #expect(info.bandwidthHz == 250_000)
        #expect(info.spreadingFactor == 11)
        #expect(info.codingRate == 5)
        #expect(info.name == "SK Geo Blue")
        #expect(info.txPowerDbm == 22)
    }

    @Test func deviceInfoSkipsThePIN() throws {
        let frame = try #require(PsstCoreFrameDecoder.decode(RadioFrames.deviceInfo(maxChannels: 40, repeat: 1)))
        guard case .deviceInfo(let info) = frame else { Issue.record("not device info"); return }
        #expect(info.firmwareVersionCode == 14)
        #expect(info.maxContacts == 100)
        #expect(info.maxChannels == 40)
        #expect(info.buildDate == "10 Dec 2026")
        #expect(info.manufacturer == "Heltec V2")
        #expect(info.firmwareVersion == "v1.19.0-psstcore.1")
        #expect(info.clientRepeat == true)
        #expect(!String(describing: info).contains("123456"))
    }

    @Test func contactAndNewAdvert() throws {
        let key = RadioFrames.key(7)
        let contact = RadioFrames.contact(key: key, name: "Peter", pathLength: 2, lastAdvert: 1_765_000_000)
        #expect(contact.count == 148)
        guard case .contact(let decoded) = try #require(PsstCoreFrameDecoder.decode(contact)) else { Issue.record("no contact"); return }
        #expect(decoded.publicKey == key)
        #expect(decoded.name == "Peter")
        #expect(decoded.hops == 2)
        #expect(decoded.lastAdvert == 1_765_000_000)
        guard case .pushNewAdvert(let pushed) = try #require(PsstCoreFrameDecoder.decode(RadioFrames.contact(code: 0x8A, key: key, name: "P"))) else {
            Issue.record("no advert"); return
        }
        #expect(pushed.hops == nil) // 0xFF = unknown route
    }

    @Test func hopsUseTheLowSixBitsOfThePathLength() {
        let contact = PsstCoreContact(publicKey: RadioFrames.key(1), outPathLength: 0x43, name: "x", lastAdvert: 0)
        #expect(contact.hops == 3)
    }

    @Test func sentAndConfirmed() throws {
        #expect(PsstCoreFrameDecoder.decode(RadioFrames.sent(ack: 0xDEADBEEF, timeout: 12000, flood: true))
            == .sent(PsstCoreSentInfo(isFlood: true, expectedAck: 0xDEADBEEF, suggestedTimeoutMs: 12000)))
        #expect(PsstCoreFrameDecoder.decode(RadioFrames.confirmed(ack: 0xDEADBEEF)) == .pushSendConfirmed(ack: 0xDEADBEEF, roundTripMs: 1200))
    }

    @Test func contactMessageV3() throws {
        let prefix = Data([1, 2, 3, 4, 5, 6])
        let frame = try #require(PsstCoreFrameDecoder.decode(RadioFrames.contactMessageV3(prefix: prefix, text: "Ahoj 👋", snrQuarter: 26)))
        guard case .contactMessage(let message) = frame else { Issue.record("no message"); return }
        #expect(message.senderPrefix == prefix)
        #expect(message.text == "Ahoj 👋")
        #expect(message.snr == 6.5)
        #expect(message.senderTimestamp == 1_765_400_000)
        #expect(message.textType == 0)
    }

    @Test func contactMessageV2AndSigned() throws {
        let prefix = Data([9, 8, 7, 6, 5, 4])
        var v2Bytes: [UInt8] = [7]
        v2Bytes += Array(prefix)
        v2Bytes += [0xFF, 0]
        v2Bytes += RadioFrames.le32(5)
        v2Bytes += Array("hi".utf8)
        let v2 = Data(v2Bytes)
        #expect(PsstCoreFrameDecoder.decode(v2) == .contactMessage(PsstCoreContactMessage(senderPrefix: prefix, pathLength: 0xFF, textType: 0,
                                                                                            senderTimestamp: 5, text: "hi", snr: nil)))
        var signedBytes: [UInt8] = [7]
        signedBytes += Array(prefix)
        signedBytes += [0xFF, 2]
        signedBytes += RadioFrames.le32(5)
        signedBytes += [0xAA, 0xBB, 0xCC, 0xDD]
        signedBytes += Array("hi".utf8)
        let decoded = PsstCoreFrameDecoder.decode(Data(signedBytes))
        guard case .contactMessage(let message) = try #require(decoded) else { Issue.record("no message"); return }
        #expect(message.text == "hi")
    }

    @Test func channelMessageV3() throws {
        guard case .channelMessage(let message) = try #require(PsstCoreFrameDecoder.decode(RadioFrames.channelMessageV3(index: 1, text: "Jano: ahoj"))) else {
            Issue.record("no message"); return
        }
        #expect(message.channelIndex == 1)
        #expect(message.text == "Jano: ahoj")
        #expect(message.snr == -2)
        #expect(message.pathLength == 2)
    }

    @Test func channelInfo() throws {
        let secret = PsstCoreChannels.publicSecret
        #expect(PsstCoreFrameDecoder.decode(RadioFrames.channelInfo(index: 0, name: "Public", secret: secret))
            == .channelInfo(PsstCoreChannelSlot(index: 0, name: "Public", secret: secret)))
        let empty = PsstCoreChannelSlot(index: 3, name: "", secret: Data(count: 16))
        #expect(empty.isEmpty)
    }

    @Test func batteryLogAndSimpleFrames() {
        #expect(PsstCoreFrameDecoder.decode(RadioFrames.battery(4012)) == .batteryAndStorage(millivolts: 4012, usedKB: 10, totalKB: 100))
        #expect(PsstCoreFrameDecoder.decode(Data([0x88, UInt8(bitPattern: -20), UInt8(bitPattern: -97), 0x11])) == .pushLogRxData(snr: -5, rssi: -97))
        #expect(PsstCoreFrameDecoder.decode(RadioFrames.ok) == .ok)
        #expect(PsstCoreFrameDecoder.decode(RadioFrames.err(2)) == .error(code: 2))
        #expect(PsstCoreFrameDecoder.decode(RadioFrames.noMoreMessages) == .noMoreMessages)
        #expect(PsstCoreFrameDecoder.decode(RadioFrames.messageWaiting) == .pushMessageWaiting)
        #expect(PsstCoreFrameDecoder.decode(RadioFrames.contactsStart(3)) == .contactsStart(count: 3))
        #expect(PsstCoreFrameDecoder.decode(Data()) == nil)
        #expect(PsstCoreFrameDecoder.decode(Data([5, 1])) == nil) // truncated self info
    }
}
