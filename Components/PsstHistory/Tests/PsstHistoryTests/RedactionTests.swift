import Foundation
@testable import PsstHistory
import Testing

@Suite struct PermissionMatrixTests {
    let me = "@ja:psst.pro"

    /// Element X DMs (trusted_private_chat): both users 100 → both sides may be deleted.
    @Test func trustedPrivateChatBothAdmins() {
        let content: [String: Any] = ["users": [me: 100, "@mama:psst.pro": 100], "redact": 50, "events_default": 0]
        let permissions = RedactionPermissions(powerLevelsContent: content, ownUserID: me)
        #expect(permissions.canRedactOwn && permissions.canRedactOthers)
        #expect(RedactionScope.resolve(permissions: permissions, isOneToOne: true).others == .included)
    }

    @Test func plainMemberCanOnlyRedactOwn() {
        let content: [String: Any] = ["users": ["@mama:psst.pro": 100], "users_default": 0]
        let permissions = RedactionPermissions(powerLevelsContent: content, ownUserID: me)
        #expect(permissions.canRedactOwn)
        #expect(!permissions.canRedactOthers)
        #expect(RedactionScope.resolve(permissions: permissions, isOneToOne: true).others == .notPermitted(ownLevel: 0, requiredLevel: 50))
    }

    @Test func customRedactLevelAndRedactionEventLevel() {
        // redact 0: everybody may redact others.
        #expect(RedactionPermissions(powerLevelsContent: ["redact": 0], ownUserID: me).canRedactOthers)
        // Sending m.room.redaction needs 10: a level-0 user can't even redact their own messages.
        let strict = RedactionPermissions(powerLevelsContent: ["events": ["m.room.redaction": 10]], ownUserID: me)
        #expect(!strict.canRedactOwn && !strict.canRedactOthers)
        #expect(RedactionScope.resolve(permissions: strict, isOneToOne: true).ownMessages == false)
        // events_default applies when m.room.redaction isn't listed; string levels are accepted.
        #expect(!RedactionPermissions(powerLevelsContent: ["events_default": "20", "users_default": 10], ownUserID: me).canRedactOwn)
        #expect(RedactionPermissions(powerLevelsContent: ["users_default": 50], ownUserID: me).canRedactOthers)
    }

    @Test func roomV12CreatorAndNoPowerLevels() {
        #expect(RedactionPermissions(powerLevelsContent: ["users": [:], "redact": 100], ownUserID: me, creatorIDs: [me]).canRedactOthers)
        #expect(RedactionPermissions(powerLevelsContent: nil, ownUserID: me, creatorIDs: [me]).canRedactOthers)
        #expect(!RedactionPermissions(powerLevelsContent: nil, ownUserID: me).canRedactOthers)
    }

    @Test func groupsNeverIncludeOthers() {
        let admin = RedactionPermissions(canRedactOwn: true, canRedactOthers: true, ownLevel: 100, redactLevel: 50)
        #expect(RedactionScope.resolve(permissions: admin, isOneToOne: false).others == .notOneToOne)
        #expect(!RedactionScope.resolve(permissions: admin, isOneToOne: false).includesOthers)
    }
}

@Suite struct RedactionPlannerTests {
    let me = "@ja:psst.pro"

    func event(_ id: String, _ sender: String, type: String = "m.room.encrypted", state: Bool = false, redacted: Bool = false, ts: UInt64 = 10) -> HistoryEventSummary {
        HistoryEventSummary(eventID: id, sender: sender, type: type, isState: state, isRedacted: redacted, timestamp: ts)
    }

    var events: [HistoryEventSummary] {
        [event("$new", me, ts: 999), // after the cutoff (sent after the clear)
         event("$mine", me), event("$theirs", "@mama:psst.pro"), event("$member", me, type: "m.room.member", state: true),
         event("$redaction", me, type: "m.room.redaction"), event("$gone", "@mama:psst.pro", redacted: true),
         event("$reaction", "@mama:psst.pro", type: "m.reaction"), event("$mine", me)]
    }

    @Test func onlyOwnMessages() {
        let scope = RedactionScope(ownMessages: true, others: .notPermitted(ownLevel: 0, requiredLevel: 50))
        #expect(RedactionPlanner.plan(events, ownUserID: me, scope: scope, cutoff: 100) == ["$mine"])
    }

    @Test func bothSidesSkipsStateRedactionsAndAlreadyRedacted() {
        let scope = RedactionScope(ownMessages: true, others: .included)
        #expect(RedactionPlanner.plan(events, ownUserID: me, scope: scope, cutoff: 100) == ["$mine", "$theirs", "$reaction"])
    }

    @Test func nothingWithoutPermission() {
        let scope = RedactionScope(ownMessages: false, others: .notOneToOne)
        #expect(RedactionPlanner.plan(events, ownUserID: me, scope: scope, cutoff: 100).isEmpty)
    }

    @Test func batching() {
        let ids = (0..<45).map { "$e\($0)" }
        let batches = RedactionPlanner.batches(ids, size: 20)
        #expect(batches.map(\.count) == [20, 20, 5])
        #expect(batches.flatMap { $0 } == ids)
        #expect(RedactionPlanner.batches([], size: 20).isEmpty)
    }

    @Test func parsesMessagesChunkEvents() {
        let json: [String: Any] = ["event_id": "$x", "sender": me, "type": "m.room.encrypted", "origin_server_ts": 1_800_000_000_000,
                                   "content": ["algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "…"]]
        let parsed = HistoryEventSummary(json: json)
        #expect(parsed == HistoryEventSummary(eventID: "$x", sender: me, type: "m.room.encrypted", isState: false, isRedacted: false, timestamp: 1_800_000_000_000))
        let redacted: [String: Any] = ["event_id": "$y", "sender": me, "type": "m.room.encrypted", "origin_server_ts": 1, "content": [:],
                                       "unsigned": ["redacted_because": ["type": "m.room.redaction"]]]
        #expect(HistoryEventSummary(json: redacted)?.isRedacted == true)
        let state: [String: Any] = ["event_id": "$z", "sender": me, "type": "m.room.name", "state_key": "", "content": ["name": "x"]]
        #expect(HistoryEventSummary(json: state)?.isState == true)
        #expect(HistoryEventSummary(json: ["sender": me]) == nil)
    }
}
