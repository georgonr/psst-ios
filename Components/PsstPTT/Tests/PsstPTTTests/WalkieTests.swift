// PSST (R-2701-UX A0, A2): the walkie room marker, the createRoom bodies (exact JSON of the spec), the list filter and
// order, the row texts, the 1:1 reuse rule, and the two-step creation.
import Foundation
@testable import PsstPTT
import PsstRooms
import Testing

@Suite struct WalkieCodecTests {
    @Test func marker() {
        #expect(PsstWalkieMarker(kind: .direct).json == #"{"kind":"direct","version":1}"#)
        #expect(PsstWalkieMarker(kind: .group).json == #"{"kind":"group","version":1}"#)
        #expect(PsstWalkieMarker(kind: .community).json == #"{"kind":"community","version":1}"#)
        #expect(PsstWalkieMarker(json: #"{"kind":"group","version":1}"#) == PsstWalkieMarker(kind: .group))
        #expect(PsstWalkieMarker(json: #"{"kind":"community","version":2,"extra":true}"#) == PsstWalkieMarker(kind: .community, version: 2))
        #expect(PsstWalkieMarker(json: #"{"kind":"radio","version":1}"#) == nil)
        #expect(PsstWalkieMarker(json: "{}") == nil)
        #expect(PsstWalkieMarker(json: nil) == nil)
        #expect(PsstPTTEventType.walkie == "eu.macet.psst.walkie")
    }

    /// The spec text, parsed, must equal what goes out; the wire string is compact with sorted keys.
    static func same(_ json: String?, _ spec: String) -> Bool {
        guard let json, let a = PsstJSON.object(json), let b = PsstJSON.object(spec) else { return false }
        return NSDictionary(dictionary: a).isEqual(to: b)
    }

    @Test func directBody() {
        let json = PsstWalkieCreateRequest.direct(userID: "@ana:psst.pro").createRoomJSON
        let spec = """
        {"preset":"trusted_private_chat","is_direct":true,"invite":["@ana:psst.pro"],"visibility":"private",
         "initial_state":[{"type":"m.room.encryption","state_key":"","content":{"algorithm":"m.megolm.v1.aes-sha2"}},
                          {"type":"eu.macet.psst.walkie","state_key":"","content":{"kind":"direct","version":1}}]}
        """
        #expect(Self.same(json, spec))
        #expect(json == #"{"initial_state":[{"content":{"algorithm":"m.megolm.v1.aes-sha2"},"state_key":"","type":"m.room.encryption"},{"content":{"kind":"direct","version":1},"state_key":"","type":"eu.macet.psst.walkie"}],"invite":["@ana:psst.pro"],"is_direct":true,"preset":"trusted_private_chat","visibility":"private"}"#)
    }

    @Test func groupBody() {
        let json = PsstWalkieCreateRequest.group(name: " Hasiči ", invite: ["@ana:psst.pro", "@ben:psst.pro"]).createRoomJSON
        let spec = """
        {"preset":"private_chat","name":"Hasiči","invite":["@ana:psst.pro","@ben:psst.pro"],"visibility":"private",
         "initial_state":[{"type":"m.room.encryption","state_key":"","content":{"algorithm":"m.megolm.v1.aes-sha2"}},
                          {"type":"eu.macet.psst.walkie","state_key":"","content":{"kind":"group","version":1}}]}
        """
        #expect(Self.same(json, spec))
        #expect(json == #"{"initial_state":[{"content":{"algorithm":"m.megolm.v1.aes-sha2"},"state_key":"","type":"m.room.encryption"},{"content":{"kind":"group","version":1},"state_key":"","type":"eu.macet.psst.walkie"}],"invite":["@ana:psst.pro","@ben:psst.pro"],"name":"Hasiči","preset":"private_chat","visibility":"private"}"#)
    }

