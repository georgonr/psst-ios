// PSST (R-2701-IOS2): the walkie-talkie recording marker of received messages, the voice message duration shown before
// loading, the walkie-talkie invite push, who has a walkie-talkie joined.
import Foundation
@testable import PsstPTT
import Testing

@Suite struct WalkieRecordingMarkerTests {
    @Test func fileNameOrBodyMarkIt() {
        #expect(PsstWalkieRecording.isRecording(filename: "psst-walkie-20270115-080000-7.ogg", body: nil))
        #expect(PsstWalkieRecording.isRecording(filename: "Voice message.ogg", body: "psst-walkie-20270115-080000-7.ogg"))
        #expect(PsstWalkieRecording.isRecording(filename: "PSST-WALKIE-20270115-080000-7.ogg", body: nil))
        #expect(PsstWalkieRecording.isRecording(filename: "/tmp/x/psst-walkie-1.ogg", body: nil))
        #expect(PsstWalkieRecording.isRecording(filename: " psst-walkie-1.ogg ", body: nil))
        #expect(!PsstWalkieRecording.isRecording(filename: "Voice message.ogg", body: "Voice message.ogg"))
        #expect(!PsstWalkieRecording.isRecording(filename: nil, body: nil, eventJSON: nil))
    }

    @Test func contentKeyMarksIt() {
        let event = #"{"type":"m.room.message","content":{"msgtype":"m.audio","body":"Voice message.ogg","eu.macet.psst.walkie_recording":{"version":1}}}"#
        #expect(PsstWalkieRecording.isRecording(filename: "Voice message.ogg", body: nil, eventJSON: event))
        #expect(PsstWalkieRecording.hasMarkerKey(eventJSON: PsstWalkieRecording.extraContentJSON))
        let other = #"{"type":"m.room.message","content":{"msgtype":"m.audio","body":"eu.macet.psst.walkie_recording"}}"#
        #expect(!PsstWalkieRecording.hasMarkerKey(eventJSON: other))
        #expect(!PsstWalkieRecording.hasMarkerKey(eventJSON: "not json eu.macet.psst.walkie_recording"))
    }

    @Test func durationFallsBackToInfoAndNeverZero() {
        #expect(PsstWalkieRecording.displayDuration(unstableAudio: 3.2, info: 5) == 3.2)
        #expect(PsstWalkieRecording.displayDuration(unstableAudio: nil, info: 5) == 5)
        #expect(PsstWalkieRecording.displayDuration(unstableAudio: 0, info: 4.5) == 4.5)
        #expect(PsstWalkieRecording.displayDuration(unstableAudio: .nan, info: 2) == 2)
        #expect(PsstWalkieRecording.displayDuration(unstableAudio: 0, info: 0) == 0)
        #expect(PsstWalkieRecording.displayDuration(unstableAudio: nil, info: nil) == 0)
        #expect(!PsstWalkieRecording.isKnownDuration(0))
        #expect(!PsstWalkieRecording.isKnownDuration(.infinity))
        #expect(PsstWalkieRecording.isKnownDuration(0.6))
    }
}

@Suite struct WalkieInviteTests {
    @Test func parsesTheInvite() throws {
        let userInfo: [AnyHashable: Any] = [
            "room_id": "!ptt:psst.pro",
            "event_id": "$psst_ptt_invite_0000000000",
            "unread_count": 1,
            "psst_ptt_invite": ["room_id": "!ptt:psst.pro", "sender": "@jana:psst.pro"]
        ]
        let invite = try #require(PsstWalkieInvite(userInfo: userInfo))
        #expect(invite == PsstWalkieInvite(pttRoomID: "!ptt:psst.pro", senderID: "@jana:psst.pro"))
        #expect(PsstWalkieInvite(userInfo: ["room_id": "!ptt:psst.pro"]) == nil)
        #expect(PsstWalkieInvite(userInfo: ["psst_ptt_invite": ["room_id": "nope"]]) == nil)
        let noSender = try #require(PsstWalkieInvite(userInfo: ["psst_ptt_invite": ["room_id": "!a:b", "sender": 3]]))
        #expect(noSender.senderID == nil)
    }

