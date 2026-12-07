// PSST (R-2701 F): floor control — press / release, busy, remote speakers, the 60 s limit and conflicts.
import Foundation
@testable import PsstPTT
import Testing

@Suite struct PTTFloorTests {
    static let me = "@me:psst.pro"
    static let jana = "@jana:psst.pro"
    static let adam = "@adam:psst.pro"
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func ms(_ date: Date) -> UInt64 { UInt64(date.timeIntervalSince1970 * 1000) }
    func take(_ user: String, _ seq: Int, at date: Date) -> PsstPTTFloorInput {
        PsstPTTFloorInput(senderID: user, timestamp: ms(date), event: .take(seq))
    }
    func release(_ user: String, _ seq: Int, at date: Date) -> PsstPTTFloorInput {
        PsstPTTFloorInput(senderID: user, timestamp: ms(date), event: .release(seq))
    }

    @Test func pressOnAFreeFloorTransmits() {
        let floor = PsstPTTFloor(ownUserID: Self.me, initialSeq: 41)
        #expect(floor.press(now: t0) == [.sendTake(seq: 42), .setMicrophone(enabled: true), .playTone(.start), .wake,
                                         .scheduleAutoRelease(seq: 42, after: 60)])
        #expect(floor.status == .transmitting)
        #expect(floor.press(now: t0).isEmpty) // already transmitting
        #expect(floor.release(now: t0 + 3) == [.setMicrophone(enabled: false), .sendRelease(seq: 42), .playTone(.end)])
        #expect(floor.status == .idle)
        #expect(floor.release(now: t0 + 3).isEmpty) // idempotent (system didEnd after the in-app release)
        #expect(floor.press(now: t0 + 4).first == .sendTake(seq: 43))
    }

    @Test func pressWhileSomeoneSpeaksIsBusy() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        #expect(floor.receive(take(Self.jana, 5, at: t0), now: t0) == [.playTone(.start)])
        #expect(floor.status == .speaking(userID: Self.jana))
        #expect(floor.press(now: t0 + 1) == [.playTone(.busy), .transmissionDenied])
        #expect(floor.status == .speaking(userID: Self.jana))
        #expect(floor.release(now: t0 + 2).isEmpty) // button up after a busy press sends nothing
        #expect(floor.receive(release(Self.jana, 5, at: t0 + 3), now: t0 + 3) == [.playTone(.end)])
        #expect(floor.status == .idle)
        #expect(floor.press(now: t0 + 4).first == .sendTake(seq: 1))
    }

    @Test func releaseMustMatchTheTakeSeq() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        _ = floor.receive(take(Self.jana, 5, at: t0), now: t0)
        #expect(floor.receive(release(Self.jana, 4, at: t0 + 1), now: t0 + 1).isEmpty)
        #expect(floor.status == .speaking(userID: Self.jana))
        // A newer take of the same user replaces the older one.
        #expect(floor.receive(take(Self.jana, 6, at: t0 + 2), now: t0 + 2).isEmpty)
        #expect(floor.receive(release(Self.jana, 5, at: t0 + 3), now: t0 + 3).isEmpty)
        #expect(floor.receive(release(Self.jana, 6, at: t0 + 4), now: t0 + 4) == [.playTone(.end)])
    }

    @Test func duplicateTakesAreIgnored() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        #expect(floor.receive(take(Self.jana, 5, at: t0), now: t0) == [.playTone(.start)])
        #expect(floor.receive(take(Self.jana, 5, at: t0), now: t0).isEmpty)
    }

    @Test func holderNeedsAnActiveRTCMembership() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        _ = floor.updateParticipants([Self.me, Self.jana], now: t0)
        #expect(floor.receive(take(Self.adam, 1, at: t0), now: t0).isEmpty) // Adam isn't connected
        #expect(floor.status == .idle)
        #expect(floor.receive(take(Self.jana, 1, at: t0 + 1), now: t0 + 1) == [.playTone(.start)])
        // Jana's client drops out without a release: her membership goes, so does the floor.
        #expect(floor.updateParticipants([Self.me], now: t0 + 2) == [.playTone(.end)])
        #expect(floor.status == .idle)
    }

    @Test func staleTakesExpire() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        _ = floor.receive(take(Self.jana, 1, at: t0), now: t0)
        #expect(floor.tick(now: t0 + 30).isEmpty)
        #expect(floor.tick(now: t0 + 66) == [.playTone(.end)])
        #expect(floor.press(now: t0 + 67).first == .sendTake(seq: 1))
    }

    @Test func autoReleaseAfterSixtySeconds() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        _ = floor.press(now: t0)
        #expect(floor.autoReleaseFired(seq: 99, now: t0 + 60).isEmpty) // an older transmission's timer
        #expect(floor.autoReleaseFired(seq: 1, now: t0 + 60)
            == [.setMicrophone(enabled: false), .sendRelease(seq: 1), .playTone(.end), .transmissionDenied])
        #expect(floor.status == .idle)
    }

    @Test func earlierRemoteTakeWinsWhenTheOwnEchoArrives() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        _ = floor.press(now: t0)
        // Jana pressed a moment earlier; her take arrives before the own echo: no decision yet.
        #expect(floor.receive(take(Self.jana, 3, at: t0 - 0.2), now: t0 + 0.3).isEmpty)
        #expect(floor.status == .transmitting)
        // The own echo shows the own take is later: mute at once, busy tone, release.
        #expect(floor.receive(take(Self.me, 1, at: t0 + 0.1), now: t0 + 0.4)
            == [.setMicrophone(enabled: false), .playTone(.busy), .sendRelease(seq: 1), .transmissionDenied])
        #expect(floor.status == .speaking(userID: Self.jana))
        #expect(floor.release(now: t0 + 1).isEmpty) // button up later: nothing more to send
    }

    @Test func laterRemoteTakeLoses() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        _ = floor.press(now: t0)
        #expect(floor.receive(take(Self.me, 1, at: t0), now: t0 + 0.1).isEmpty)
        #expect(floor.receive(take(Self.jana, 3, at: t0 + 0.5), now: t0 + 0.6).isEmpty)
        #expect(floor.status == .transmitting)
        // Jana loses and releases; nothing changes here.
        _ = floor.receive(release(Self.jana, 3, at: t0 + 0.7), now: t0 + 0.7)
        #expect(floor.status == .transmitting)
    }

    @Test func equalTimestampsSmallerUserIDWins() {
        let floor = PsstPTTFloor(ownUserID: Self.me) // "@me" > "@jana"
        _ = floor.press(now: t0)
        _ = floor.receive(take(Self.jana, 3, at: t0), now: t0)
        #expect(floor.receive(take(Self.me, 1, at: t0), now: t0).contains(.sendRelease(seq: 1)))

        let other = PsstPTTFloor(ownUserID: Self.adam) // "@adam" < "@jana"
        _ = other.press(now: t0)
        _ = other.receive(take(Self.jana, 3, at: t0), now: t0)
        #expect(other.receive(take(Self.adam, 1, at: t0), now: t0).isEmpty)
        #expect(other.status == .transmitting)
    }

    @Test func remoteSpeakersChangeWithTones() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        #expect(floor.receive(take(Self.jana, 1, at: t0), now: t0) == [.playTone(.start)])
        #expect(floor.receive(take(Self.adam, 1, at: t0 + 1), now: t0 + 1).isEmpty) // Jana keeps it (earliest)
        #expect(floor.status == .speaking(userID: Self.jana))
        #expect(floor.receive(release(Self.jana, 1, at: t0 + 2), now: t0 + 2) == [.playTone(.start)])
        #expect(floor.status == .speaking(userID: Self.adam))
        #expect(floor.receive(release(Self.adam, 1, at: t0 + 3), now: t0 + 3) == [.playTone(.end)])
    }

    @Test func ownEchoesDoNotMakeTheOwnUserARemoteSpeaker() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        _ = floor.press(now: t0)
        _ = floor.receive(take(Self.me, 1, at: t0), now: t0)
        _ = floor.release(now: t0 + 1)
        #expect(floor.status == .idle)
        #expect(floor.receive(release(Self.me, 1, at: t0 + 1), now: t0 + 1).isEmpty)
        // A take of this account from another device is someone else on the floor too… but never this device.
        #expect(floor.remoteHolder(now: t0 + 2) == nil)
    }

    @Test func resetReleasesAnOngoingTransmission() {
        let floor = PsstPTTFloor(ownUserID: Self.me)
        _ = floor.press(now: t0)
        #expect(floor.reset(now: t0 + 1) == [.setMicrophone(enabled: false), .sendRelease(seq: 1)])
        #expect(floor.status == .idle)
        #expect(floor.reset(now: t0 + 2).isEmpty)
    }

    // PSST (R-2701-UX QA, Q4)
    @Test func aTakeThatCannotBeSentStopsTheTransmission() {
        let floor = PsstPTTFloor(ownUserID: Self.me, initialSeq: 9)
        _ = floor.press(now: t0)
        #expect(floor.takeFailed(seq: 10, now: t0 + 1) == [.setMicrophone(enabled: false), .playTone(.end), .transmissionDenied])
        #expect(floor.status == .idle)
        #expect(!floor.isTransmitting)
        #expect(floor.release(now: t0 + 2).isEmpty) // the button up afterwards sends nothing
        #expect(floor.takeFailed(seq: 10, now: t0 + 2).isEmpty)
        #expect(floor.press(now: t0 + 3).first == .sendTake(seq: 11))
    }

    @Test func aFailedTakeAfterTheReleaseChangesNothing() {
        let floor = PsstPTTFloor(ownUserID: Self.me, initialSeq: 9)
        _ = floor.press(now: t0)
        _ = floor.release(now: t0 + 0.2)
        #expect(floor.takeFailed(seq: 10, now: t0 + 1).isEmpty)
        #expect(floor.status == .idle)
    }

    @Test func sendFailureReadsTheSDKError() {
        let own = #"Generic(msg: "one or more verified users have unsigned devices", details: Some("VerifiedUserHasUnsignedDevice({\"@me:psst.pro\": [\"ABC\"]})"))"#
        #expect(PsstPTTSendFailure(errorText: own, ownUserID: Self.me) == .ownUnsignedDevice)
        let member = #"VerifiedUserHasUnsignedDevice({"@jana:psst.pro": ["XYZ"]})"#
        #expect(PsstPTTSendFailure(errorText: member, ownUserID: Self.me) == .memberUnsignedDevice)
        let escapedMember = #"details: Some("VerifiedUserHasUnsignedDevice({\"@jana:psst.pro\": [\"XYZ\"]})")"#
        #expect(PsstPTTSendFailure(errorText: escapedMember, ownUserID: Self.me) == .memberUnsignedDevice)
        #expect(PsstPTTSendFailure(errorText: "one or more verified users have unsigned devices", ownUserID: Self.me) == .ownUnsignedDevice)
        #expect(PsstPTTSendFailure(errorText: "HTTP 502", ownUserID: Self.me) == .other)
    }
}