    @Test func communityBody() {
        let json = PsstWalkieCreateRequest.communityRoom(name: "Vysielačka", spaceID: "!space:psst.pro").createRoomJSON
        let spec = """
        {"name":"Vysielačka","visibility":"private",
         "initial_state":[{"type":"m.room.encryption","state_key":"","content":{"algorithm":"m.megolm.v1.aes-sha2"}},
                          {"type":"eu.macet.psst.walkie","state_key":"","content":{"kind":"community","version":1}},
                          {"type":"m.room.join_rules","state_key":"","content":{"allow":[{"room_id":"!space:psst.pro","type":"m.room_membership"}],"join_rule":"restricted"}},
                          {"type":"m.space.parent","state_key":"!space:psst.pro","content":{"canonical":true,"via":["psst.pro"]}}]}
        """
        #expect(Self.same(json, spec))
        #expect(json == #"{"initial_state":[{"content":{"algorithm":"m.megolm.v1.aes-sha2"},"state_key":"","type":"m.room.encryption"},{"content":{"kind":"community","version":1},"state_key":"","type":"eu.macet.psst.walkie"},{"content":{"allow":[{"room_id":"!space:psst.pro","type":"m.room_membership"}],"join_rule":"restricted"},"state_key":"","type":"m.room.join_rules"},{"content":{"canonical":true,"via":["psst.pro"]},"state_key":"!space:psst.pro","type":"m.space.parent"}],"name":"Vysielačka","visibility":"private"}"#)
        #expect(PsstWalkieSpecs.spaceChildJSON(via: ["psst.pro"]) == #"{"via":["psst.pro"]}"#)
        #expect(PsstWalkieCreateRequest.existingRoom(roomID: "!g:psst.pro").createRoomJSON == nil)
    }

    @Test func directAccountData() {
        let current: [String: Any] = ["@ana:psst.pro": ["!a:psst.pro"], "@ben:psst.pro": ["!b:psst.pro"]]
        let updated = PsstWalkieSpecs.directAccountData(current, adding: "!w:psst.pro", for: "@ana:psst.pro")
        #expect(updated["@ana:psst.pro"] as? [String] == ["!a:psst.pro", "!w:psst.pro"])
        #expect(updated["@ben:psst.pro"] as? [String] == ["!b:psst.pro"])
        let again = PsstWalkieSpecs.directAccountData(updated, adding: "!w:psst.pro", for: "@ana:psst.pro")
        #expect(again["@ana:psst.pro"] as? [String] == ["!a:psst.pro", "!w:psst.pro"])
        #expect(PsstWalkieSpecs.directAccountData(nil, adding: "!w:psst.pro", for: "@c:psst.pro")["@c:psst.pro"] as? [String] == ["!w:psst.pro"])
    }
}

@Suite struct WalkieListTests {
    let on = PsstPTTParentState.on(roomID: "!ptt:psst.pro")
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func filter() {
        let rooms = [
            PsstWalkieRoomInput(roomID: "!on", name: "On", parent: on),
            PsstWalkieRoomInput(roomID: "!off", name: "Off", parent: .off),
            PsstWalkieRoomInput(roomID: "!none", name: "None"),
            PsstWalkieRoomInput(roomID: "!markerOnly", name: "Marker", marker: PsstWalkieMarker(kind: .group)),
            PsstWalkieRoomInput(roomID: "!ptt", name: "PTT", parent: on, isPTTRoom: true),
            PsstWalkieRoomInput(roomID: "!invite", name: "Invite", isInvite: true, marker: PsstWalkieMarker(kind: .direct)),
            PsstWalkieRoomInput(roomID: "!inviteOther", name: "Other invite", isInvite: true)
        ]
        #expect(PsstWalkieList.rows(rooms).map(\.roomID) == ["!invite", "!on"])
    }

