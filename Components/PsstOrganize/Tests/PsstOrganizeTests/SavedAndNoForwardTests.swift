// PSST (L2-B): saved messages record / race resolution / copied contents, and the no-forwarding codec and store.
import Foundation
@testable import PsstOrganize
import Testing

@Suite struct SavedRecordTests {
    @Test func roundTrip() {
        let record = PsstSavedMessagesRecord(roomID: "!s:psst.pro", createdTimestamp: 1_764_000_000_000)
        let json = record.encoded()
        #expect(json == #"{"created_ts":1764000000000,"room_id":"!s:psst.pro","version":1}"#)
        #expect(PsstSavedMessagesRecord.decode(json) == record)
    }

    @Test func invalidRecords() {
        #expect(PsstSavedMessagesRecord.decode(nil) == nil)
        #expect(PsstSavedMessagesRecord.decode("{}") == nil)
        #expect(PsstSavedMessagesRecord.decode(##"{"room_id":"#alias:x"}"##) == nil)
        #expect(PsstSavedMessagesRecord.decode(#"{"room_id":"!a:x"}"#)?.createdTimestamp == 0)
    }

    @Test func oldestWinsThenSmallerID() {
        let a = PsstSavedMessagesRecord(roomID: "!b:x", createdTimestamp: 100)
        let b = PsstSavedMessagesRecord(roomID: "!a:x", createdTimestamp: 200)
        #expect(PsstSavedMessagesRecord.winner(a, b) == a)
        #expect(PsstSavedMessagesRecord.winner(b, a) == a)
        let c = PsstSavedMessagesRecord(roomID: "!a:x", createdTimestamp: 100)
        #expect(PsstSavedMessagesRecord.winner(a, c) == c)
        #expect(PsstSavedMessagesRecord.winner(c, a) == c)
    }

    @Test func resolution() {
        let older = PsstSavedMessagesRecord(roomID: "!old:x", createdTimestamp: 100)
        let newer = PsstSavedMessagesRecord(roomID: "!new:x", createdTimestamp: 200)
        #expect(PsstSavedMessagesResolution.resolve(server: nil, createdHere: nil) == .create)
        #expect(PsstSavedMessagesResolution.resolve(server: older, createdHere: nil) == .use(older))
        #expect(PsstSavedMessagesResolution.resolve(server: nil, createdHere: newer) == .useAndWrite(newer))
        #expect(PsstSavedMessagesResolution.resolve(server: older, createdHere: older) == .use(older))
        // Device B (created the newer room) sees A's older one: adopts it, writes nothing.
        #expect(PsstSavedMessagesResolution.resolve(server: older, createdHere: newer) == .use(older))
        // Device A (created the older room) sees B's newer one overwrite: writes its own back.
        #expect(PsstSavedMessagesResolution.resolve(server: newer, createdHere: older) == .useAndWrite(older))
    }

    @Test func bothDevicesConverge() {
        // Simulates the race: both create, writes interleave in any order — both end on the same room.
        let a = PsstSavedMessagesRecord(roomID: "!a:x", createdTimestamp: 100)
        let b = PsstSavedMessagesRecord(roomID: "!b:x", createdTimestamp: 150)
        for firstWriter in [a, b] {
            var server: PsstSavedMessagesRecord? = firstWriter
            for _ in 0..<3 {
                for local in [a, b] {
                    let resolution = PsstSavedMessagesResolution.resolve(server: server, createdHere: local)
                    if case .useAndWrite(let record) = resolution { server = record }
                }
            }
            #expect(server == a)
        }
    }
}

@Suite struct SavedContentTests {
    let source = PsstSavedMessageSource(roomID: "!r:x", roomName: "Team", eventID: "$e", senderID: "@anna:x",
                                        senderName: "Anna", date: Date(timeIntervalSince1970: 1_764_331_200))

