// PSST (R-2701-IOS A, B, D): the floor's two channels, the own unverified devices, the diagnostics, the recordings.
import Foundation
@testable import PsstPTT
import Testing

@Suite struct PTTFloorCopiesTests {
    static let me = "@me:psst.pro"
    static let jana = "@jana:psst.pro"
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func ms(_ date: Date) -> UInt64 { UInt64(date.timeIntervalSince1970 * 1000) }
    func input(_ user: String, _ event: PsstPTTFloorEvent, at date: Date) -> PsstPTTFloorInput {
        PsstPTTFloorInput(senderID: user, timestamp: ms(date), event: event)
    }

    @Test func bothCopiesInOrderCountOnce() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        #expect(floor.receive(input(Self.jana, .take(7), at: t0), now: t0) == [.playTone(.start)])
        #expect(floor.receive(input(Self.jana, .take(7), at: t0 + 0.2), now: t0 + 0.2).isEmpty)
        #expect(floor.receive(input(Self.jana, .release(7), at: t0 + 3), now: t0 + 3) == [.playTone(.end)])
        #expect(floor.receive(input(Self.jana, .release(7), at: t0 + 3.2), now: t0 + 3.2).isEmpty)
        #expect(floor.status == .idle)
    }

    @Test func aLateCopyOfAReleasedTakeIsIgnored() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        // plain take, plain release, then the slower encrypted take and release
        _ = floor.receive(input(Self.jana, .take(7), at: t0), now: t0)
        _ = floor.receive(input(Self.jana, .release(7), at: t0 + 2), now: t0 + 2)
        #expect(floor.receive(input(Self.jana, .take(7), at: t0 + 2.5), now: t0 + 2.5).isEmpty)
        #expect(floor.status == .idle)
        #expect(floor.receive(input(Self.jana, .release(7), at: t0 + 2.6), now: t0 + 2.6).isEmpty)
        // A release that overtook its own take (order across the two copies).
        _ = floor.receive(input(Self.jana, .release(8), at: t0 + 5), now: t0 + 5)
        #expect(floor.receive(input(Self.jana, .take(8), at: t0 + 4.9), now: t0 + 5.1).isEmpty)
        #expect(floor.status == .idle)
        // The next transmission is heard.
        #expect(floor.receive(input(Self.jana, .take(9), at: t0 + 10), now: t0 + 10) == [.playTone(.start)])
    }

    @Test func theReleasedMemoryExpires() {
        // web counts seqs from 1 in every session: an old release must not silence a new session's take for ever
        let floor = PsstPTTFloor(ownUserID: Self.me)
        _ = floor.receive(input(Self.jana, .take(1), at: t0), now: t0)
        _ = floor.receive(input(Self.jana, .release(1), at: t0 + 1), now: t0 + 1)
        let later = t0 + PsstPTTFloor.releasedMemory + 5
        #expect(floor.receive(input(Self.jana, .take(1), at: later), now: later) == [.playTone(.start)])
    }

    @Test func resetForgetsReleases() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        _ = floor.receive(input(Self.jana, .release(3), at: t0), now: t0)
        _ = floor.reset(now: t0)
        #expect(floor.receive(input(Self.jana, .take(3), at: t0 + 1), now: t0 + 1) == [.playTone(.start)])
    }

    @Test func theOwnTakeEchoFromEitherCopySetsTheServerTime() {
        let floor = PsstPTTFloor(ownUserID: Self.me, initialSeq: 10)
        _ = floor.press(now: t0)
        // jana's earlier take arrives after the own (plain) echo: the own device loses the conflict
        #expect(floor.receive(input(Self.me, .take(11), at: t0 + 0.3), now: t0 + 0.3).isEmpty)
        #expect(floor.receive(input(Self.me, .take(11), at: t0 + 0.6), now: t0 + 0.6).isEmpty) // encrypted copy
        let effects = floor.receive(input(Self.jana, .take(4), at: t0 + 0.1), now: t0 + 0.7)
        #expect(effects == [.setMicrophone(enabled: false), .playTone(.busy), .sendRelease(seq: 11), .transmissionDenied])
    }
}

