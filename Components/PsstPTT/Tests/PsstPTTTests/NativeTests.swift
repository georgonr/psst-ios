// PSST (R-2701-IOS2 B): the native walkie-talkie's logic — engine switch, the joined walkie-talkie kept across launches,
// when a system channel may be left, the reconnect backoff, the recorder gate, the recording duration, native stats.
import Foundation
@testable import PsstPTT
import Testing

@Suite struct PTTNativeTests {
    func defaults() throws -> UserDefaults {
        let name = "psst.ptt.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: Engine

    @Test func engineDefaultsToWebAndSwitches() throws {
        let defaults = try defaults()
        #expect(PsstPTTEngine.current(defaults) == .web)
        PsstPTTEngine.set(.native, defaults)
        #expect(PsstPTTEngine.current(defaults) == .native)
        #expect(defaults.string(forKey: "psst.ptt.engine") == "native")
        defaults.set("garbage", forKey: PsstPTTEngine.defaultsKey)
        #expect(PsstPTTEngine.current(defaults) == .web)
        PsstPTTEngine.set(.web, defaults)
        #expect(PsstPTTEngine.current(defaults) == .web)
    }

    /// PSST (WALKIE-FIX 27.01.0): an engine stored before the fix is reset once; a later choice stays.
    @Test func engineStoredBeforeTheFixIsResetOnce() throws {
        let defaults = try defaults()
        defaults.set("native", forKey: PsstPTTEngine.defaultsKey)
        #expect(PsstPTTEngine.current(defaults) == .web)
        PsstPTTEngine.set(.native, defaults)
        #expect(PsstPTTEngine.current(defaults) == .native)
        #expect(PsstPTTEngine.current(defaults) == .native)
    }

    // MARK: Joined walkie-talkie

    @Test func joinedWalkieRoundTripsAndBelongsToItsAccount() throws {
        let defaults = try defaults()
        let walkie = PsstPTTJoinedWalkie(userID: "@me:psst.pro", pttRoomID: "!ptt:psst.pro", parentRoomID: "!parent:psst.pro",
                                         parentName: "Hasiči", joinedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let data = try #require(PsstPTTJoinedWalkieStore.encode(walkie))
        #expect(PsstPTTJoinedWalkieStore.decode(data) == walkie)
        #expect(PsstPTTJoinedWalkieStore.load(userID: "@me:psst.pro", defaults) == nil)
        PsstPTTJoinedWalkieStore.save(walkie, defaults)
        #expect(PsstPTTJoinedWalkieStore.load(userID: "@me:psst.pro", defaults) == walkie)
        #expect(PsstPTTJoinedWalkieStore.load(userID: "@other:psst.pro", defaults) == nil)
        PsstPTTJoinedWalkieStore.clear(defaults)
        #expect(PsstPTTJoinedWalkieStore.load(userID: "@me:psst.pro", defaults) == nil)
    }

    @Test func brokenJoinedWalkieDataIsIgnored() {
        #expect(PsstPTTJoinedWalkieStore.decode(nil) == nil)
        #expect(PsstPTTJoinedWalkieStore.decode(Data("{}".utf8)) == nil)
        #expect(PsstPTTJoinedWalkieStore.decode(Data(#"{"userID":"","pttRoomID":"!a","parentRoomID":"!b","parentName":"x","joinedAt":1}"#.utf8)) == nil)
        let ok = PsstPTTJoinedWalkieStore.decode(Data(#"{"userID":"@a:b","pttRoomID":"!a","parentRoomID":"!b","parentName":"x","joinedAt":1}"#.utf8))
        #expect(ok?.pttRoomID == "!a" && ok?.joinedAt == Date(timeIntervalSince1970: 1))
    }

    // MARK: Channel policy

    @Test func theJoinedWalkiesChannelSurvivesARingingCall() {
        // restored at launch, the walkie-talkie object not yet re-created: kept for a ringing call
        #expect(!PsstPTTChannelPolicy.shouldLeave(joinedRoomID: "!ptt", activeRoomID: nil, joinedWalkieRoomID: "!ptt",
                                                  reconnectingRoomIDs: [], reason: .incomingCall))
        // being reconnected (wake push): kept
        #expect(!PsstPTTChannelPolicy.shouldLeave(joinedRoomID: "!ptt", activeRoomID: nil, joinedWalkieRoomID: nil,
                                                  reconnectingRoomIDs: ["!ptt"], reason: .incomingCall))
        // a channel nobody wants any more: left
        #expect(PsstPTTChannelPolicy.shouldLeave(joinedRoomID: "!old", activeRoomID: nil, joinedWalkieRoomID: "!ptt",
                                                 reconnectingRoomIDs: [], reason: .incomingCall))
    }

    @Test func aCallDisconnectOrVanishedRoomLeave() {
        for reason in [PsstPTTChannelPolicy.Reason.callStarted, .disconnect, .roomGone] {
            #expect(PsstPTTChannelPolicy.shouldLeave(joinedRoomID: "!ptt", activeRoomID: nil, joinedWalkieRoomID: "!ptt",
                                                     reconnectingRoomIDs: ["!ptt"], reason: reason))
        }
    }

    @Test func nothingToLeaveOrAWalkieBehindIt() {
        #expect(!PsstPTTChannelPolicy.shouldLeave(joinedRoomID: nil, activeRoomID: nil, joinedWalkieRoomID: nil,
                                                  reconnectingRoomIDs: [], reason: .disconnect))
        #expect(!PsstPTTChannelPolicy.shouldLeave(joinedRoomID: "!ptt", activeRoomID: "!ptt", joinedWalkieRoomID: "!ptt",
                                                  reconnectingRoomIDs: [], reason: .callStarted))
    }

    // MARK: Backoff

    @Test func backoffGrowsAndResets() {
        var backoff = PsstPTTReconnectBackoff()
        let delays = (0..<8).map { _ in backoff.nextDelay() }
        #expect(delays == [1, 2, 5, 10, 20, 30, 30, 30])
        backoff.reset()
        #expect(backoff.nextDelay() == 1)
    }

    // MARK: Recorder gate

    @Test func recorderStartsWhenBothTransmissionAndAudioAreThere() {
        var gate = PsstPTTRecordingGate()
        #expect(gate.transmissionBegan(id: 1).isEmpty) // the system activates the audio session after the begin
        #expect(gate.audioSessionChanged(isActive: true) == [.start(id: 1)])
        #expect(gate.isRecording)
        #expect(gate.audioSessionChanged(isActive: true).isEmpty)
        #expect(gate.transmissionEnded() == [.finish(id: 1)])
        #expect(!gate.isRecording)
        #expect(gate.audioSessionChanged(isActive: false).isEmpty)
    }

    @Test func recorderWithAudioAlreadyActive() {
        var gate = PsstPTTRecordingGate(isAudioActive: true)
        #expect(gate.transmissionBegan(id: 4) == [.start(id: 4)])
        #expect(gate.transmissionBegan(id: 5) == [.finish(id: 4), .start(id: 5)])
        #expect(gate.transmissionEnded() == [.finish(id: 5)])
        #expect(gate.transmissionEnded().isEmpty)
    }

    @Test func audioTakenAwayEndsTheRecordingOnce() {
        var gate = PsstPTTRecordingGate(isAudioActive: true)
        #expect(gate.transmissionBegan(id: 2) == [.start(id: 2)])
        #expect(gate.audioSessionChanged(isActive: false) == [.finish(id: 2)])
        // re-activated within the same transmission: no second file
        #expect(gate.audioSessionChanged(isActive: true).isEmpty)
        #expect(gate.transmissionEnded().isEmpty)
        #expect(gate.transmissionBegan(id: 3) == [.start(id: 3)])
    }

    // MARK: Duration

    @Test func durationComesFromTheSamplesAndIsNeverZeroForAudio() {
        #expect(PsstWalkieRecording.duration(sampleCount: 0, sampleRate: 48000) == 0)
        #expect(PsstWalkieRecording.duration(sampleCount: 48000, sampleRate: 48000) == 1)
        #expect(PsstWalkieRecording.duration(sampleCount: 12000, sampleRate: 48000) == 0.25)
        #expect(PsstWalkieRecording.duration(sampleCount: 1, sampleRate: 48000) > 0)
        #expect(PsstWalkieRecording.duration(sampleCount: 10, sampleRate: 0) == 0)
        #expect(PsstWalkieRecording.milliseconds(0.25) == 250)
        #expect(PsstWalkieRecording.milliseconds(0.0001) == 1)
        #expect(PsstWalkieRecording.milliseconds(0) == 0)
        #expect(PsstWalkieRecording.milliseconds(2.0004) == 2001)
    }

    @Test func everyTransmissionWithAudioIsSent() {
        #expect(PsstWalkieRecording.shouldSend(duration: 0.05))
        #expect(PsstWalkieRecording.shouldSend(duration: 0.3))
        #expect(PsstWalkieRecording.shouldSend(duration: 12))
        #expect(!PsstWalkieRecording.shouldSend(duration: 0))
    }

    // MARK: Native stats

    @Test func levelsSplitIntoLocalAndLoudestRemote() {
        let levels: [String: Float] = ["me": 0.25, "a": 0.5, "b": 0.125]
        let result = PsstPTTNativeStats.levels(levels, localMemberID: "me")
        #expect(result.outbound == 0.25 && result.inbound == 0.5)
        let alone = PsstPTTNativeStats.levels(["me": 0.5], localMemberID: "me")
        #expect(alone.outbound == 0.5 && alone.inbound == nil)
        let listening = PsstPTTNativeStats.levels(["a": 0.75], localMemberID: "me")
        #expect(listening.outbound == nil && listening.inbound == 0.75)
    }

    @Test func nativeReportKeepsTheFormat() {
        var native = PsstPTTNativeDiagnostics()
        native.engine = "native"
        native.connection = "connected"
        native.recordingsSent = 2
        let stats = PsstPTTNativeStats(time: Date(timeIntervalSince1970: 1_800_000_000), status: "connected", ownMedia: "connected",
                                       signalling: "reachable", members: 3, remoteMembers: 2, outboundLevel: 0.2, inboundLevel: 0.4,
                                       isMicrophoneMuted: true, isMicrophonePublished: true, isAudioStarted: true,
                                       membersMissingKeys: ["b"], frameEncryption: ["a": "ok", "b": "missingKey"],
                                       bytesReceived: 2048, packetsReceived: 50, packetsLost: 1, keysImported: 3, reconnects: 1)
        let report = PsstPTTDiagnosticsReport(native: native, current: nil, previous: nil, now: Date(timeIntervalSince1970: 1_800_000_001),
                                              nativeStats: stats)
        #expect(report.sections.map(\.title) == ["Microphone", "Audio session", "Audio", "Connection", "E2EE", "Recordings"])
        let text = report.text
        #expect(text.contains("Engine: native"))
        #expect(text.contains("Level received: 0.400"))
        #expect(text.contains("Participants: 3 (remote played 2)"))
        #expect(text.contains("Frame encryption: a: ok, b: missingKey"))
        #expect(text.contains("Decrypting members: 1/2"))
        #expect(text.contains("Members missing keys: b"))
        #expect(text.contains("Received: 2.0 kB, 50 packets, lost 1"))
        #expect(text.contains("Recordings sent: 2"))
        // without native stats: the page's format as before
        let web = PsstPTTDiagnosticsReport(native: native, current: nil, previous: nil, now: Date(timeIntervalSince1970: 1_800_000_001))
        #expect(web.text.contains("Page: no data yet"))
    }

    @Test func nativeSummaryLine() {
        let stats = PsstPTTNativeStats(time: .now, status: "connected", ownMedia: "connected", members: 2,
                                       membersMissingKeys: [], frameEncryption: ["a": "ok"])
        let line = PsstPTTTransmissionSummary.nativeLine(sending: true, duration: 2.04, maxLevel: 0.31, stats: stats)
        #expect(line.hasPrefix("PSST PTT: sent 2.0 s, max level 0.310"))
        #expect(line.contains("keys ok") && line.contains("decrypting 1/1"))
        #expect(PsstPTTTransmissionSummary.nativeLine(sending: false, duration: 1, maxLevel: nil, stats: nil).contains("no native stats"))
    }
}
