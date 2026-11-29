import Foundation
@testable import PsstHistory
import Testing

/// A fake homeserver for the client-server calls used by the clear.
final class FakeHomeserver: HistoryHTTPTransport, @unchecked Sendable {
    let me = "@ja:psst.pro"
    let room = "!dm:psst.pro"
    private let lock = NSLock()
    private(set) var requests: [URLRequest] = []
    var roomMarker: String?
    var index: String?
    var redactCalls = 0
    var redacted: [String] = []
    var offline = false

    func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    func event(_ id: String, _ sender: String, ts: UInt64, type: String = "m.room.encrypted", state: Bool = false) -> [String: Any] {
        var event: [String: Any] = ["event_id": id, "sender": sender, "type": type, "origin_server_ts": ts, "content": ["ciphertext": "x"]]
        if state { event["state_key"] = "" }
        return event
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        if offline { throw URLError(.notConnectedToInternet) }
        return lock.withLock { handle(request) }
    }

    private func handle(_ request: URLRequest) -> (Data, Int) {
        requests.append(request)
        let url = request.url!
        let path = url.path
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let method = request.httpMethod ?? "GET"
        if path.hasSuffix("/messages") {
            let from = query.first { $0.name == "from" }?.value
            let limit = query.first { $0.name == "limit" }?.value
            if limit == "1" { return (json(["chunk": [event("$latest", "@mama:psst.pro", ts: 3000)], "end": "t0"]), 200) }
            if from == nil {
                return (json(["chunk": [event("$latest", "@mama:psst.pro", ts: 3000), event("$m2", me, ts: 2000),
                                        event("$name", me, ts: 1500, type: "m.room.name", state: true)], "end": "t1"]), 200)
            }
            if from == "t1" {
                return (json(["chunk": [event("$m1", me, ts: 1000), event("$t1", "@mama:psst.pro", ts: 900)], "end": "t2"]), 200)
            }
            return (json(["chunk": [], "start": "t2"]), 200)
        }
        if path.contains("/rooms/") && path.contains("/account_data/") {
            if method == "PUT" { roomMarker = String(data: request.httpBody ?? Data(), encoding: .utf8); return (json([:]), 200) }
            return roomMarker.map { (Data($0.utf8), 200) } ?? (json(["errcode": "M_NOT_FOUND"]), 404)
        }
        if path.contains("/account_data/") {
            if method == "PUT" { index = String(data: request.httpBody ?? Data(), encoding: .utf8); return (json([:]), 200) }
            return index.map { (Data($0.utf8), 200) } ?? (json(["errcode": "M_NOT_FOUND"]), 404)
        }
        if path.contains("/redact/") {
            redactCalls += 1
            if redactCalls == 2 { return (json(["errcode": "M_LIMIT_EXCEEDED", "retry_after_ms": 1500]), 429) }
            let eventID = url.pathComponents[url.pathComponents.count - 2]
            if eventID == "$t1" { return (json(["errcode": "M_FORBIDDEN"]), 403) }
            redacted.append(eventID)
            return (json(["event_id": "$r\(redactCalls)"]), 200)
        }
        return (json(["errcode": "M_UNRECOGNIZED"]), 400)
    }
}

@Suite struct ClearServiceTests {
    func make(_ server: FakeHomeserver, sleeps: Locked<[UInt64]>) -> (HistoryClearService, HistoryCutoffStore, HistoryRedactionJobStore) {
        let store = HistoryCutoffStore(defaults: nil)
        let jobs = HistoryRedactionJobStore(defaults: nil)
        let api = MatrixHistoryServer(session: { HistoryServerSession(homeserverURL: URL(string: "https://chat.psst.pro")!, accessToken: "tok", userID: server.me) },
                                      transport: server)
        let service = HistoryClearService(server: api, ownUserID: server.me, store: store, jobs: jobs, batchPause: 250,
                                          sleep: { ms in sleeps.mutate { $0.append(ms) } })
        return (service, store, jobs)
    }

    @Test func clearForMeWritesMarkerWithServerTimestampAndIndex() async throws {
        let server = FakeHomeserver()
        let sleeps = Locked<[UInt64]>([])
        let (service, store, _) = make(server, sleeps: sleeps)
        let marker = try await service.clearForMe(roomID: server.room)
        #expect(marker == HistoryClearedMarker(clearedBeforeTimestamp: 3000, clearedBeforeEventID: "$latest"))
        #expect(HistoryClearedMarker.parse(server.roomMarker) == marker)
        #expect(HistoryClearedIndex.parse(server.index).rooms[server.room] == marker)
        #expect(store.marker(for: server.room) == marker)
        // Room account data path, percent-encoded IDs, bearer token; no message content anywhere.
        let put = try #require(server.requests.first { $0.httpMethod == "PUT" })
        #expect(put.url?.absoluteString == "https://chat.psst.pro/_matrix/client/v3/user/@ja:psst.pro/rooms/!dm:psst.pro/account_data/eu.macet.psst.history_cleared")
        #expect(put.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(server.roomMarker?.contains("ciphertext") == false)
    }

    @Test func olderMarkerOnServerDoesNotMoveTheCutoffBack() async throws {
        let server = FakeHomeserver()
        server.roomMarker = HistoryClearedMarker(clearedBeforeTimestamp: 9000, clearedBeforeEventID: "$later").json
        let (service, store, _) = make(server, sleeps: Locked([]))
        try await service.clearForMe(roomID: server.room)
        #expect(store.marker(for: server.room)?.clearedBeforeTimestamp == 9000)
        #expect(HistoryClearedMarker.parse(server.roomMarker)?.clearedBeforeTimestamp == 9000)
    }

