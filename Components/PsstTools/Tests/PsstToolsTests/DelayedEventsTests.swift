import Foundation
@testable import PsstTools
import Testing

let session = PsstServerSession(homeserverURL: URL(string: "https://chat.psst.pro")!, accessToken: "syt_token")

@Suite struct DelayedEventsAPITests {
    @Test func sendRequest() throws {
        let request = try #require(DelayedEventsAPI.sendRequest(session: session, roomID: "!abc:psst.pro", transactionID: "t/1",
                                                                content: DelayedEventsAPI.textContent(body: "Ahoj ľudia"),
                                                                delayMilliseconds: 90_000))
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.absoluteString == "https://chat.psst.pro/_matrix/client/v3/rooms/!abc:psst.pro/send/m.room.message/t%2F1?org.matrix.msc4140.delay=90000")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer syt_token")
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])
        #expect(body == ["msgtype": "m.text", "body": "Ahoj ľudia"])
        #expect(DelayedEventsAPI.sendRequest(session: session, roomID: "!a", transactionID: "t", content: [:], delayMilliseconds: 0) == nil)
    }

    @Test func homeserverWithPathPrefix() throws {
        let prefixed = PsstServerSession(homeserverURL: URL(string: "https://example.org/matrix/")!, accessToken: "x")
        let request = try #require(DelayedEventsAPI.listRequest(session: prefixed))
        #expect(request.url?.absoluteString == "https://example.org/matrix/_matrix/client/unstable/org.matrix.msc4140/delayed_events")
        #expect(request.httpMethod == "GET")
    }

    @Test func parseDelayID() throws {
        #expect(try DelayedEventsAPI.parseDelayID(Data(#"{"delay_id":"syd_abc"}"#.utf8)) == "syd_abc")
        #expect(throws: DelayedEventsAPI.ParseError.self) { try DelayedEventsAPI.parseDelayID(Data("{}".utf8)) }
        #expect(throws: DelayedEventsAPI.ParseError.self) { try DelayedEventsAPI.parseDelayID(Data("x".utf8)) }
    }

    @Test func parseListBothShapes() throws {
        let original = Data(#"{"delayed_events":[{"delay_id":"d1","room_id":"!r:psst.pro","type":"m.room.message","delay":60000,"running_since":1700000000000,"content":{"body":"x"}},{"room_id":"no id"}],"next_batch":"n2"}"#.utf8)
        let parsed = try DelayedEventsAPI.parseList(original)
        #expect(parsed.events.count == 1)
        #expect(parsed.events[0].delayID == "d1" && parsed.events[0].roomID == "!r:psst.pro")
        #expect(parsed.events[0].dueDate == Date(timeIntervalSince1970: 1_700_000_060))
        #expect(parsed.nextBatch == "n2")
        let newer = try DelayedEventsAPI.parseList(Data(#"{"scheduled":[{"delay_id":"d2"}]}"#.utf8))
        #expect(newer.events.map(\.delayID) == ["d2"] && newer.nextBatch == nil)
    }

    @Test func updateRequest() throws {
        let request = try #require(DelayedEventsAPI.updateRequest(session: session, delayID: "syd_1", action: .cancel))
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/syd_1")
        #expect(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String] == ["action": "cancel"])
        let send = try #require(DelayedEventsAPI.updateRequest(session: session, delayID: "syd_1", action: .send))
        #expect(try JSONSerialization.jsonObject(with: send.httpBody!) as? [String: String] == ["action": "send"])
    }

    @Test func versionsSupport() {
        #expect(DelayedEventsAPI.supportsDelayedEvents(versionsJSON: Data(#"{"versions":["v1.11"],"unstable_features":{"org.matrix.msc4140":true}}"#.utf8)))
        #expect(!DelayedEventsAPI.supportsDelayedEvents(versionsJSON: Data(#"{"unstable_features":{"org.matrix.msc4140":false}}"#.utf8)))
        #expect(!DelayedEventsAPI.supportsDelayedEvents(versionsJSON: Data(#"{"versions":[]}"#.utf8)))
    }

    @Test func matrixErrorBody() {
        let error = MatrixErrorBody(status: 400, data: Data(#"{"errcode":"M_MAX_DELAY_EXCEEDED","error":"too long"}"#.utf8))
        #expect(error.errcode == "M_MAX_DELAY_EXCEEDED" && error.message == "too long" && error.status == 400)
    }
}

/// Records requests and answers like a small MSC4140 server.
final class FakeDelayedServer: HTTPTransport, @unchecked Sendable {
    let lock = NSLock()
    var requests: [URLRequest] = []
    var waiting: [String] = []
    var counter = 0
    var rejectSends = false

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        lock.withLock {
            requests.append(request)
            let path = request.url?.path ?? ""
            switch request.httpMethod {
            case "PUT":
                if rejectSends { return (Data(#"{"errcode":"M_MAX_DELAY_EXCEEDED"}"#.utf8), 400) }
                counter += 1
                waiting.append("d\(counter)")
                return (Data(#"{"delay_id":"d\#(counter)"}"#.utf8), 200)
            case "POST":
                waiting.removeAll { path.hasSuffix("/" + $0) }
                return (Data("{}".utf8), 200)
            default:
                if path.hasSuffix("/versions") { return (Data(#"{"unstable_features":{"org.matrix.msc4140":true}}"#.utf8), 200) }
                let list = waiting.map { #"{"delay_id":"\#($0)"}"# }.joined(separator: ",")
                return (Data(#"{"delayed_events":[\#(list)]}"#.utf8), 200)
            }
        }
    }

    var puts: [URLRequest] { lock.withLock { requests.filter { $0.httpMethod == "PUT" } } }
    var posts: [URLRequest] { lock.withLock { requests.filter { $0.httpMethod == "POST" } } }
}

final class RecordingNotifier: ScheduleNotifying, @unchecked Sendable {
    let lock = NSLock()
    var scheduled: [UUID: Date] = [:]
    var cancelled: [UUID] = []
    func requestAuthorization() {}
    func schedule(id: UUID, at date: Date) { lock.withLock { scheduled[id] = date } }
    func cancel(id: UUID) { lock.withLock { cancelled.append(id); scheduled[id] = nil } }
}

@MainActor
final class Clock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@MainActor
@Suite struct ScheduledMessagesEngineTests {
    let account = "@ja:psst.pro"

    @Test func deviceModeSendsWhenDueAndAdvancesRepeats() async throws {
        let clock = Clock(date(2026, 3, 27, 8))
        let notifier = RecordingNotifier()
        var sent: [String] = []
        let engine = ScheduledMessagesEngine(accountID: account, store: ScheduledMessageStore(url: nil), notifier: notifier,
                                             delayedEvents: nil, calendar: bratislava, now: { clock.now },
                                             sendNow: { _, body in sent.append(body); return true })
        let message = try await engine.schedule(roomID: "!r", roomName: "R", body: "Dobré ráno", date: date(2026, 3, 27, 9),
                                          repeat: .daily, mode: .device).get()
        #expect(notifier.scheduled[message.id] == date(2026, 3, 27, 9).addingTimeInterval(ScheduledMessagesEngine.notificationGrace))
        await engine.tick()
        #expect(sent.isEmpty)

        clock.now = date(2026, 3, 27, 9, 0)
        await engine.tick()
        #expect(sent == ["Dobré ráno"])
        let next = try #require(engine.messages.first?.nextDate(calendar: bratislava))
        #expect(wallClock(next) == DateComponents(year: 2026, month: 3, day: 28, hour: 9, minute: 0))
        #expect(notifier.scheduled[message.id] == next.addingTimeInterval(ScheduledMessagesEngine.notificationGrace))

        // App closed for three days: one message, then the next future occurrence (no burst).
        clock.now = date(2026, 3, 31, 12)
        await engine.tick()
        #expect(sent.count == 2)
        #expect(wallClock(try #require(engine.messages.first?.nextDate(calendar: bratislava))).day == 1)
    }

    @Test func deviceModeOneOffIsRemovedAfterSending() async throws {
        let clock = Clock(date(2026, 5, 1, 10))
        let notifier = RecordingNotifier()
        let engine = ScheduledMessagesEngine(accountID: account, store: ScheduledMessageStore(url: nil), notifier: notifier,
                                             delayedEvents: nil, calendar: bratislava, now: { clock.now }, sendNow: { _, _ in true })
        let message = try await engine.schedule(roomID: "!r", roomName: "R", body: "x", date: date(2026, 5, 1, 11), repeat: .never, mode: .device).get()
        clock.now = date(2026, 5, 1, 11, 1)
        await engine.tick()
        #expect(engine.messages.isEmpty)
        #expect(notifier.cancelled == [message.id])
    }

    @Test func failedSendKeepsTheMessageWithAProblem() async throws {
        let clock = Clock(date(2026, 5, 1, 10))
        let engine = ScheduledMessagesEngine(accountID: account, store: ScheduledMessageStore(url: nil), delayedEvents: nil,
                                             calendar: bratislava, now: { clock.now }, sendNow: { _, _ in false })
        _ = try await engine.schedule(roomID: "!r", roomName: "R", body: "x", date: date(2026, 5, 1, 10, 30), repeat: .never, mode: .device).get()
        clock.now = date(2026, 5, 1, 10, 31)
        await engine.tick()
        #expect(engine.messages.first?.problem == .sendFailed)
    }

    @Test func sendNowBeforeTheDateConsumesTheNextOccurrence() async throws {
        let clock = Clock(date(2026, 5, 1, 10))
        var sent = 0
        let engine = ScheduledMessagesEngine(accountID: account, store: ScheduledMessageStore(url: nil), delayedEvents: nil,
                                             calendar: bratislava, now: { clock.now }, sendNow: { _, _ in sent += 1; return true })
        let weekly = try await engine.schedule(roomID: "!r", roomName: "R", body: "x", date: date(2026, 5, 4, 9), repeat: .weekly, mode: .device).get()
        #expect(await engine.sendImmediately(id: weekly.id))
        #expect(sent == 1)
        #expect(wallClock(try #require(engine.messages.first?.nextDate(calendar: bratislava))).day == 11)
    }

    @Test func serverModeKeepsTenRepeatsAheadAndTopsUp() async throws {
        let server = FakeDelayedServer()
        let clock = Clock(date(2026, 1, 1, 12))
        let engine = ScheduledMessagesEngine(accountID: account, store: ScheduledMessageStore(url: nil),
                                             delayedEvents: DelayedEventsClient(session: { session }, transport: server),
                                             calendar: bratislava, now: { clock.now }, sendNow: { _, _ in Issue.record("no local send"); return false })
        #expect(await engine.serverSupportsDelayedEvents())
        let message = try await engine.schedule(roomID: "!open:psst.pro", roomName: "Oznamy", body: "Odpad", date: date(2026, 1, 2, 19),
                                                repeat: .weekly, mode: .server).get()
        #expect(message.serverDelays.count == 10)
        #expect(server.puts.count == 10)
        let delays = server.puts.compactMap { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value }.compactMap(Int64.init)
        let expected: Int64 = 31 * 3600 * 1000
        #expect(delays.first == expected)
        #expect(delays == delays.sorted())

        // Two weeks later the server sent the first two.
        clock.now = date(2026, 1, 10, 12)
        server.lock.withLock { server.waiting.removeFirst(2) }
        await engine.syncServer()
        let updated = try #require(engine.store_message(message.id))
        #expect(updated.sentCount == 2)
        #expect(updated.serverDelays.count == 10)
        #expect(server.puts.count == 12)
        #expect(updated.nextServerIndex == 12)

        await engine.cancel(id: message.id)
        #expect(server.posts.count == 10)
        #expect(engine.messages.isEmpty)
    }

    @Test func serverModeOneOffIsRemovedOnceSent() async throws {
        let server = FakeDelayedServer()
        let clock = Clock(date(2026, 1, 1, 12))
        let engine = ScheduledMessagesEngine(accountID: account, store: ScheduledMessageStore(url: nil),
                                             delayedEvents: DelayedEventsClient(session: { session }, transport: server),
                                             calendar: bratislava, now: { clock.now }, sendNow: { _, _ in false })
        _ = try await engine.schedule(roomID: "!open", roomName: "O", body: "raz", date: date(2026, 1, 1, 13), repeat: .never, mode: .server).get()
        #expect(server.puts.count == 1)
        clock.now = date(2026, 1, 1, 13, 5)
        server.lock.withLock { server.waiting.removeAll() }
        await engine.syncServer()
        engine.refreshList()
        #expect(engine.messages.isEmpty)
    }

    @Test func serverModeEditCancelsAndRecreates() async throws {
        let server = FakeDelayedServer()
        let clock = Clock(date(2026, 1, 1, 12))
        let engine = ScheduledMessagesEngine(accountID: account, store: ScheduledMessageStore(url: nil),
                                             delayedEvents: DelayedEventsClient(session: { session }, transport: server),
                                             calendar: bratislava, now: { clock.now }, sendNow: { _, _ in false })
        let message = try await engine.schedule(roomID: "!open", roomName: "O", body: "raz", date: date(2026, 1, 2, 13), repeat: .never, mode: .server).get()
        let edited = try await engine.update(id: message.id, body: "dva", date: date(2026, 1, 3, 13), repeat: .never).get()
        #expect(server.posts.count == 1)
        #expect(server.puts.count == 2)
        #expect(edited.id == message.id && edited.body == "dva" && edited.serverDelays.count == 1)
        let body = try JSONSerialization.jsonObject(with: server.puts.last?.httpBody ?? Data()) as? [String: String]
        #expect(body?["body"] == "dva")
    }

    @Test func serverRejectionIsReported() async {
        let server = FakeDelayedServer()
        server.rejectSends = true
        let engine = ScheduledMessagesEngine(accountID: account, store: ScheduledMessageStore(url: nil),
                                             delayedEvents: DelayedEventsClient(session: { session }, transport: server),
                                             calendar: bratislava, now: { date(2026, 1, 1, 12) }, sendNow: { _, _ in false })
        let result = await engine.schedule(roomID: "!open", roomName: "O", body: "x", date: date(2026, 1, 2, 12), repeat: .never, mode: .server)
        #expect(result == .failure(.delayTooLong))
        #expect(engine.messages.isEmpty)
        let farAway = ScheduledMessagesEngine(accountID: account, store: ScheduledMessageStore(url: nil),
                                              delayedEvents: DelayedEventsClient(session: { session }, transport: FakeDelayedServer()),
                                              calendar: bratislava, now: { date(2026, 1, 1, 12) }, sendNow: { _, _ in false })
        #expect(await farAway.schedule(roomID: "!o", roomName: "O", body: "x", date: date(2027, 6, 1, 12), repeat: .never, mode: .server) == .failure(.delayTooLong))
    }
}

extension ScheduledMessagesEngine {
    func store_message(_ id: UUID) -> ScheduledMessage? {
        refreshList()
        return messages.first { $0.id == id }
    }
}