    @Test func order() {
        let rooms = [
            PsstWalkieRoomInput(roomID: "!old", name: "Old", parent: on, lastActivity: now.addingTimeInterval(-100), connectedUserIDs: []),
            PsstWalkieRoomInput(roomID: "!new", name: "New", parent: on, lastActivity: now),
            PsstWalkieRoomInput(roomID: "!busy", name: "Busy", parent: on, lastActivity: now.addingTimeInterval(-500), connectedUserIDs: ["@ana:psst.pro"]),
            PsstWalkieRoomInput(roomID: "!mine", name: "Mine", parent: on, lastActivity: now.addingTimeInterval(-900),
                                connectedUserIDs: ["@me:psst.pro"], isMeConnected: true),
            PsstWalkieRoomInput(roomID: "!b", name: "B", parent: on),
            PsstWalkieRoomInput(roomID: "!a", name: "a", parent: on),
            PsstWalkieRoomInput(roomID: "!inv", name: "Inv", isInvite: true, marker: PsstWalkieMarker(kind: .group))
        ]
        #expect(PsstWalkieList.rows(rooms).map(\.roomID) == ["!inv", "!mine", "!busy", "!new", "!old", "!a", "!b"])
    }

    @Test func subtitles() {
        let names = ["@ana:psst.pro": "Ana", "@ben:psst.pro": "Ben"]
        let name: (String) -> String = { names[$0] ?? $0 }
        let base = PsstWalkieRoomInput(roomID: "!r", name: "R", parent: on)
        #expect(PsstWalkieList.subtitle(base, name: name) == nil) // PTT room not joined: no live status

        var nobody = base
        nobody.connectedUserIDs = []
        #expect(PsstWalkieList.subtitle(nobody, name: name)?.text == pttTr("walkie_nobody_connected"))

        var two = base
        two.connectedUserIDs = ["@ana:psst.pro", "@ben:psst.pro", "@ana:psst.pro"]
        #expect(PsstWalkieList.subtitle(two, name: name)?.text == pttTr("walkie_connected_names", "Ana, Ben"))
        #expect(PsstWalkieList.subtitle(two, name: name)?.isHighlighted == false)

        var talking = two
        talking.speakerUserID = "@ben:psst.pro"
        #expect(PsstWalkieList.subtitle(talking, name: name)?.text == pttTr("walkie_speaking", "Ben"))
        #expect(PsstWalkieList.subtitle(talking, name: name)?.isHighlighted == true)
    }

    @Test func reuseRule() {
        let me = "@me:psst.pro", ana = "@ana:psst.pro"
        let candidates = [
            PsstWalkieList.DirectCandidate(roomID: "!plainDM", marker: nil, memberIDs: [me, ana]),
            PsstWalkieList.DirectCandidate(roomID: "!group", marker: PsstWalkieMarker(kind: .group), memberIDs: [me, ana]),
            PsstWalkieList.DirectCandidate(roomID: "!three", marker: PsstWalkieMarker(kind: .direct), memberIDs: [me, ana, "@ben:psst.pro"]),
            PsstWalkieList.DirectCandidate(roomID: "!walkie", marker: PsstWalkieMarker(kind: .direct), memberIDs: [me, ana])
        ]
        #expect(PsstWalkieList.reusableDirectRoom(with: ana, ownUserID: me, candidates: candidates) == "!walkie")
        #expect(PsstWalkieList.reusableDirectRoom(with: "@ben:psst.pro", ownUserID: me, candidates: candidates) == nil)
        // An invited (not yet joined) partner counts, and the own user may be missing from the list.
        let invited = [PsstWalkieList.DirectCandidate(roomID: "!inv", marker: PsstWalkieMarker(kind: .direct), memberIDs: [ana])]
        #expect(PsstWalkieList.reusableDirectRoom(with: ana, ownUserID: me, candidates: invited) == "!inv")
    }

    @Test func setupCompletion() {
        let marker = PsstWalkieMarker(kind: .group)
        #expect(PsstWalkieList.needsSetupCompletion(marker: marker, parent: nil, canChangeState: true))
        #expect(!PsstWalkieList.needsSetupCompletion(marker: marker, parent: nil, canChangeState: false))
        #expect(!PsstWalkieList.needsSetupCompletion(marker: marker, parent: .off, canChangeState: true))
        #expect(!PsstWalkieList.needsSetupCompletion(marker: nil, parent: nil, canChangeState: true))
    }