    @Test func clearForEveryoneRedactsWithRateLimitAndPermission() async throws {
        let server = FakeHomeserver()
        let sleeps = Locked<[UInt64]>([])
        let (service, store, jobs) = make(server, sleeps: sleeps)
        let updates = Locked<[HistoryRedactionProgress]>([])
        let result = try await service.clearForEveryone(roomID: server.room, scope: RedactionScope(ownMessages: true, others: .included)) { progress in
            updates.mutate { $0.append(progress) }
        }
        // Planned newest first: $latest (theirs), $m2, $m1, $t1 — the state event is skipped. $t1 is refused (403).
        #expect(server.redacted == ["$latest", "$m2", "$m1"])
        #expect(result.total == 4 && result.done == 3 && result.failed == 1 && result.phase == .finished)
        #expect(sleeps.value.contains(1500)) // waited what the server asked for
        #expect(updates.value.contains { $0.phase == .waitingForServer(seconds: 2) })
        #expect(updates.value.contains { $0.phase == .scanning(seen: 5) })
        #expect(store.marker(for: server.room)?.clearedBeforeTimestamp == 3000)
        #expect(jobs.pending.isEmpty)
    }

    @Test func batchesArePaused() async throws {
        let server = FakeHomeserver()
        let sleeps = Locked<[UInt64]>([])
        let store = HistoryCutoffStore(defaults: nil)
        let api = MatrixHistoryServer(session: { HistoryServerSession(homeserverURL: URL(string: "https://chat.psst.pro")!, accessToken: "t", userID: server.me) },
                                      transport: server)
        // Batch size 20 by default; four events = one batch → no pause; the pause appears from the second batch on.
        let service = HistoryClearService(server: api, ownUserID: server.me, store: store, jobs: HistoryRedactionJobStore(defaults: nil),
                                          batchPause: 777, sleep: { ms in sleeps.mutate { $0.append(ms) } })
        _ = try await service.run(HistoryRedactionJob(roomID: server.room, cutoff: 3000, includeOthers: false, ownMessages: true)) { _ in }
        #expect(!sleeps.value.contains(777))
        #expect(server.redacted == ["$m2", "$m1"])
    }

    @Test func offlineFailsWithoutLocalChange() async {
        let server = FakeHomeserver()
        server.offline = true
        let (service, store, _) = make(server, sleeps: Locked([]))
        await #expect(throws: HistoryClearError.offline) { try await service.clearForMe(roomID: server.room) }
        #expect(store.marker(for: server.room) == nil)
    }

    @Test func refreshAppliesRoomMarkerAndIndex() async {
        let server = FakeHomeserver()
        server.roomMarker = HistoryClearedMarker(clearedBeforeTimestamp: 42, clearedBeforeEventID: nil).json
        var index = HistoryClearedIndex()
        index.record(roomID: "!other:psst.pro", marker: .init(clearedBeforeTimestamp: 7, clearedBeforeEventID: nil))
        server.index = index.json
        let (service, store, _) = make(server, sleeps: Locked([]))
        await service.refresh(roomID: server.room)
        await service.refreshIndex()
        #expect(store.marker(for: server.room)?.clearedBeforeTimestamp == 42)
        #expect(store.marker(for: "!other:psst.pro")?.clearedBeforeTimestamp == 7)
    }

    @Test func jobsPersist() throws {
        let suite = "psst-history-jobs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let job = HistoryRedactionJob(roomID: "!r", cutoff: 5, includeOthers: true, ownMessages: true)
        HistoryRedactionJobStore(defaults: defaults).save(job)
        #expect(HistoryRedactionJobStore(defaults: defaults).pending == [job])
        HistoryRedactionJobStore(defaults: defaults).remove(roomID: "!r")
        #expect(HistoryRedactionJobStore(defaults: defaults).pending.isEmpty)
    }
}

@Suite @MainActor struct ClearHistoryModelTests {
    @Test func onlyMeRunsAtOnceEveryoneAsksFirst() async throws {
        let calls = Locked<[String]>([])
        let model = ClearHistoryModel(roomID: "!r", roomName: "Mama", otherName: "Mama", scope: RedactionScope(ownMessages: true, others: .included),
                                      actions: ClearHistoryActions(clearForMe: { calls.mutate { $0.append("me") } },
                                                                   clearForEveryone: { progress in
                                                                       calls.mutate { $0.append("everyone") }
                                                                       return HistoryRedactionProgress(phase: .finished, total: 3, done: 3)
                                                                   }))
        model.confirm()
        for _ in 0..<50 where model.phase != .finishedOnlyMe { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.phase == .finishedOnlyMe)

        model.choice = .everyone
        model.confirm()
        #expect(model.isConfirmingEveryone)
        #expect(calls.value == ["me"])
        model.confirmEveryone()
        for _ in 0..<50 where !(model.resultText.contains("3")) { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(calls.value == ["me", "everyone"])
        #expect(model.phase == .finishedEveryone(HistoryRedactionProgress(phase: .finished, total: 3, done: 3)))
    }

    @Test func dialogTellsTheTruthAboutPermissions() {
        func model(_ others: RedactionScope.Others, own: Bool = true) -> ClearHistoryModel {
            ClearHistoryModel(roomID: "!r", roomName: "Mama", otherName: "Mama", scope: RedactionScope(ownMessages: own, others: others),
                              actions: ClearHistoryActions(clearForMe: {}, clearForEveryone: { _ in HistoryRedactionProgress(phase: .finished) }))
        }
        #expect(model(.included).everyoneDescription == historyTr("history_everyone_both", "Mama"))
        let limited = model(.notPermitted(ownLevel: 0, requiredLevel: 50)).everyoneDescription
        #expect(limited.contains("0") && limited.contains("50"))
        #expect(!model(.notOneToOne, own: false).canClearForEveryone)
    }
}