    @Test func senderName() {
        #expect(PsstWalkieInvite.localpart(of: "@jana:psst.pro") == "jana")
        #expect(PsstWalkieInvite.localpart(of: "jana") == "jana")
        #expect(PsstWalkieInvite.senderName(candidates: [nil, " ", "Jana Nováková"], senderID: "@jana:psst.pro") == "Jana Nováková")
        #expect(PsstWalkieInvite.senderName(candidates: [nil, ""], senderID: "@jana:psst.pro") == "jana")
        #expect(PsstWalkieInvite.senderName(candidates: [], senderID: nil) == nil)
    }
}

@Suite struct WalkieMembersTests {
    @Test func membersRequestAndResponse() throws {
        let session = PsstPTTServerSession(homeserverURL: URL(string: "https://chat.psst.pro/")!, accessToken: "tok")
        let request = try #require(PsstPTTServerRequests.members(session, roomID: "!ptt:psst.pro"))
        #expect(request.url?.absoluteString == "https://chat.psst.pro/_psst/ptt/members")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(request.httpBody.flatMap { String(data: $0, encoding: .utf8) } == #"{"room_id":"!ptt:psst.pro"}"#)
        #expect(PsstPTTServerRequests.connectedUserIDs(ofMembersResponse: Data(#"{"connected":["@a:x","@b:x",3,"bad"]}"#.utf8)) == ["@a:x", "@b:x"])
        #expect(PsstPTTServerRequests.connectedUserIDs(ofMembersResponse: Data(#"{"connected":[]}"#.utf8)) == [])
        #expect(PsstPTTServerRequests.connectedUserIDs(ofMembersResponse: Data(#"{"errcode":"M_FORBIDDEN"}"#.utf8)) == nil)
    }

    @Test func mergesLiveAndRegistered() {
        #expect(PsstWalkieList.mergeConnected(live: nil, registered: nil) == nil)
        #expect(PsstWalkieList.mergeConnected(live: [], registered: nil) == [])
        #expect(PsstWalkieList.mergeConnected(live: nil, registered: ["@b:x"]) == ["@b:x"])
        #expect(PsstWalkieList.mergeConnected(live: ["@a:x", "@b:x"], registered: ["@b:x", "@c:x"]) == ["@a:x", "@b:x", "@c:x"])
    }

    @Test func namesAreCapped() {
        let name: (String) -> String = { PsstWalkieInvite.localpart(of: $0) }
        #expect(PsstWalkieList.connectedNames(["@a:x"], name: name) == "a")
        #expect(PsstWalkieList.connectedNames(["@a:x", "@b:x", "@a:x"], name: name) == "a, b")
        #expect(PsstWalkieList.connectedNames(["@a:x", "@b:x", "@c:x", "@d:x", "@e:x"], name: name) == "a, b, c +2")
    }

    @Test func registeredPeopleMakeARowConnected() {
        var row = PsstWalkieRoomInput(roomID: "!p:x", name: "Hasiči", parent: .on(roomID: "!ptt:x"))
        #expect(PsstWalkieList.subtitle(row, name: { $0 }) == nil)
        row.connectedUserIDs = PsstWalkieList.mergeConnected(live: nil, registered: ["@jana:x"])
        #expect(row.isAnyoneConnected)
        #expect(PsstWalkieList.subtitle(row, name: { _ in "Jana" })?.text.contains("Jana") == true)
    }

    @Test func parentOfAPTTRoom() {
        let pairs = ["!p1:x": "!ptt1:x", "!p2:x": "!ptt2:x"]
        #expect(PsstWalkieList.parentRoomID(ofPTTRoom: "!ptt2:x", pairs: pairs) == "!p2:x")
        #expect(PsstWalkieList.parentRoomID(ofPTTRoom: "!other:x", pairs: pairs) == nil)
    }
}