    @MainActor
    @Test func roomStateLine() {
        let model = PsstWalkieRoomModel(roomID: "!r", roomName: "R")
        #expect(model.stateLine.text == pttTr("walkie_not_connected"))
        model.connection = .connected
        #expect(model.stateLine.text == pttTr("walkie_free") && model.stateLine.style == .neutral)
        model.floor = .speaking(userID: "@ana:psst.pro")
        model.speakerName = "Ana"
        #expect(model.stateLine.text == pttTr("walkie_speaking", "Ana") && model.stateLine.style == .accent)
        model.floor = .transmitting
        #expect(model.stateLine.text == pttTr("ptt_transmitting") && model.stateLine.style == .strong)
    }
}

@MainActor
final class FakeWalkieBackend: PsstWalkieBackend {
    let ownUserID = "@me:psst.pro"
    var bodies: [String] = []
    var direct: [(String, String)] = []
    var states: [(String, String, String, String)] = []
    var candidates: [PsstWalkieList.DirectCandidate] = []
    var nextRoomID: String? = "!w:psst.pro"

    func createRoom(bodyJSON: String) async -> String? {
        bodies.append(bodyJSON)
        return nextRoomID
    }
    func markDirect(roomID: String, userID: String) async -> Bool {
        direct.append((roomID, userID))
        return true
    }
    func sendState(roomID: String, eventType: String, stateKey: String, contentJSON: String) async -> Bool {
        states.append((roomID, eventType, stateKey, contentJSON))
        return true
    }
    func directCandidates(with userID: String) async -> [PsstWalkieList.DirectCandidate] { candidates }
}

@MainActor
@Suite struct WalkieFlowTests {
    @Test func directCreatesMarksDirectAndEnables() async {
        let backend = FakeWalkieBackend(), ptt = FakePTTBackend()
        let result = await PsstWalkieFlows.create(.direct(userID: "@ana:psst.pro"), backend: backend, pttBackend: ptt,
                                                  registry: PsstPTTRoomRegistry(defaults: nil))
        #expect(result == .success(PsstWalkieCreateResult(roomID: "!w:psst.pro", isEnabled: true)))
        #expect(backend.bodies == [PsstWalkieCreateRequest.direct(userID: "@ana:psst.pro").createRoomJSON!])
        #expect(backend.direct.map(\.0) == ["!w:psst.pro"] && backend.direct.map(\.1) == ["@ana:psst.pro"])
        #expect(ptt.created == ["!w:psst.pro"])
        #expect(ptt.state["!w:psst.pro|eu.macet.psst.ptt"] == #"{"enabled":true,"room_id":"!ptt:psst.pro","version":1}"#)
    }

    @Test func directReusesAnExistingWalkie() async {
        let backend = FakeWalkieBackend(), ptt = FakePTTBackend()
        backend.candidates = [.init(roomID: "!old:psst.pro", marker: PsstWalkieMarker(kind: .direct), memberIDs: ["@me:psst.pro", "@ana:psst.pro"])]
        ptt.state["!old:psst.pro|eu.macet.psst.ptt"] = #"{"enabled":true,"room_id":"!p:psst.pro","version":1}"#
        let result = await PsstWalkieFlows.create(.direct(userID: "@ana:psst.pro"), backend: backend, pttBackend: ptt,
                                                  registry: PsstPTTRoomRegistry(defaults: nil))
        #expect(result == .success(PsstWalkieCreateResult(roomID: "!old:psst.pro", isEnabled: true, isReused: true)))
        #expect(backend.bodies.isEmpty && ptt.created.isEmpty)
    }

    @Test func communityRoomAddsTheSpaceChild() async {
        let backend = FakeWalkieBackend(), ptt = FakePTTBackend()
        let result = await PsstWalkieFlows.create(.communityRoom(name: "Vysielačka", spaceID: "!s:psst.pro"), backend: backend,
                                                  pttBackend: ptt, registry: PsstPTTRoomRegistry(defaults: nil))
        #expect(result == .success(PsstWalkieCreateResult(roomID: "!w:psst.pro", isEnabled: true)))
        #expect(backend.states.count == 1)
        #expect(backend.states.first?.0 == "!s:psst.pro" && backend.states.first?.1 == "m.space.child")
        #expect(backend.states.first?.2 == "!w:psst.pro" && backend.states.first?.3 == #"{"via":["psst.pro"]}"#)
    }