    @Test func quoteHasReadableFallbackBody() throws {
        let content = PsstSavedMessageContent.quote(text: "Hello <b>\n\nsecond", source: source,
                                                    locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
        #expect(content["msgtype"] as? String == "m.text")
        let body = try #require(content["body"] as? String)
        #expect(body.hasPrefix("> Hello <b>\n>\n> second\n\n— Anna · Team · "))
        let html = try #require(content["formatted_body"] as? String)
        #expect(html.hasPrefix("<blockquote>Hello &lt;b&gt;<br><br>second</blockquote><p>— Anna · Team · "))
        #expect(content["format"] as? String == "org.matrix.custom.html")
        let meta = try #require(content[PsstSavedMessageContent.sourceKey] as? [String: Any])
        #expect(meta["room_id"] as? String == "!r:x")
        #expect(meta["event_id"] as? String == "$e")
        #expect(meta["origin_server_ts"] as? UInt64 == 1_764_331_200_000)
        // serialises
        #expect(PsstSavedMessageContent.json(content).contains(#""msgtype":"m.text""#))
    }

    @Test func mediaAttributionIsANotice() throws {
        let content = PsstSavedMessageContent.mediaAttribution(source: source)
        #expect(content["msgtype"] as? String == "m.notice")
        #expect((content["body"] as? String)?.hasPrefix("↑ Anna · Team · ") == true)
    }

    @Test func senderIDWhenNoName() {
        var anonymous = source
        anonymous.senderName = ""
        #expect(anonymous.attribution().hasPrefix("@anna:x · Team"))
    }
}

@Suite struct NoForwardTests {
    @Test func codec() {
        #expect(PsstNoForwardContent.isEnabled(json: #"{"enabled":true}"#))
        #expect(PsstNoForwardContent.isEnabled(json: #"{"enabled":1}"#))
        #expect(!PsstNoForwardContent.isEnabled(json: #"{"enabled":false}"#))
        #expect(!PsstNoForwardContent.isEnabled(json: "{}"))
        #expect(!PsstNoForwardContent.isEnabled(json: nil))
        #expect(!PsstNoForwardContent.isEnabled(json: "garbage"))
        for enabled in [true, false] {
            #expect(PsstNoForwardContent.isEnabled(json: PsstNoForwardContent.json(enabled: enabled)) == enabled)
        }
        #expect(PsstNoForwardContent.timelineText(contentJSON: #"{"enabled":true}"#, senderName: "Anna").contains("Anna"))
        #expect(PsstNoForwardContent.timelineText(contentJSON: #"{"enabled":true}"#, senderName: "A")
            != PsstNoForwardContent.timelineText(contentJSON: #"{"enabled":false}"#, senderName: "A"))
    }

    @Test func policy() {
        for action in PsstRestrictedAction.allCases {
            #expect(!PsstNoForwardPolicy.isAllowed(action, noForward: true))
            #expect(PsstNoForwardPolicy.isAllowed(action, noForward: false))
        }
    }

    @Test func storeOrderingAndPersistence() {
        let suite = "psst.organize.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let store = PsstNoForwardStore(defaults: defaults)
        #expect(!store.isEnabled("!r:x"))
        store.apply(roomID: "!r:x", enabled: true, timestamp: 200)
        #expect(store.isEnabled("!r:x"))
        store.apply(roomID: "!r:x", enabled: false, timestamp: 100) // older timeline event: ignored
        #expect(store.isEnabled("!r:x"))
        store.apply(roomID: "!r:x", enabled: false, timestamp: 0) // current state read: wins
        #expect(!store.isEnabled("!r:x"))
        store.apply(roomID: "!r:x", enabled: true, timestamp: 150) // still older than the newest event seen
        #expect(!store.isEnabled("!r:x"))
        store.apply(roomID: "!r:x", enabled: true, timestamp: 300)
        #expect(PsstNoForwardStore(defaults: defaults).isEnabled("!r:x"))
    }

    /// SDK state listeners call `apply` on their own threads: observers must still be notified on the main thread.
    @MainActor @Test func backgroundApplyNotifiesOnMain() async throws {
        let store = PsstNoForwardStore(defaults: UserDefaults(suiteName: "psst.organize.tests.\(UUID().uuidString)")!)
        let model = PsstNoForwardSettingModel(roomID: "!r:x", canEdit: false, store: store)
        await Task.detached { store.apply(roomID: "!r:x", enabled: true, timestamp: 5) }.value
        for _ in 0..<100 where !model.isEnabled { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.isEnabled)
    }

    @MainActor @Test func settingModel() async throws {
        let store = PsstNoForwardStore(defaults: UserDefaults(suiteName: "psst.organize.tests.\(UUID().uuidString)")!)
        let model = PsstNoForwardSettingModel(roomID: "!r:x", canEdit: false, store: store)
        var sent: [Bool] = []
        model.send = { sent.append($0); return sent.count == 1 }
        model.setEnabled(true) // not an admin
        #expect(sent.isEmpty)
        model.canEdit = true
        model.setEnabled(true)
        for _ in 0..<100 where model.isSending { try await Task.sleep(for: .milliseconds(10)) }
        #expect(sent == [true])
        #expect(store.isEnabled("!r:x"))
        model.setEnabled(false) // fails → reverted
        for _ in 0..<100 where model.isSending { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.isEnabled)
        #expect(model.errorMessage != nil)
    }
}

@MainActor @Suite struct SavedModelTests {
    @Test func opensExistingRoom() {
        var opened: [String] = []
        let model = PsstSavedMessagesModel(row: PsstSavedRowState(roomID: "!s:x"))
        model.resolveRoom = { _ in Issue.record("must not create"); return nil }
        model.openRoom = { opened.append($0) }
        model.open()
        #expect(opened == ["!s:x"])
    }

    @Test func createsOnFirstTap() async throws {
        var opened: [String] = []
        var creates: [Bool] = []
        let model = PsstSavedMessagesModel()
        model.resolveRoom = { creates.append($0); return "!new:x" }
        model.openRoom = { opened.append($0) }
        #expect(!model.row.exists)
        #expect(model.row.subtitle == PsstOrganizeL10n.tr("org_saved_create_hint"))
        model.open()
        for _ in 0..<100 where opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(creates == [true])
        #expect(opened == ["!new:x"])
        #expect(model.roomID == "!new:x")
    }

    @Test func rowTexts() {
        let now = Date(timeIntervalSince1970: 1_764_331_200)
        let row = PsstSavedRowState(roomID: "!s:x", lastMessage: nil, lastMessageDate: now)
        #expect(row.subtitle == PsstOrganizeL10n.tr("org_saved_empty_hint"))
        #expect(row.timeText(now: now) != nil)
        #expect(PsstSavedRowState(roomID: "!s:x", lastMessage: "hi").subtitle == "hi")
    }
}