@Suite struct PTTFloorDeliveryTests {
    static let me = "@me:psst.pro"
    let unsigned = #"one or more verified users have unsigned devices Encryption(SessionRecipientCollectionError(VerifiedUserHasUnsignedDevice({"@me:psst.pro": ["ABCDEFGH"]})))"#

    @Test func thePlainCopyCarriesTheTake() {
        let delivery = PsstPTTFloorDelivery(ownUserID: Self.me)
        #expect(delivery.record(.take(5), channel: .plain, errorText: nil) == [.wake(seq: 5)])
        #expect(delivery.record(.take(5), channel: .encrypted, errorText: unsigned) == [.ownUnsignedDevices(errorText: unsigned)])
        #expect(delivery.record(.release(5), channel: .plain, errorText: nil).isEmpty)
        #expect(delivery.record(.release(5), channel: .encrypted, errorText: unsigned) == [.ownUnsignedDevices(errorText: unsigned)])
        #expect(delivery.plainSent == 2 && delivery.encryptedFailed == 2)
    }

    @Test func eitherCopyIsEnoughAndWakesOnce() {
        let delivery = PsstPTTFloorDelivery(ownUserID: Self.me)
        #expect(delivery.record(.take(6), channel: .encrypted, errorText: nil) == [.wake(seq: 6)])
        #expect(delivery.record(.take(6), channel: .plain, errorText: "HTTP 401").isEmpty)
        #expect(delivery.record(.take(7), channel: .plain, errorText: nil) == [.wake(seq: 7)])
        #expect(delivery.record(.take(7), channel: .encrypted, errorText: nil).isEmpty)
    }

    @Test func onlyBothFailuresStopTheTransmission() {
        let delivery = PsstPTTFloorDelivery(ownUserID: Self.me)
        #expect(delivery.record(.take(8), channel: .plain, errorText: "HTTP 502").isEmpty)
        let effects = delivery.record(.take(8), channel: .encrypted, errorText: "timeout")
        #expect(effects == [.takeFailed(seq: 8, errorText: "HTTP 502 | timeout")])
        #expect(delivery.lastError?.hasPrefix("encrypted take: timeout") == true)
    }

    @Test func aFailedTakeShowsThePlainReason() {
        let delivery = PsstPTTFloorDelivery(ownUserID: Self.me)
        #expect(delivery.record(.take(9), channel: .encrypted, errorText: "VerifiedUserHasUnsignedDevice").first == .ownUnsignedDevices(errorText: "VerifiedUserHasUnsignedDevice"))
        guard case .takeFailed(_, let text) = delivery.record(.take(9), channel: .plain, errorText: "HTTP 502").last else {
            Issue.record("no takeFailed")
            return
        }
        #expect(text == "HTTP 502 | VerifiedUserHasUnsignedDevice")
        #expect(delivery.sendFailure(takeFailedText: text) == .other)
    }

    @Test func anotherMembersDeviceIsNoNotice() {
        let delivery = PsstPTTFloorDelivery(ownUserID: Self.me)
        let text = #"VerifiedUserHasUnsignedDevice({"@ana:psst.pro": ["XYZ"]})"#
        #expect(delivery.record(.release(1), channel: .encrypted, errorText: text).isEmpty)
    }

