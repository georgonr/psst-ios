// PSST (R-2701 F): the exact JSON of the shared spec (compact, sorted keys) and the channel UUIDs.
import Foundation
@testable import PsstPTT
import Testing

@Suite struct PTTCodecTests {
    @Test func parentStateOnAndOff() {
        #expect(PsstPTTParentState.on(roomID: "!ptt:psst.pro").json == #"{"enabled":true,"room_id":"!ptt:psst.pro","version":1}"#)
        #expect(PsstPTTParentState.off.json == #"{"enabled":false,"version":1}"#)
        // Off never carries a room ID, even when one is known.
        #expect(PsstPTTParentState(isEnabled: false, roomID: "!ptt:psst.pro").json == #"{"enabled":false,"version":1}"#)
    }

    @Test func parentStateParsing() {
        let on = PsstPTTParentState(json: #"{"enabled":true,"room_id":"!ptt:psst.pro","version":1}"#)
        #expect(on == .on(roomID: "!ptt:psst.pro"))
        #expect(on?.activeRoomID == "!ptt:psst.pro")
        #expect(PsstPTTParentState(json: #"{"enabled":false,"version":1}"#)?.activeRoomID == nil)
        #expect(PsstPTTParentState(json: "{}") == nil)
        #expect(PsstPTTParentState(json: nil) == nil)
        #expect(PsstPTTParentState(json: "not json") == nil)
        #expect(PsstPTTParentState(json: ##"{"enabled":true,"room_id":"#alias:psst.pro","version":1}"##)?.activeRoomID == nil)
        let future = PsstPTTParentState(json: #"{"version":2,"enabled":true,"room_id":"!ptt:psst.pro","extra":[1]}"#)
        #expect(future?.version == 2 && future?.activeRoomID == "!ptt:psst.pro")
    }

    @Test func pttRoomState() {
        #expect(PsstPTTRoomState(parentRoomID: "!parent:psst.pro").json == #"{"parent":"!parent:psst.pro","version":1}"#)
        #expect(PsstPTTRoomState(json: #"{"parent":"!parent:psst.pro","version":1}"#)?.parentRoomID == "!parent:psst.pro")
        #expect(PsstPTTRoomState(json: #"{"version":1}"#) == nil)
    }

    @Test func floorEvents() {
        #expect(PsstPTTFloorEvent.take(7).json == #"{"action":"take","seq":7,"version":1}"#)
        #expect(PsstPTTFloorEvent.release(7).json == #"{"action":"release","seq":7,"version":1}"#)
        #expect(PsstPTTFloorEvent(json: #"{"action":"take","seq":7,"version":1}"#) == .take(7))
        #expect(PsstPTTFloorEvent(json: #"{"seq":7,"action":"release","version":1}"#) == .release(7))
        #expect(PsstPTTFloorEvent(json: #"{"action":"shout","seq":7,"version":1}"#) == nil)
        #expect(PsstPTTFloorEvent(json: #"{"action":"take","version":1}"#) == nil)
        #expect(PsstPTTFloorEvent(json: #"{"action":"take","seq":1733560000123}"#)?.seq == 1_733_560_000_123)
    }

    @Test func createRoomBodyIsTheSpecBody() {
        let expected = #"{"creation_content":{"type":"eu.macet.psst.ptt"},"initial_state":[{"content":{"allow":[{"room_id":"!parent:psst.pro","type":"m.room_membership"}],"join_rule":"restricted"},"state_key":"","type":"m.room.join_rules"},{"content":{"history_visibility":"joined"},"state_key":"","type":"m.room.history_visibility"},{"content":{"algorithm":"m.megolm.v1.aes-sha2"},"state_key":"","type":"m.room.encryption"},{"content":{"parent":"!parent:psst.pro","version":1},"state_key":"","type":"eu.macet.psst.ptt_room"}],"name":"Vysielačka","power_level_content_override":{"events":{"m.call.member":0,"org.matrix.msc3401.call.member":0},"events_default":0,"invite":50,"state_default":50},"preset":"private_chat","visibility":"private"}"#
        #expect(PsstPTTSpecs.createRoomJSON(parentRoomID: "!parent:psst.pro") == expected)
        // Room version 12 rejects the creator in `users`.
        #expect(!PsstPTTSpecs.createRoomJSON(parentRoomID: "!parent:psst.pro").contains("\"users\""))
    }

    @Test func createTypeDetection() {
        #expect(PsstPTTSpecs.isPTTRoomCreateContent(#"{"creator":"@a:psst.pro","room_version":"12","type":"eu.macet.psst.ptt"}"#))
        #expect(!PsstPTTSpecs.isPTTRoomCreateContent(#"{"room_version":"12","type":"m.space"}"#))
        #expect(!PsstPTTSpecs.isPTTRoomCreateContent(#"{"room_version":"12"}"#))
        #expect(!PsstPTTSpecs.isPTTRoomCreateContent(nil))
    }

    @Test func silentPushRule() {
        #expect(PsstPTTSpecs.silentPushRuleJSON == #"{"actions":[]}"#)
    }

    @Test func channelUUIDIsUUIDv5OfTheRoomID() {
        // Same values as Python's uuid.uuid5(uuid.NAMESPACE_URL, room_id).
        #expect(PsstPTTSpecs.channelUUID(roomID: "!ptt:psst.pro").uuidString.lowercased() == "11386b14-0301-5346-998d-10f4d3aff58c")
        #expect(PsstPTTSpecs.channelUUID(roomID: "!abcDEF123:psst.pro").uuidString.lowercased() == "e83049d4-1d2f-59ee-8aad-62075c1f1ef9")
        #expect(PsstPTTSpecs.channelNamespace.uuidString.lowercased() == "6ba7b811-9dad-11d1-80b4-00c04fd430c8")
    }

    @Test func tokenHexAndServerNames() {
        #expect(PsstPTTSpecs.hexToken(Data([0x00, 0x0f, 0xa0, 0xff])) == "000fa0ff")
        #expect(PsstPTTSpecs.serverName(of: "!ptt:psst.pro") == "psst.pro")
        #expect(PsstPTTSpecs.serverName(of: "@jana:example.org:8448") == "example.org:8448")
        #expect(PsstPTTSpecs.serverName(of: "!nocolon") == nil)
    }

    @Test func pushPayload() {
        let payload = PsstPTTPushPayload(["room_id": "!ptt:psst.pro", "sender": "@jana:psst.pro", "aps": [:] as [String: Any]])
        #expect(payload == PsstPTTPushPayload(roomID: "!ptt:psst.pro", senderID: "@jana:psst.pro"))
        #expect(PsstPTTPushPayload([:]) == PsstPTTPushPayload(roomID: nil, senderID: nil))
    }
}

@Suite struct PTTServerRequestTests {
    let session = PsstPTTServerSession(homeserverURL: URL(string: "https://chat.psst.pro")!, accessToken: "secret")

    func body(_ request: URLRequest?) -> String {
        String(data: request?.httpBody ?? Data(), encoding: .utf8) ?? ""
    }

    @Test func wake() throws {
        let request = try #require(PsstPTTServerRequests.wake(session, roomID: "!ptt:psst.pro"))
        #expect(request.url?.absoluteString == "https://chat.psst.pro/_psst/ptt/wake")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(body(request) == #"{"room_id":"!ptt:psst.pro"}"#)
    }

    @Test func registerAndUnregister() throws {
        let register = try #require(PsstPTTServerRequests.register(session, roomID: "!ptt:psst.pro", token: Data([0xab, 0x01]), deviceID: "DEVICE"))
        #expect(register.url?.absoluteString == "https://chat.psst.pro/_psst/ptt/register")
        #expect(body(register) == #"{"device_id":"DEVICE","room_id":"!ptt:psst.pro","token":"ab01"}"#)
        let unregister = try #require(PsstPTTServerRequests.unregister(session, roomID: "!ptt:psst.pro", deviceID: "DEVICE"))
        #expect(unregister.url?.absoluteString == "https://chat.psst.pro/_psst/ptt/unregister")
        #expect(body(unregister) == #"{"device_id":"DEVICE","room_id":"!ptt:psst.pro"}"#)
    }

    @Test func pushRuleAndCreateRoom() throws {
        let trailing = PsstPTTServerSession(homeserverURL: URL(string: "https://chat.psst.pro/")!, accessToken: "secret")
        let rule = try #require(PsstPTTServerRequests.silencePushRule(trailing, roomID: "!ptt:psst.pro"))
        #expect(rule.httpMethod == "PUT")
        #expect(rule.url?.absoluteString == "https://chat.psst.pro/_matrix/client/v3/pushrules/global/room/!ptt:psst.pro")
        #expect(body(rule) == #"{"actions":[]}"#)
        let create = try #require(PsstPTTServerRequests.createRoom(session, parentRoomID: "!parent:psst.pro"))
        #expect(create.url?.absoluteString == "https://chat.psst.pro/_matrix/client/v3/createRoom")
        #expect(body(create) == PsstPTTSpecs.createRoomJSON(parentRoomID: "!parent:psst.pro"))
        #expect(PsstPTTServerRequests.roomID(ofCreateRoomResponse: Data(#"{"room_id":"!new:psst.pro"}"#.utf8)) == "!new:psst.pro")
    }
}