    @Test func stepTwoFailureKeepsTheRoomAndIsFinishedLater() async {
        let backend = FakeWalkieBackend(), ptt = FakePTTBackend()
        let registry = PsstPTTRoomRegistry(defaults: nil)
        ptt.nextRoomID = nil // the PTT room can't be created
        let result = await PsstWalkieFlows.create(.group(name: "G", invite: ["@ana:psst.pro"]), backend: backend, pttBackend: ptt, registry: registry)
        #expect(result == .success(PsstWalkieCreateResult(roomID: "!w:psst.pro", isEnabled: false)))

        // Opening the room later: the marker without eu.macet.psst.ptt means "finish setup".
        ptt.state["!w:psst.pro|eu.macet.psst.walkie"] = #"{"kind":"group","version":1}"#
        ptt.nextRoomID = "!ptt:psst.pro"
        #expect(await PsstWalkieFlows.finishSetupIfNeeded(roomID: "!w:psst.pro", backend: ptt, registry: registry))
        #expect(ptt.state["!w:psst.pro|eu.macet.psst.ptt"] == #"{"enabled":true,"room_id":"!ptt:psst.pro","version":1}"#)
    }

    @Test func finishSetupLeavesRoomsTurnedOffOrWithoutMarker() async {
        let ptt = FakePTTBackend()
        let registry = PsstPTTRoomRegistry(defaults: nil)
        ptt.state["!off|eu.macet.psst.walkie"] = #"{"kind":"group","version":1}"#
        ptt.state["!off|eu.macet.psst.ptt"] = #"{"enabled":false,"version":1}"#
        #expect(await !PsstWalkieFlows.finishSetupIfNeeded(roomID: "!off", backend: ptt, registry: registry))
        #expect(await !PsstWalkieFlows.finishSetupIfNeeded(roomID: "!plain", backend: ptt, registry: registry))
        #expect(ptt.created.isEmpty)
    }

    @Test func existingRoomOnlyEnables() async {
        let backend = FakeWalkieBackend(), ptt = FakePTTBackend()
        let result = await PsstWalkieFlows.create(.existingRoom(roomID: "!g:psst.pro"), backend: backend, pttBackend: ptt,
                                                  registry: PsstPTTRoomRegistry(defaults: nil))
        #expect(result == .success(PsstWalkieCreateResult(roomID: "!g:psst.pro", isEnabled: true)))
        #expect(backend.bodies.isEmpty)
        #expect(ptt.state["!g:psst.pro|eu.macet.psst.walkie"] == nil)
    }
}

@Suite struct WalkieRequestTests {
    let session = PsstPTTServerSession(homeserverURL: URL(string: "https://chat.psst.pro")!, accessToken: "t")

    @Test func requests() throws {
        let body = try #require(PsstWalkieCreateRequest.direct(userID: "@ana:psst.pro").createRoomJSON)
        let create = try #require(PsstPTTServerRequests.createRoom(session, bodyJSON: body))
        #expect(create.httpMethod == "POST" && create.url?.absoluteString == "https://chat.psst.pro/_matrix/client/v3/createRoom")
        #expect(create.httpBody == Data(body.utf8))
        let get = try #require(PsstPTTServerRequests.accountData(session, userID: "@me:psst.pro", type: "m.direct"))
        #expect(get.httpMethod == "GET" && get.httpBody == nil)
        #expect(get.url?.absoluteString == "https://chat.psst.pro/_matrix/client/v3/user/@me:psst.pro/account_data/m.direct")
        let put = try #require(PsstPTTServerRequests.setAccountData(session, userID: "@me:psst.pro", type: "m.direct", contentJSON: "{}"))
        #expect(put.httpMethod == "PUT" && put.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }
}
