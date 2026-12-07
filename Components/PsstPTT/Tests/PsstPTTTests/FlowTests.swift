// PSST (R-2701 F): turning the walkie-talkie on / off, joining it, and the registry of hidden PTT rooms.
import Foundation
@testable import PsstPTT
import Testing

@MainActor
final class FakePTTBackend: PsstPTTBackend {
    var state: [String: String] = [:] // "<room>|<type>" → content
    var created: [String] = []
    var joined: [(String, [String])] = []
    var silenced: [String] = []
    var left: [String] = []
    var nextRoomID: String? = "!ptt:psst.pro"
    var sendSucceeds = true
    var joinSucceeds = true

    func readState(roomID: String, eventType: String) async -> String? { state["\(roomID)|\(eventType)"] }
    func sendState(roomID: String, eventType: String, contentJSON: String) async -> Bool {
        guard sendSucceeds else { return false }
        state["\(roomID)|\(eventType)"] = contentJSON
        return true
    }
    func createPTTRoom(parentRoomID: String) async -> String? {
        created.append(parentRoomID)
        return nextRoomID
    }
    func joinRoom(_ roomID: String, via: [String]) async -> Bool {
        joined.append((roomID, via))
        return joinSucceeds
    }
    func silenceRoom(_ roomID: String) async -> Bool {
        silenced.append(roomID)
        return true
    }
    func leaveRoom(_ roomID: String) async -> Bool {
        left.append(roomID)
        return true
    }
}

@MainActor
@Suite struct PTTFlowTests {
    let parent = "!group:psst.pro"
    var key: String { "\(parent)|eu.macet.psst.ptt" }

    @Test func enableCreatesTheRoomAndSetsTheState() async {
        let backend = FakePTTBackend()
        let registry = PsstPTTRoomRegistry(defaults: nil)
        let result = await PsstPTTFlows.enable(parentRoomID: parent, backend: backend, registry: registry)
        #expect(result == .success("!ptt:psst.pro"))
        #expect(backend.created == [parent])
        #expect(backend.state[key] == #"{"enabled":true,"room_id":"!ptt:psst.pro","version":1}"#)
        #expect(registry.isPTTRoom("!ptt:psst.pro"))
        #expect(registry.pttRoom(forParent: parent) == "!ptt:psst.pro")
    }

    @Test func disableLeavesTheRoomAndEnableReusesIt() async {
        let backend = FakePTTBackend()
        let registry = PsstPTTRoomRegistry(defaults: nil)
        _ = await PsstPTTFlows.enable(parentRoomID: parent, backend: backend, registry: registry)
        #expect(await PsstPTTFlows.disable(parentRoomID: parent, backend: backend))
        #expect(backend.state[key] == #"{"enabled":false,"version":1}"#)
        #expect(backend.left.isEmpty)
        backend.nextRoomID = "!other:psst.pro"
        #expect(await PsstPTTFlows.enable(parentRoomID: parent, backend: backend, registry: registry) == .success("!ptt:psst.pro"))
        #expect(backend.created == [parent]) // created once
    }

    @Test func enableWhenAlreadyOnChangesNothing() async {
        let backend = FakePTTBackend()
        backend.state[key] = #"{"enabled":true,"room_id":"!existing:psst.pro","version":1}"#
        let registry = PsstPTTRoomRegistry(defaults: nil)
        #expect(await PsstPTTFlows.enable(parentRoomID: parent, backend: backend, registry: registry) == .success("!existing:psst.pro"))
        #expect(backend.created.isEmpty)
        #expect(registry.isPTTRoom("!existing:psst.pro"))
    }

    @Test func enableFailures() async {
        let backend = FakePTTBackend()
        backend.nextRoomID = nil
        let registry = PsstPTTRoomRegistry(defaults: nil)
        #expect(await PsstPTTFlows.enable(parentRoomID: parent, backend: backend, registry: registry) == .failure(.roomCreationFailed))
        backend.nextRoomID = "!ptt:psst.pro"
        backend.sendSucceeds = false
        #expect(await PsstPTTFlows.enable(parentRoomID: parent, backend: backend, registry: registry) == .failure(.stateNotSent))
        // The created room is remembered, so the retry doesn't create a second one.
        backend.sendSucceeds = true
        #expect(await PsstPTTFlows.enable(parentRoomID: parent, backend: backend, registry: registry) == .success("!ptt:psst.pro"))
        #expect(backend.created == [parent, parent])
    }

    @Test func joinJoinsAndSilences() async {
        let backend = FakePTTBackend()
        let registry = PsstPTTRoomRegistry(defaults: nil)
        #expect(await PsstPTTFlows.join(pttRoomID: "!ptt:psst.pro", parentRoomID: "!group:example.org", backend: backend, registry: registry) == nil)
        #expect(backend.joined.first?.0 == "!ptt:psst.pro")
        #expect(backend.joined.first?.1 == ["psst.pro", "example.org"])
        #expect(backend.silenced == ["!ptt:psst.pro"])
        backend.joinSucceeds = false
        #expect(await PsstPTTFlows.join(pttRoomID: "!ptt2:psst.pro", parentRoomID: parent, backend: backend, registry: registry) == .joinFailed)
        #expect(backend.silenced == ["!ptt:psst.pro"])
    }
}

@Suite struct PTTRoomRegistryTests {
    @Test func classificationAndFiltering() {
        let registry = PsstPTTRoomRegistry(defaults: nil)
        #expect(registry.needsClassification("!a:psst.pro"))
        registry.classify("!a:psst.pro", createContentJSON: #"{"room_version":"12","type":"eu.macet.psst.ptt"}"#)
        registry.classify("!b:psst.pro", createContentJSON: #"{"room_version":"12"}"#)
        #expect(registry.isPTTRoom("!a:psst.pro") && !registry.isPTTRoom("!b:psst.pro"))
        #expect(!registry.needsClassification("!a:psst.pro") && !registry.needsClassification("!b:psst.pro"))
        #expect(registry.withoutPTTRooms(["!a:psst.pro", "!b:psst.pro", "!c:psst.pro"]) { $0 } == ["!b:psst.pro", "!c:psst.pro"])
    }

    @Test func persistsAcrossLaunches() throws {
        let suite = "psst.ptt.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        PsstPTTRoomRegistry(defaults: defaults).markPTTRoom("!ptt:psst.pro", parentRoomID: "!group:psst.pro")
        let relaunched = PsstPTTRoomRegistry(defaults: defaults)
        #expect(relaunched.isPTTRoom("!ptt:psst.pro"))
        #expect(relaunched.pttRoom(forParent: "!group:psst.pro") == "!ptt:psst.pro")
    }

    @Test func postsAChangeForNewPTTRoomsOnly() {
        let registry = PsstPTTRoomRegistry(defaults: nil)
        var count = 0
        let observer = NotificationCenter.default.addObserver(forName: PsstPTTRoomRegistry.didChangeNotification, object: registry, queue: nil) { _ in count += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        registry.markPTTRoom("!ptt:psst.pro")
        registry.markPTTRoom("!ptt:psst.pro", parentRoomID: "!group:psst.pro")
        registry.classify("!x:psst.pro", createContentJSON: "{}")
        #expect(count == 1)
    }
}