    @Test func theSendRequestIsAnUnencryptedPut() throws {
        let session = PsstPTTServerSession(homeserverURL: URL(string: "https://chat.psst.pro")!, accessToken: "t")
        let request = try #require(PsstPTTServerRequests.sendEvent(session, roomID: "!ptt:psst.pro", eventType: PsstPTTEventType.floor,
                                                                    transactionID: "psst-1", contentJSON: PsstPTTFloorEvent.take(3).json))
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.absoluteString == "https://chat.psst.pro/_matrix/client/v3/rooms/!ptt:psst.pro/send/eu.macet.psst.ptt_floor/psst-1")
        #expect(String(data: request.httpBody ?? Data(), encoding: .utf8) == #"{"action":"take","seq":3,"version":1}"#)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(PsstPTTServerRequests.retryAfter(data: Data(#"{"errcode":"M_LIMIT_EXCEEDED","retry_after_ms":800}"#.utf8), retryAfterHeader: nil) == 0.8)
        #expect(PsstPTTServerRequests.retryAfter(data: Data(), retryAfterHeader: "10") == 3)
        #expect(PsstPTTServerRequests.retryAfter(data: Data(), retryAfterHeader: nil) == 1)
    }
}

@Suite struct PTTOwnDevicesTests {
    static let me = "@me:psst.pro"

    let devicesJSON = #"""
    {"devices":[
      {"device_id":"PHONE","display_name":"iPhone","last_seen_ts":1800000000000,"last_seen_ip":"1.2.3.4"},
      {"device_id":"OLDWEB","display_name":"psst web (Firefox)","last_seen_ts":1700000000000},
      {"device_id":"NOKEYS","display_name":null},
      {"device_id":"ABCDEFGH","display_name":"Android","last_seen_ts":1790000000000}
    ]}
    """#

    let keysJSON = #"""
    {"device_keys":{"@me:psst.pro":{
      "PHONE":{"signatures":{"@me:psst.pro":{"ed25519:PHONE":"x","ed25519:SSK":"y"}}},
      "OLDWEB":{"signatures":{"@me:psst.pro":{"ed25519:OLDWEB":"x"}}},
      "ABCDEFGH":{"signatures":{"@me:psst.pro":{"ed25519:ABCDEFGH":"x"}}}
    }},
    "self_signing_keys":{"@me:psst.pro":{"user_id":"@me:psst.pro","usage":["self_signing"],"keys":{"ed25519:SSK":"SSK"}}}}
    """#

    @Test func parsesTheDeviceList() throws {
        let listed = try #require(PsstPTTOwnDevices.parseDevices(Data(devicesJSON.utf8)))
        #expect(listed.map(\.id) == ["PHONE", "ABCDEFGH", "OLDWEB", "NOKEYS"]) // most recently seen first
        #expect(listed[0].name == "iPhone")
        #expect(listed[0].lastSeen == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(listed[3].name == nil && listed[3].lastSeen == nil)
        #expect(PsstPTTOwnDevices.parseDevices(Data("{}".utf8)) == nil)
    }

    @Test func readsTheSelfSigningSignatures() throws {
        let keys = try #require(PsstPTTOwnDevices.parseKeys(Data(keysJSON.utf8), userID: Self.me))
        #expect(keys.signed == ["PHONE"])
        #expect(keys.withKeys == ["PHONE", "OLDWEB", "ABCDEFGH"])
        #expect(keys.hasSelfSigningKey)
        #expect(PsstPTTOwnDevices.keysQueryBody(userID: Self.me) == #"{"device_keys":{"@me:psst.pro":[]}}"#)
    }

    @Test func mergesAndNamesTheBlockingDevices() throws {
        let listed = try #require(PsstPTTOwnDevices.parseDevices(Data(devicesJSON.utf8)))
        let keys = PsstPTTOwnDevices.parseKeys(Data(keysJSON.utf8), userID: Self.me)
        let devices = PsstPTTOwnDevices.merge(listed: listed, keys: keys, errorDeviceIDs: [], currentDeviceID: "PHONE")
        #expect(devices.map(\.id) == ["ABCDEFGH", "OLDWEB", "NOKEYS", "PHONE"])
        #expect(devices.map(\.trust) == [.unverified, .unverified, .noEncryption, .verified])
        #expect(devices.last?.isCurrent == true)
        #expect(devices[2].displayName == "NOKEYS")
        let blocking = PsstPTTOwnDevices.blocking(devices, keys: keys, currentDeviceID: "PHONE", errorDeviceIDs: [])
        #expect(blocking.map(\.id) == ["ABCDEFGH", "OLDWEB"])
        // This device itself unsigned: the own identity isn't trusted here, nothing is blocked.
        #expect(PsstPTTOwnDevices.blocking(devices, keys: keys, currentDeviceID: "OLDWEB", errorDeviceIDs: []).isEmpty)
    }

    @Test func theErrorsDevicesAreUnverifiedEvenWithoutKeys() throws {
        let text = #"one or more verified users have unsigned devices Encryption(SessionRecipientCollectionError(VerifiedUserHasUnsignedDevice({"@me:psst.pro": ["ABCDEFGH", "GONE"], "@ana:psst.pro": ["XYZ"]})))"#
        let ids = PsstPTTOwnDevices.unsignedDeviceIDs(inErrorText: text, ownUserID: Self.me)
        #expect(ids == ["ABCDEFGH", "GONE"])
        let escaped = #"VerifiedUserHasUnsignedDevice({\"@me:psst.pro\": [\"Q1\"]})"#
        #expect(PsstPTTOwnDevices.unsignedDeviceIDs(inErrorText: escaped, ownUserID: Self.me) == ["Q1"])
        #expect(PsstPTTOwnDevices.unsignedDeviceIDs(inErrorText: "HTTP 502", ownUserID: Self.me).isEmpty)

        let listed = try #require(PsstPTTOwnDevices.parseDevices(Data(devicesJSON.utf8)))
        let devices = PsstPTTOwnDevices.merge(listed: listed, keys: nil, errorDeviceIDs: ids, currentDeviceID: "PHONE")
        #expect(devices.prefix(2).map(\.id) == ["ABCDEFGH", "GONE"])
        #expect(devices.first { $0.id == "OLDWEB" }?.trust == .unknown)
        #expect(PsstPTTOwnDevices.blocking(devices, keys: nil, currentDeviceID: "PHONE", errorDeviceIDs: ids).map(\.id) == ["ABCDEFGH", "GONE"])
    }

    @Test func theSessionEndURL() throws {
        let sdkURL = try #require(URL(string: "https://account.psst.pro/account/?action=org.matrix.device_delete&device_id=X"))
        let url = try #require(PsstPTTOwnDevices.sessionEndURL(from: sdkURL, deviceID: "ABC DEF"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items == [URLQueryItem(name: "action", value: "org.matrix.session_end"), URLQueryItem(name: "device_id", value: "ABC DEF")])
        #expect(url.absoluteString.hasPrefix("https://account.psst.pro/account/?"))
    }
}

@Suite struct PTTDiagnosticsTests {
    let page = #"""
    {"t":1800000001000,"visibility":"visible",
     "pcs":[{"state":"connected","ice":"connected","senders":1,"encSenders":1,"receivers":0,"decReceivers":0,"rtt":0.042},
            {"state":"connected","ice":"completed","senders":0,"encSenders":0,"receivers":2,"decReceivers":2,"rtt":null}],
     "out":[{"source":true,"level":0.21,"energy":1.5},{"bytes":20000,"packets":200}],
     "inb":[{"id":"a","level":0.0,"bytes":5000,"packets":50,"lost":1,"concealed":4800,"samples":48000},
            {"id":"b","level":0.3,"bytes":1000,"packets":10,"lost":0,"concealed":0,"samples":4800}],
     "mic":[{"state":"ended","muted":false,"enabled":false},{"state":"live","muted":true,"enabled":true}],
     "audioElements":[{"paused":true,"muted":false,"tracks":1,"live":1}],
     "contexts":["running","interrupted"],
     "e2ee":{"encode":1,"decode":2,"other":0,"keyLogs":3,"keyParticipants":2,"errors":1,"lastError":"decrypt failed"},
     "gum":{"calls":1,"errors":0,"lastError":null},"recording":"recording"}
    """#

    @Test func parsesThePageReport() throws {
        let stats = try #require(PsstPTTPageStats(json: page))
        #expect(stats.time == Date(timeIntervalSince1970: 1_800_000_001))
        #expect(stats.outboundLevel == 0.21 && stats.bytesSent == 20000 && stats.packetsSent == 200)
        #expect(stats.inbound.count == 2 && stats.totalBytesReceived == 6000 && stats.inboundLevel == 0.3)
        #expect(stats.liveMicTrack == .init(state: "live", muted: true, enabled: true))
        #expect(stats.peerConnections[0].roundTripTime == 0.042 && stats.peerConnections[1].roundTripTime == nil)
        #expect(stats.encodeTransforms == 1 && stats.decodeTransforms == 2 && stats.keyParticipants == 2)
        #expect(stats.audioContexts == ["running", "interrupted"])
        #expect(PsstPTTPageStats(json: "not json") == nil)
    }

    @Test func theReportHasEverySectionAndRates() throws {
        let current = try #require(PsstPTTPageStats(json: page))
        var previous = current
        previous.time = current.time - 1
        previous.bytesSent = 12000
        var native = PsstPTTNativeDiagnostics()
        native.microphonePermission = .granted
        native.webCaptureState = "muted"
        native.noteAudioSession(activated: true, at: current.time - 5)
        native.noteAudioSession(activated: false, at: current.time - 2)
        native.outputs = ["Speaker"]
        native.plainSent = 4
        native.encryptedFailed = 4
        let report = PsstPTTDiagnosticsReport(native: native, current: current, previous: previous, now: current.time)
        #expect(report.sections.map(\.title) == ["Microphone", "Audio session", "Audio", "Connection", "E2EE", "Recordings"])
        let text = report.text
        #expect(text.contains("WebKit capture: muted"))
        #expect(text.contains("Mic track: live, muted=true, enabled=true"))
        #expect(text.contains("Audio session: didDeactivate"))
        #expect(text.contains("Sent: 19.5 kB, 200 packets, 7.8 kB/s"))
        #expect(text.contains("Stream 1: level 0.000, 4.9 kB, lost 1, concealed 4800/48000"))
        #expect(text.contains("Encrypting senders: 1/1 (transforms 1)"))
        #expect(text.contains("Decrypting receivers: 2/2 (transforms 2)"))
        #expect(text.contains("Floor unencrypted: sent 4, failed 0"))
        #expect(text.contains("RTT 42 ms"))
        // without any page report yet
        let empty = PsstPTTDiagnosticsReport(native: PsstPTTNativeDiagnostics(), current: nil, previous: nil, now: current.time)
        #expect(empty.text.contains("Page: no data yet"))
    }

    @Test func audioSessionEventsKeepTheLatestSix() {
        var native = PsstPTTNativeDiagnostics()
        for index in 0..<10 { native.noteAudioSession(activated: index.isMultiple(of: 2), at: Date(timeIntervalSince1970: Double(index))) }
        #expect(native.audioSessionEvents.count == 6)
        #expect(native.audioSessionEvents.last?.date == Date(timeIntervalSince1970: 9))
    }

    @Test func transmissionSummaries() throws {
        let end = try #require(PsstPTTPageStats(json: page))
        var start = end
        start.time = end.time - 4
        start.bytesSent = 4000
        start.inbound = []
        #expect(PsstPTTTransmissionSummary.line(sending: true, start: start, end: end, maxLevel: 0.25)
            == "PSST PTT: sent 4.0 s, 16000 B, max level 0.250, mic live/muted=true/enabled=true")
        #expect(PsstPTTTransmissionSummary.line(sending: false, start: start, end: end, maxLevel: nil)
            == "PSST PTT: received 4.0 s, 6000 B, max level –, audio elements 1 (paused 1)")
        #expect(PsstPTTTransmissionSummary.line(sending: true, start: nil, end: nil, maxLevel: nil) == "PSST PTT: sent: no page stats")
    }

    @Test func thePageScriptIsSelfContained() {
        let source = PsstPTTPageScript.source
        #expect(source.contains("window.__psstPTT"))
        #expect(source.contains(PsstPTTPageScript.statsHandler) && source.contains(PsstPTTPageScript.recordingHandler))
        #expect(!source.contains("fakeMic")) // the test microphone is never part of the shipped script
        #expect(PsstPTTPageScript.startRecording(id: 12).contains("startRecording(12)"))
        #expect(PsstPTTPageScript.stopRecording(id: 12).contains("stopRecording(12)"))
    }
}

@Suite struct WalkieRecordingTests {
    @Test func markerAndNames() {
        #expect(PsstWalkieRecording.extraContentJSON == #"{"eu.macet.psst.walkie_recording":{"version":1}}"#)
        let name = PsstWalkieRecording.baseName(date: Date(timeIntervalSince1970: 1_800_000_000), seq: 7)
        #expect(name == "psst-walkie-20270115-080000-7")
        #expect(PsstWalkieRecording.isWalkieRecording(filename: name + ".ogg"))
        #expect(!PsstWalkieRecording.isWalkieRecording(filename: "Voice message.ogg"))
    }

    @Test func shortTransmissionsAreKept() { // PSST (R-2701-IOS2 B): no minimum any more
        #expect(PsstWalkieRecording.shouldSend(duration: 0.3))
        #expect(PsstWalkieRecording.shouldSend(duration: 0.49))
        #expect(PsstWalkieRecording.shouldSend(duration: 0.5))
        #expect(PsstWalkieRecording.shouldSend(duration: 12))
        #expect(!PsstWalkieRecording.shouldSend(duration: 0))
    }

    @Test func waveform() {
        #expect(PsstWalkieRecording.waveform(samples: [], count: 4) == [0, 0, 0, 0])
        let silence = PsstWalkieRecording.waveform(samples: Array(repeating: 0, count: 400), count: 4)
        #expect(silence == [0, 0, 0, 0])
        let loud = PsstWalkieRecording.waveform(samples: Array(repeating: 1, count: 400), count: 4)
        #expect(loud == [1, 1, 1, 1])
        // −20 dBFS → 0.6
        let medium = PsstWalkieRecording.waveform(samples: Array(repeating: 0.1, count: 100), count: 2)
        #expect(medium.allSatisfy { abs($0 - 0.6) < 0.001 })
        #expect(PsstWalkieRecording.waveform(samples: [0.5], count: 100).count == 100) // fewer samples than bars
    }

    @Test func pageFiles() throws {
        let ok = try #require(PsstWalkieRecording.PageFile(json: #"{"id":3,"mime":"audio/mp4","duration":2.5,"data":"AAEC"}"#))
        #expect(ok.id == 3 && ok.duration == 2.5 && ok.data == Data([0, 1, 2]) && ok.error == nil && ok.fileExtension == "m4a")
        let failed = try #require(PsstWalkieRecording.PageFile(json: #"{"id":4,"error":"no microphone track"}"#))
        #expect(failed.data == nil && failed.error == "no microphone track")
        let bad = try #require(PsstWalkieRecording.PageFile(json: #"{"id":5,"data":"***"}"#))
        #expect(bad.error == "bad base64")
        #expect(PsstWalkieRecording.PageFile(json: "{}") == nil)
    }

    @Test func speakerOnlyFromTheEarpiece() {
        #expect(PsstPTTAudioRoute.shouldUseSpeaker(outputPortTypes: ["Receiver"]))
        #expect(!PsstPTTAudioRoute.shouldUseSpeaker(outputPortTypes: ["Speaker"]))
        #expect(!PsstPTTAudioRoute.shouldUseSpeaker(outputPortTypes: ["BluetoothHFP"]))
        #expect(!PsstPTTAudioRoute.shouldUseSpeaker(outputPortTypes: ["Headphones"]))
        #expect(!PsstPTTAudioRoute.shouldUseSpeaker(outputPortTypes: []))
    }
}
